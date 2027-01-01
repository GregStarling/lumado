import AVFoundation
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class PerformanceRegressionTests: XCTestCase {
  private func makePatternImage(width: Int, height: Int, seed: UInt8 = 1) -> CGImage {
    let bpr = width * 4
    var data = Data(count: bpr * height)
    data.withUnsafeMutableBytes { raw in
      let ptr = raw.bindMemory(to: UInt8.self).baseAddress!
      for y in 0..<height {
        let rowBase = y * bpr
        for x in 0..<width {
          let idx = rowBase + x * 4
          ptr[idx] = UInt8((x &* 3 &+ y &+ Int(seed) &* 13) & 0xFF)
          ptr[idx + 1] = UInt8((x &+ y &* 5 &+ Int(seed) &* 29) & 0xFF)
          ptr[idx + 2] = UInt8((x &* 7 &+ y &* 2 &+ Int(seed) &* 41) & 0xFF)
          ptr[idx + 3] = 255
        }
      }
    }
    let provider = CGDataProvider(data: data as CFData)!
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: bpr, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  private func rgbaBytes(_ image: CGImage) -> Data {
    let bpr = image.width * 4
    let ctx = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: bpr,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: ctx.data!, count: bpr * image.height)
  }

  // MARK: - 1. RegionPicker retain cycle fix & multi-display window mode toggle

  @MainActor func testRegionPickerDeallocatesAfterDismissAndMultiDisplayToggle() throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studio = try Studio(at: root)
    let screenshot = Screenshot(studio, preflight: { true }, request: { true })
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
    let candidate = WindowCandidate(
      id: 42, frame: CGRect(x: 20, y: 20, width: 200, height: 150), appName: "Safari", title: "Docs")

    // Multi-panel broadcast without strong cycle
    var weakPickers = [WeakBox<RegionPicker>]()
    autoreleasepool {
      let img1 = makePatternImage(width: 200, height: 120, seed: 1)
      let img2 = makePatternImage(width: 200, height: 120, seed: 2)
      screenshot.showPanels([
        (screen, img1, [candidate]),
        (screen, img2, [candidate]),
      ])
      XCTAssertEqual(screenshot.overlays.count, 2)
      let p1 = try! XCTUnwrap(screenshot.overlays[0].contentView as? RegionPicker)
      let p2 = try! XCTUnwrap(screenshot.overlays[1].contentView as? RegionPicker)
      weakPickers.append(WeakBox(p1))
      weakPickers.append(WeakBox(p2))

      // Toggling window mode on p1 broadcasts to p2 cleanly.
      XCTAssertFalse(p1.windowMode)
      XCTAssertFalse(p2.windowMode)
      p1.setWindowMode(true)
      XCTAssertTrue(p1.windowMode)
      XCTAssertTrue(p2.windowMode)
      p2.setWindowMode(false)
      XCTAssertFalse(p1.windowMode)
      XCTAssertFalse(p2.windowMode)

      screenshot.dismiss()
      XCTAssertTrue(screenshot.overlays.isEmpty)
    }
    XCTAssertEqual(weakPickers.filter { $0.value != nil }.count, 0)

    // 10 repeated open/cancel cycles must leave 0 leaked pickers.
    weakPickers.removeAll()
    for i in 0..<10 {
      autoreleasepool {
        let img = makePatternImage(width: 200, height: 120, seed: UInt8(i + 3))
        screenshot.showPanels([(screen, img, [candidate])])
        if let p = screenshot.overlays.first?.contentView as? RegionPicker {
          weakPickers.append(WeakBox(p))
        }
        screenshot.dismiss()
      }
    }
    XCTAssertEqual(weakPickers.filter { $0.value != nil }.count, 0)
  }

  // MARK: - 2. RegionPicker cropped cutout & 6x lens pixel-exact parity

  @MainActor func testRegionPickerCroppedDrawMatchesFullImagePixelForPixel() throws {
    _ = NSApplication.shared
    // Test Retina 2x, non-Retina 1x, and fractional 1.5x scaling.
    let configs: [(String, CGSize, Int, Int)] = [
      ("Retina2x", CGSize(width: 400, height: 240), 800, 480),
      ("NonRetina1x", CGSize(width: 400, height: 240), 400, 240),
      ("Scaled1_5x", CGSize(width: 400, height: 240), 600, 360),
    ]

    for (name, viewSize, imgW, imgH) in configs {
      let image = makePatternImage(width: imgW, height: imgH, seed: 9)
      let bounds = CGRect(origin: .zero, size: viewSize)
      let picker = RegionPicker(frame: bounds, image: image)
      let scale = imgW / Int(viewSize.width) == 2 ? 2 : 1
      let canvasW = Int(viewSize.width) * scale
      let canvasH = Int(viewSize.height) * scale

      let testCases: [(CGPoint?, CGPoint)] = [
        (CGPoint(x: 60.25, y: 40.5), CGPoint(x: 210.75, y: 150.25)),
        (nil, CGPoint(x: 0, y: 0)),
        (nil, CGPoint(x: viewSize.width, y: 0)),
        (nil, CGPoint(x: 0, y: viewSize.height)),
        (nil, CGPoint(x: viewSize.width, y: viewSize.height)),
        (CGPoint(x: 10, y: 10), CGPoint(x: 390, y: 230)),
      ]

      for (anchor, point) in testCases {
        picker.anchor = anchor
        picker.point = point

        // Reference: original full-image draw (backdrop + dim + full-image cutout + full-image 6x lens)
        let refCtx = CGContext(
          data: nil, width: canvasW, height: canvasH, bitsPerComponent: 8, bytesPerRow: canvasW * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        refCtx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: refCtx, flipped: false)
        refCtx.draw(image, in: bounds)
        NSColor.black.withAlphaComponent(0.27).setFill()
        bounds.fill()
        if anchor != nil {
          refCtx.saveGState()
          refCtx.clip(to: picker.selection)
          refCtx.draw(image, in: bounds)
          refCtx.restoreGState()
          SelectionOverlay.outline(picker.selection)
        }
        let sx = CGFloat(image.width) / bounds.width
        let sy = CGFloat(image.height) / bounds.height
        let plate = picker.magnifierFrame
        let pos = plate.origin
        SelectionOverlay.plate(plate)
        let lens = CGRect(
          x: pos.x + 6, y: pos.y + 34, width: plate.width - 12, height: plate.height - 40)
        refCtx.saveGState()
        NSBezierPath(roundedRect: lens, xRadius: 7, yRadius: 7).addClip()
        refCtx.interpolationQuality = .none
        refCtx.translateBy(x: lens.midX - point.x * sx * 6, y: lens.midY - point.y * sy * 6)
        refCtx.scaleBy(x: sx * 6, y: sy * 6)
        refCtx.draw(image, in: bounds)
        refCtx.restoreGState()
        SelectionOverlay.outline(CGRect(x: lens.midX - 3, y: lens.midY - 3, width: 6, height: 6))
        let px = Int(point.x * sx)
        let py = Int((bounds.height - point.y) * sy)
        let label =
          anchor == nil
          ? "\(px), \(py)   Esc"
          : "\(Int(picker.selection.width * sx)) × \(Int(picker.selection.height * sy)) px"
        (label as NSString).draw(
          at: CGPoint(x: pos.x + 12, y: pos.y + 10),
          withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: SelectionOverlay.ink,
          ])
        NSGraphicsContext.restoreGraphicsState()

        // Optimized: dimmed backdrop + RegionPicker.drawOverlay (cropped cutout + cropped 6x lens)
        let optCtx = CGContext(
          data: nil, width: canvasW, height: canvasH, bitsPerComponent: 8, bytesPerRow: canvasW * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        optCtx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: optCtx, flipped: false)
        optCtx.draw(image, in: bounds)
        NSColor.black.withAlphaComponent(0.27).setFill()
        bounds.fill()
        picker.drawOverlay(in: bounds)
        NSGraphicsContext.restoreGraphicsState()

        let refData = Data(bytes: refCtx.data!, count: canvasW * canvasH * 4)
        let optData = Data(bytes: optCtx.data!, count: canvasW * canvasH * 4)
        var maxDiff = 0
        refData.withUnsafeBytes { rBuf in
          optData.withUnsafeBytes { oBuf in
            let r = rBuf.bindMemory(to: UInt8.self)
            let o = oBuf.bindMemory(to: UInt8.self)
            for i in 0..<r.count {
              let d = abs(Int(r[i]) - Int(o[i]))
              if d > maxDiff { maxDiff = d }
            }
          }
        }
        XCTAssertEqual(
          maxDiff, 0,
          "Pixel mismatch for \(name) anchor=\(String(describing: anchor)) point=\(point)")
      }
    }
  }

  // MARK: - 3. Closed flyout, closed pins, closed prefs, and temp export cleanup under .never

  @MainActor func testClosedFlyoutPinsSettingsAndRetentionTempCleanup() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "com.lumado.test.lifecycle.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    delegate.shortcuts = Shortcuts(defaults: defaults, bindings: [])
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }

    // 1) Pinned windows release immediately on close.
    var openedPins = [NSPanel]()
    for i in 0..<3 {
      delegate.pin(makePatternImage(width: 240, height: 160, seed: UInt8(i + 1)))
      if let last = delegate.pins.last { openedPins.append(last) }
    }
    XCTAssertEqual(delegate.pins.count, 3)
    for panel in openedPins {
      XCTAssertTrue(panel.delegate === delegate)
      panel.close()
      XCTAssertNil(panel.contentView)
      XCTAssertNil(panel.delegate)
    }
    XCTAssertTrue(delegate.pins.isEmpty)

    // 2) Flyout releases panel and contentView on close.
    delegate.studio.add(makePatternImage(width: 240, height: 160, seed: 5), showPreview: false)
    let item = try XCTUnwrap(delegate.studio.current)
    delegate.preview(item)
    let flyout = try XCTUnwrap(delegate.flyout)
    XCTAssertNotNil(flyout.contentView)
    delegate.dismissFlyout(flyout)
    XCTAssertNil(delegate.flyout)
    XCTAssertNil(flyout.contentView)

    // 3) Settings window releases controller and nil-s prefs on close & back navigation.
    delegate.openSettings(returningTo: .launcher)
    let prefs1 = try XCTUnwrap(delegate.prefs)
    XCTAssertNotNil(prefs1.contentViewController)
    delegate.returnFromSettings()
    XCTAssertNil(delegate.prefs)
    XCTAssertNil(prefs1.contentViewController)

    delegate.openSettings(returningTo: .library)
    let prefs2 = try XCTUnwrap(delegate.prefs)
    prefs2.close()
    XCTAssertNil(delegate.prefs)
    XCTAssertNil(prefs2.contentViewController)
    delegate.launcher?.orderOut(nil)
    delegate.window.orderOut(nil)

    // 4) runRetentionCleanup still cleans stale Lumado-<UUID> exports even under .never policy.
    let tempExportsDir = root.appendingPathComponent("temp-exports")
    let staleDir = tempExportsDir.appendingPathComponent("Lumado-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
    let threeDaysAgo = Date().addingTimeInterval(-3 * 86_400)
    try FileManager.default.setAttributes(
      [.modificationDate: threeDaysAgo], ofItemAtPath: staleDir.path)

    let removedCaptures = delegate.runRetentionCleanup(
      policy: .never, defaults: defaults, tempExportsDirectory: tempExportsDir)
    XCTAssertEqual(removedCaptures, 0)
    XCTAssertEqual(delegate.studio.items.count, 1)
    for _ in 0..<100 where FileManager.default.fileExists(atPath: staleDir.path) {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleDir.path))
  }

  // MARK: - 4. Artwork.render edge rects, parity, and Raster.load fast path + EXIF rotation

  func testArtworkRenderEdgeRectsAndParity() throws {
    let base = makePatternImage(width: 640, height: 480, seed: 11)
    let edgeMarks: [Mark] = [
      // Partially out-of-bounds on all 4 edges & corners
      Mark(kind: .redact, points: [CGPoint(x: -0.1, y: -0.1), CGPoint(x: 0.15, y: 0.2)], width: 4),
      Mark(kind: .blur, points: [CGPoint(x: 0.85, y: 0.80), CGPoint(x: 1.15, y: 1.15)], width: 4),
      Mark(kind: .blur, points: [CGPoint(x: -0.05, y: 0.40), CGPoint(x: 0.20, y: 0.65)], width: 6),
      // Overlapping arrow then blur on top of the arrow
      Mark(kind: .arrow, points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.55, y: 0.55)], width: 5),
      Mark(kind: .blur, points: [CGPoint(x: 0.30, y: 0.30), CGPoint(x: 0.50, y: 0.50)], width: 4),
      // Completely out-of-bounds / zero-area mark (must not crash)
      Mark(kind: .blur, points: [CGPoint(x: 1.2, y: 1.2), CGPoint(x: 1.4, y: 1.4)], width: 4),
      Mark(kind: .pixelate, points: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.5)], width: 4),
    ]

    // Reference full-canvas render
    let frame = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    let refCtx = try XCTUnwrap(
      CGContext(
        data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    refCtx.draw(base, in: frame)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: refCtx, flipped: false)
    for m in edgeMarks {
      m.draw(frame, source: m.kind.hides ? refCtx.makeImage() : nil)
    }
    NSGraphicsContext.restoreGraphicsState()
    let refImg = try XCTUnwrap(refCtx.makeImage())

    let optImg = try Artwork(marks: edgeMarks).render(base)
    XCTAssertEqual(rgbaBytes(refImg), rgbaBytes(optImg))

    // Pixelate near edges leaves exterior pixels completely untouched and obscures interior.
    let pixArt = Artwork(marks: [
      Mark(kind: .pixelate, points: [CGPoint(x: 0.75, y: -0.05), CGPoint(x: 1.05, y: 0.25)], width: 4)
    ])
    let pixOut = try pixArt.render(base)
    let outside = CGRect(x: 0, y: 0, width: 300, height: 200)
    let inside = CGRect(x: 500, y: 380, width: 120, height: 80)
    XCTAssertEqual(rgbaBytes(pixOut.cropping(to: outside)!), rgbaBytes(base.cropping(to: outside)!))
    XCTAssertNotEqual(rgbaBytes(pixOut.cropping(to: inside)!), rgbaBytes(base.cropping(to: inside)!))
  }

  func testRasterLoadDirectPathEXIFOrientationAndDownscale() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Normal 320x200 PNG -> fast direct path
    let pngURL = dir.appendingPathComponent("normal.png")
    let src = makePatternImage(width: 320, height: 200, seed: 2)
    try Raster.encode(src).write(to: pngURL)
    let loaded = try Raster.load(pngURL)
    XCTAssertEqual(loaded.width, 320)
    XCTAssertEqual(loaded.height, 200)
    XCTAssertEqual(rgbaBytes(loaded), rgbaBytes(src))

    // Downscaled load respects maxDimension
    let small = try Raster.load(pngURL, maxDimension: 160)
    XCTAssertEqual(small.width, 160)
    XCTAssertEqual(small.height, 100)

    // EXIF rotated JPEG (orientation 6 = 90 deg CW) must swap width & height!
    let rotURL = dir.appendingPathComponent("rotated.jpg")
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithURL(rotURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      dest, src,
      [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6],
        kCGImageDestinationLossyCompressionQuality: 0.9,
      ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    let rotSrc = try XCTUnwrap(CGImageSourceCreateWithURL(rotURL as CFURL, nil))
    let rotProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(rotSrc, 0, nil) as? [CFString: Any])
    XCTAssertEqual((rotProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 6)
    let rotated = try Raster.load(rotURL)
    XCTAssertEqual(rotated.width, 200)
    XCTAssertEqual(rotated.height, 320)
  }

  // MARK: - 5. MacAccess async refresh non-blocking & burst coalescing

  @MainActor func testMacAccessAsyncRefreshNonBlockingAndBurstCoalescing() async throws {
    final class Counter: @unchecked Sendable {
      let lock = NSLock()
      var calls = 0
      var state = AccessState(screen: false, accessibility: false, microphone: .notDetermined, camera: .denied)
    }
    let counter = Counter()
    let access = MacAccess(
      asyncRead: {
        usleep(35_000) // 35 ms simulated slow TCC IPC
        return counter.lock.withLock {
          counter.calls += 1
          return counter.state
        }
      },
      request: { type in
        counter.lock.withLock {
          if type == .audio { counter.state.microphone = .authorized }
        }
      },
      open: { _ in true })

    // Rapid 30x burst must return almost instantly on @MainActor and coalesce work!
    let t0 = ProcessInfo.processInfo.systemUptime
    for _ in 0..<30 {
      access.refresh()
    }
    let burstMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
    XCTAssertLessThan(burstMs, 10.0, "refresh() burst blocked @MainActor for \(burstMs) ms")

    // Update target state while in-flight, trigger another refresh, and wait for convergence.
    counter.lock.withLock { counter.state.screen = true }
    access.refresh()
    await access.refreshNow()
    XCTAssertTrue(access.state.screen)
    XCTAssertEqual(access.state.camera, .denied)

    let totalCalls = counter.lock.withLock { counter.calls }
    XCTAssertLessThanOrEqual(totalCalls, 5, "Expected coalesced reads, got \(totalCalls)")

    // choose(.microphone) requests access and refreshes asynchronously to .authorized.
    await access.choose(.microphone)
    XCTAssertEqual(access.state.microphone, .authorized)
  }

  // MARK: - 6. Delivery atomic APFS file copy, overwrite, same-file, and cached PNG

  @MainActor func testDeliveryAtomicCopyOverwriteSameFileAndCachedPNG() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outDir = dir.appendingPathComponent("exports")
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let src = dir.appendingPathComponent("clip.mp4")
    let payload = Data((0..<65_536).map { UInt8($0 & 0xFF) })
    try payload.write(to: src)

    let dst = outDir.appendingPathComponent("saved.mp4")
    let item = Capture(id: "1", group: "1", version: 1, created: Date(), title: "Clip", suffix: "mp4")
    let delivery = Delivery(
      item: item, destination: ShareSettings(), earlier: nil, image: nil, file: src)

    // 1) Cross-directory fresh save
    try delivery.save(to: dst)
    XCTAssertEqual(try Data(contentsOf: dst), payload)

    // 2) Atomic overwrite of existing file + no leftover temp files
    try Data("old content".utf8).write(to: dst)
    try delivery.save(to: dst)
    XCTAssertEqual(try Data(contentsOf: dst), payload)
    let leftover = try FileManager.default.contentsOfDirectory(atPath: outDir.path)
    XCTAssertEqual(leftover, ["saved.mp4"])

    // 3) Saving to same path is a safe no-op
    try delivery.save(to: src)
    XCTAssertEqual(try Data(contentsOf: src), payload)

    // 4) Missing source preserves existing destination and throws
    let missingDelivery = Delivery(
      item: item, destination: ShareSettings(), earlier: nil, image: nil,
      file: dir.appendingPathComponent("missing.mp4"))
    XCTAssertThrowsError(try missingDelivery.save(to: dst))
    XCTAssertEqual(try Data(contentsOf: dst), payload)

    // 5) Cached PNG data is reused by copy(to:cachedPNG:) and save(to:cachedPNG:)
    let img = makePatternImage(width: 64, height: 64, seed: 4)
    let imgItem = Capture(id: "2", group: "2", version: 1, created: Date(), title: "Shot", suffix: "png")
    let imgDelivery = Delivery(
      item: imgItem, destination: ShareSettings(), earlier: nil, image: img, file: nil)
    let sentinel = Data("CACHED-PNG-BYTES".utf8)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try imgDelivery.copy(to: board, cachedPNG: sentinel)
    XCTAssertEqual(board.data(forType: .png), sentinel)
    let pngDst = outDir.appendingPathComponent("shot.png")
    try imgDelivery.save(to: pngDst, cachedPNG: sentinel)
    XCTAssertEqual(try Data(contentsOf: pngDst), sentinel)
  }
}

private final class WeakBox<T: AnyObject> {
  weak var value: T?
  init(_ value: T) { self.value = value }
}
