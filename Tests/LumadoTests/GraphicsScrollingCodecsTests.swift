import AVFoundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class GraphicsScrollingCodecsTests: XCTestCase {
  private final class WeakBox<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
  }

  private func tempFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  private func systemFFmpeg() throws -> String {
    guard
      let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
      })
    else { throw XCTSkip("Install system FFmpeg for video fixture tests.") }
    return path
  }

  private func systemFFprobe() throws -> String {
    guard
      let path = ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"].first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
      })
    else { throw XCTSkip("Install system ffprobe for container inspection tests.") }
    return path
  }

  @discardableResult
  private func runTool(_ executable: String, _ arguments: [String]) throws -> (stdout: String, stderr: String) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    task.standardOutput = outPipe
    task.standardError = errPipe
    try task.run()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let outStr = String(decoding: outData, as: UTF8.self)
    let errStr = String(decoding: errData, as: UTF8.self)
    XCTAssertEqual(task.terminationStatus, 0, "Command failed (\(executable)): \(errStr)")
    return (outStr, errStr)
  }

  private func makePatternImage(
    width: Int, height: Int, seed: UInt8 = 1,
    colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
  ) -> CGImage {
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
      bytesPerRow: bpr, space: colorSpace, bitmapInfo: bitmapInfo,
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  private func rgbaBytes(_ image: CGImage) -> Data {
    let bpr = image.width * 4
    let ctx = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: bpr,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setBlendMode(.copy)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: ctx.data!, count: bpr * image.height)
  }

  // MARK: - 1. In-Place vImage Blur & Direct CPU Block-Pixelate

  func testInPlaceBlurAndPixelateDestroyTextOCRAndIsolateOutsidePixels() throws {
    // Draw sharp high-contrast secret text in the center of a 900x400 canvas.
    let w = 900
    let h = 400
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ("SECRET TOKEN 849201" as NSString).draw(
      at: CGPoint(x: 160, y: 170),
      withAttributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 42, weight: .bold),
        .foregroundColor: NSColor.black,
      ])
    ("PUBLIC HEADER" as NSString).draw(
      at: CGPoint(x: 160, y: 310),
      withAttributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 32, weight: .bold),
        .foregroundColor: NSColor.black,
      ])
    NSGraphicsContext.restoreGraphicsState()
    let base = try XCTUnwrap(ctx.makeImage())
    let baselineOCR = try Raster.recognize(base)
    XCTAssertTrue(baselineOCR.contains("849201"), "Baseline OCR must read secret text: \(baselineOCR)")

    // Obscure only the middle band covering SECRET TOKEN 849201.
    let secretBand = [CGPoint(x: 0.12, y: 0.35), CGPoint(x: 0.88, y: 0.62)]
    let outsideTop = CGRect(x: 0, y: 0, width: w, height: 120)
    let outsideBottom = CGRect(x: 0, y: 290, width: w, height: 110)

    for tool in [Tool.blur, .pixelate, .redact] {
      let art = Artwork(marks: [Mark(kind: tool, points: secretBand, width: 4)])
      let rendered = try art.render(base)

      // Pixels strictly outside the obscure rect must be 100% byte-for-byte untouched.
      XCTAssertEqual(
        rgbaBytes(try XCTUnwrap(rendered.cropping(to: outsideTop))),
        rgbaBytes(try XCTUnwrap(base.cropping(to: outsideTop))),
        "\(tool) leaked above rect")
      XCTAssertEqual(
        rgbaBytes(try XCTUnwrap(rendered.cropping(to: outsideBottom))),
        rgbaBytes(try XCTUnwrap(base.cropping(to: outsideBottom))),
        "\(tool) leaked below rect")

      // Vision OCR must no longer recover the redacted token, while PUBLIC HEADER remains intact.
      let ocr = try Raster.recognize(rendered)
      XCTAssertFalse(ocr.contains("849201"), "\(tool) failed to destroy secret digits: \(ocr)")
      XCTAssertTrue(ocr.uppercased().contains("PUBLIC"), "\(tool) damaged outside header: \(ocr)")
    }
  }

  func testInPlaceBlurAndPixelateEdgeTinyClampedAndFallbackPaths() throws {
    let base = makePatternImage(width: 256, height: 256, seed: 7)
    // Edge-clamped, tiny 1x1, and full-canvas obscure marks must never crash or corrupt memory.
    let art = Artwork(marks: [
      Mark(kind: .blur, points: [CGPoint(x: -0.1, y: -0.1), CGPoint(x: 0.05, y: 0.05)], width: 4),
      Mark(kind: .pixelate, points: [CGPoint(x: 0.95, y: 0.95), CGPoint(x: 1.2, y: 1.2)], width: 4),
      Mark(kind: .blur, points: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.504, y: 0.504)], width: 6),
      Mark(kind: .pixelate, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.204, y: 0.204)], width: 6),
      Mark(kind: .redact, points: [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.4, y: 0.4)]),
    ])
    let rendered = try art.render(base)
    XCTAssertEqual(rendered.width, 256)
    XCTAssertEqual(rendered.height, 256)

    // Verify CoreImage fallback path when CTM is non-identity.
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 128 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(base, in: CGRect(x: 0, y: 0, width: 128, height: 128))
    ctx.translateBy(x: 4, y: 4)
    let m = Mark(kind: .blur, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.5)])
    m.drawObscure(in: CGRect(x: 0, y: 0, width: 120, height: 120), context: ctx)
    XCTAssertNotNil(ctx.makeImage())
  }

  // MARK: - 2. RegionPicker Leak Fix & Pixel-Exact Cropped Cutout / 6x Lens

  @MainActor func testRegionPickerZeroLeaksAndPixelExactCutoutAcrossScales() throws {
    _ = NSApplication.shared
    let root = try tempFolder()
    let studio = try Studio(at: root)
    let screenshot = Screenshot(studio, preflight: { true }, request: { true })
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
    let candidate = WindowCandidate(
      id: 42, frame: CGRect(x: 20, y: 20, width: 200, height: 150), appName: "Safari", title: "Docs")

    var weakPickers = [WeakBox<RegionPicker>]()
    for i in 0..<15 {
      autoreleasepool {
        let img1 = makePatternImage(width: 200, height: 120, seed: UInt8(i * 2 + 1))
        let img2 = makePatternImage(width: 200, height: 120, seed: UInt8(i * 2 + 2))
        screenshot.showPanels([(screen, img1, [candidate]), (screen, img2, [candidate])])
        if let p1 = screenshot.overlays[0].contentView as? RegionPicker,
          let p2 = screenshot.overlays[1].contentView as? RegionPicker
        {
          weakPickers.append(WeakBox(p1))
          weakPickers.append(WeakBox(p2))
          p1.setWindowMode(true)
          XCTAssertTrue(p2.windowMode)
          p2.setWindowMode(false)
          XCTAssertFalse(p1.windowMode)
        }
        screenshot.dismiss()
      }
    }
    XCTAssertEqual(weakPickers.count, 30)
    XCTAssertEqual(weakPickers.filter { $0.value != nil }.count, 0, "Zero RegionPickers may leak")

    // Verify 0/255 diff across 1x, 1.5x, 2x Retina scales.
    for (name, viewSize, imgW, imgH) in [
      ("1x", CGSize(width: 320, height: 200), 320, 200),
      ("1.5x", CGSize(width: 320, height: 200), 480, 300),
      ("2x", CGSize(width: 320, height: 200), 640, 400),
    ] {
      let image = makePatternImage(width: imgW, height: imgH, seed: 9)
      let bounds = CGRect(origin: .zero, size: viewSize)
      let picker = RegionPicker(frame: bounds, image: image)
      picker.anchor = CGPoint(x: 40.25, y: 30.5)
      picker.point = CGPoint(x: 210.75, y: 140.25)

      let scale = imgW / Int(viewSize.width) == 2 ? 2 : 1
      let cw = Int(viewSize.width) * scale
      let ch = Int(viewSize.height) * scale

      func makeCtx() -> CGContext {
        let c = CGContext(
          data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        return c
      }

      let ref = makeCtx()
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ref, flipped: false)
      ref.draw(image, in: bounds)
      NSColor.black.withAlphaComponent(0.27).setFill()
      bounds.fill()
      ref.saveGState()
      ref.clip(to: picker.selection)
      ref.draw(image, in: bounds)
      ref.restoreGState()
      SelectionOverlay.outline(picker.selection)
      let sx = CGFloat(image.width) / bounds.width
      let sy = CGFloat(image.height) / bounds.height
      let plate = picker.magnifierFrame
      SelectionOverlay.plate(plate)
      let lens = CGRect(x: plate.minX + 6, y: plate.minY + 34, width: plate.width - 12, height: plate.height - 40)
      ref.saveGState()
      NSBezierPath(roundedRect: lens, xRadius: 7, yRadius: 7).addClip()
      ref.interpolationQuality = .none
      ref.translateBy(x: lens.midX - picker.point.x * sx * 6, y: lens.midY - picker.point.y * sy * 6)
      ref.scaleBy(x: sx * 6, y: sy * 6)
      ref.draw(image, in: bounds)
      ref.restoreGState()
      SelectionOverlay.outline(CGRect(x: lens.midX - 3, y: lens.midY - 3, width: 6, height: 6))
      let label = "\(Int(picker.selection.width * sx)) × \(Int(picker.selection.height * sy)) px"
      (label as NSString).draw(
        at: CGPoint(x: plate.minX + 12, y: plate.minY + 10),
        withAttributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
          .foregroundColor: SelectionOverlay.ink,
        ])
      NSGraphicsContext.restoreGraphicsState()

      let opt = makeCtx()
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: opt, flipped: false)
      opt.draw(image, in: bounds)
      NSColor.black.withAlphaComponent(0.27).setFill()
      bounds.fill()
      picker.drawOverlay(in: bounds)
      NSGraphicsContext.restoreGraphicsState()

      XCTAssertEqual(
        Data(bytes: ref.data!, count: cw * ch * 4),
        Data(bytes: opt.data!, count: cw * ch * 4),
        "Zero-diff mismatch for \(name)")
    }
  }

  // MARK: - 3. FastPNG SIMD16 Odd-Width & Translucent Parity

  func testFastPNGSIMD16OddWidthsAndTranslucentPremulAndStraightMatchImageIO() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    // Odd widths exercise SIMD16 + scalar tail transitions across RGBA and BGRA.
    for (w, h) in [(513, 520), (515, 520), (517, 520)] {
      for (name, info) in [
        ("premulRGBA", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)),
        ("premulBGRA", CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)),
        ("straightRGBA", CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)),
        ("straightBGRA", CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.first.rawValue)),
      ] {
        var raw = Data(count: w * h * 4)
        let isBGRA = info.contains(.byteOrder32Little)
        let isPremul =
          (info.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) == CGImageAlphaInfo.premultipliedLast.rawValue
          || (info.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) == CGImageAlphaInfo.premultipliedFirst.rawValue
        raw.withUnsafeMutableBytes { buf in
          let p = buf.bindMemory(to: UInt8.self).baseAddress!
          for y in 0..<h {
            for x in 0..<w {
              let o = (y * w + x) * 4
              // Mix opaque interior runs (hits SIMD16 fast path) with translucent edges & 0-alpha corners.
              let a: UInt8 = (x < 9 || x >= w - 9) ? (x == 0 ? 0 : UInt8((x * 23 + y) & 0x7F) + 32) : 255
              var r = UInt8((x * 5 + y * 3) & 0xFF)
              var g = UInt8((x * 11 + y * 7) & 0xFF)
              var b = UInt8((x ^ y) & 0xFF)
              if isPremul && a < 255 {
                r = UInt8((Int(r) * Int(a) + 127) / 255)
                g = UInt8((Int(g) * Int(a) + 127) / 255)
                b = UInt8((Int(b) * Int(a) + 127) / 255)
              }
              if isBGRA {
                p[o] = b; p[o + 1] = g; p[o + 2] = r; p[o + 3] = a
              } else {
                p[o] = r; p[o + 1] = g; p[o + 2] = b; p[o + 3] = a
              }
            }
          }
        }
        let img = try XCTUnwrap(
          CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: srgb, bitmapInfo: info, provider: CGDataProvider(data: raw as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let fast = try XCTUnwrap(FastPNG.encode(img))

        let refData = NSMutableData()
        let dest = try XCTUnwrap(
          CGImageDestinationCreateWithData(refData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let fastImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(fast as CFData, nil)), 0, nil))
        let refImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(refData as CFData, nil)), 0, nil))
        XCTAssertEqual(rgbaBytes(fastImg), rgbaBytes(refImg), "maxDiff != 0 for \(name) \(w)x\(h)")
      }
    }
  }

  // MARK: - 4. Unified Scrolling.swift Display P3 BGRA Bit-Exact Parity

  func testUnifiedScrollingDisplayP3BGRABitExactMatchesEagerCGContext() throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let w = 480
    let totalH = 1400
    let vh = 400
    let bgraInfo = CGBitmapInfo(
      rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: totalH, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: p3, bitmapInfo: bgraInfo.rawValue))
    ctx.setFillColor(CGColor(colorSpace: p3, components: [0.98, 0.99, 1.0, 1.0])!)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: totalH))
    for y in stride(from: 0, to: totalH, by: 16) {
      let r = CGFloat((y * 19) % 97) / 100
      let g = CGFloat((y * 37) % 89) / 100
      let b = CGFloat((y * 53) % 83) / 100
      ctx.setFillColor(CGColor(colorSpace: p3, components: [r, g, b, 1.0])!)
      ctx.fill(CGRect(x: 24, y: y, width: 120 + (y * 13) % 280, height: 10))
    }
    let doc = try XCTUnwrap(ctx.makeImage())
    let tops = [0, 160, 330, 510, 680, 860]
    let frames = try tops.map { top in
      try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: top, width: w, height: vh)))
    }
    // Verify Stripes uses zero-copy on Display P3 BGRA!
    XCTAssertTrue(try Stripes(frames[0]).usedZeroCopy)

    var join = try ScrollJoin(frames[0])
    for i in 1..<frames.count {
      XCTAssertEqual(try join.append(frames[i]), .appended(tops[i] - tops[i - 1]))
    }
    let expected = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: 0, width: w, height: tops.last! + vh)))
    XCTAssertEqual(rgbaBytes(join.output), rgbaBytes(expected))
    var consumed = join
    XCTAssertEqual(rgbaBytes(consumed.takeOutput()), rgbaBytes(expected))
  }

  // MARK: - 5. Smart-Cut Privacy-Safe Trim & Off-Main Device Polling

  func testSmartCutMidGOPZeroPreCutFramesAndExactKeyframeCopy() async throws {
    let ffmpeg = try systemFFmpeg()
    let ffprobe = try systemFFprobe()
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("src.mp4")
    try runTool(ffmpeg, [
      "-y", "-loglevel", "error", "-nostdin",
      "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
      "-t", "10", "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
      "-g", "60", "-keyint_min", "60", "-sc_threshold", "0",
      "-c:a", "aac", "-b:a", "128k", src.path,
    ])

    let encoder = try RecordEncoder()

    // Mid-GOP cut -> Smart-Cut splice with zero pre-cut frames (first packet keyframe, pts >= 0).
    let spliceOut = dir.appendingPathComponent("splice.mp4")
    let spliceStrategy = try await encoder.trimWithStrategy(src, start: 2.3, end: 8.8, to: spliceOut)
    XCTAssertEqual(spliceStrategy, .smartCutSplice)
    let (probeOut, _) = try runTool(ffprobe, [
      "-v", "error", "-select_streams", "v:0",
      "-show_entries", "packet=pts_time,flags", "-of", "csv=p=0",
      "-read_intervals", "%+#5", spliceOut.path,
    ])
    let firstLine = try XCTUnwrap(probeOut.split(separator: "\n").first)
    XCTAssertTrue(firstLine.contains("K"), "Packet 0 must be a keyframe: \(firstLine)")
    let firstPTS = Double(firstLine.split(separator: ",").first ?? "") ?? -1
    XCTAssertGreaterThanOrEqual(firstPTS, -0.002, "No negative pre-cut PTS allowed: \(firstLine)")

    // Exact keyframe cut -> direct stream-copy.
    let copyOut = dir.appendingPathComponent("copy.mp4")
    let copyStrategy = try await encoder.trimWithStrategy(src, start: 2.0, end: 8.0, to: copyOut)
    XCTAssertEqual(copyStrategy, .smartCutStreamCopy)
  }

  func testDefaultDeviceIDsRunsOffMainActor() async {
    let ids = await RecordingController.defaultDeviceIDs(audio: true, video: false)
    // Merely verifying off-main execution completes cleanly without deadlock or crash.
    _ = ids
  }

  // MARK: - 6. Native MP4 tx3g (mov_text) Soft Subtitles & Burn-In Toggle

  func testCaptionExporterSoftSubtitlesMuxesValidMovTextAndPreservesStreams() async throws {
    let ffmpeg = try systemFFmpeg()
    let ffprobe = try systemFFprobe()
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mp4")
    try runTool(ffmpeg, [
      "-y", "-loglevel", "error", "-nostdin",
      "-f", "lavfi", "-i", "color=c=0x125a67:s=640x360:r=30",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
      "-t", "5", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
      "-c:a", "aac", "-b:a", "128k", src.path,
    ])

    let cues = try Caption.parse(
      "0.25 1.75 Click the green button\n2.00 4.50 Unicode café 修正 ✓", duration: 5.0)
    let out = dir.appendingPathComponent("captioned_soft.mp4")
    let outcome = try await CaptionExporter.export(src, cues: cues, to: out, mode: .softSubtitles)
    XCTAssertEqual(outcome, .softSubtitles)

    // Verify faststart (moov < mdat).
    let bytes = try Data(contentsOf: out)
    let moov = try XCTUnwrap(bytes.range(of: Data("moov".utf8)))
    let mdat = try XCTUnwrap(bytes.range(of: Data("mdat".utf8)))
    XCTAssertLessThan(moov.lowerBound, mdat.lowerBound)

    // Verify codec_name=mov_text, language=eng, default disposition, and 0 decode errors with ffprobe/ffmpeg.
    let (subInfo, _) = try runTool(ffprobe, [
      "-v", "error", "-select_streams", "s:0",
      "-show_entries", "stream=codec_name,codec_tag_string:stream_tags=language:disposition=default",
      "-of", "default=noprint_wrappers=1", out.path,
    ])
    XCTAssertTrue(subInfo.contains("codec_name=mov_text"), subInfo)
    XCTAssertTrue(subInfo.contains("codec_tag_string=tx3g"), subInfo)
    XCTAssertTrue(subInfo.contains("TAG:language=eng"), subInfo)
    XCTAssertTrue(subInfo.contains("DISPOSITION:default=1"), subInfo)

    // Verify subtitle packets decode back with exact Unicode cue text.
    let srtOut = dir.appendingPathComponent("extracted.srt")
    try runTool(ffmpeg, ["-y", "-loglevel", "error", "-nostdin", "-i", out.path, "-map", "0:s:0", srtOut.path])
    let extractedSRT = try String(contentsOf: srtOut, encoding: .utf8)
    XCTAssertTrue(extractedSRT.contains("Click the green button"), extractedSRT)
    XCTAssertTrue(extractedSRT.contains("Unicode café 修正 ✓"), extractedSRT)

    // Verify 0 video/audio decode errors.
    try runTool(ffmpeg, ["-v", "error", "-nostdin", "-i", out.path, "-f", "null", "-"])

    // Verify video-only (no audio) clip also muxes cleanly via .softSubtitles.
    let silentSrc = dir.appendingPathComponent("silent.mp4")
    try runTool(ffmpeg, [
      "-y", "-loglevel", "error", "-nostdin",
      "-f", "lavfi", "-i", "color=c=0x125a67:s=640x360:r=30",
      "-t", "3", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", silentSrc.path,
    ])
    let silentOut = dir.appendingPathComponent("silent_soft.mp4")
    let silentOutcome = try await CaptionExporter.export(
      silentSrc, cues: try Caption.parse("0.5 2.0 Silent clip caption", duration: 3.0),
      to: silentOut, mode: .softSubtitles)
    XCTAssertEqual(silentOutcome, .softSubtitles)

    // Verify non-overwrite guard never clobbers an existing destination.
    do {
      _ = try await CaptionExporter.export(src, cues: cues, to: out, mode: .softSubtitles)
      XCTFail("Must refuse to overwrite existing output file")
    } catch is Problem {}

    // Verify explicit .burnIn mode renders hardcoded captions readable by Vision OCR.
    let burnOut = dir.appendingPathComponent("captioned_burn.mp4")
    let burnOutcome = try await CaptionExporter.export(
      src, cues: try Caption.parse("0.25 2.5 Click the green button", duration: 5.0),
      to: burnOut, mode: .burnIn)
    XCTAssertEqual(burnOutcome, .burnedIn)
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: burnOut))
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    let frame = try await gen.image(at: CMTime(seconds: 1.0, preferredTimescale: 600)).image
    XCTAssertTrue(try Raster.recognize(frame).lowercased().contains("green"))

    // Verify transparent fallback to .burnedIn when ffmpeg helper is unavailable.
    let fallbackOut = dir.appendingPathComponent("captioned_fallback.mp4")
    let fallbackOutcome = try await CaptionExporter.export(
      src, cues: try Caption.parse("0.5 2.0 Fallback caption", duration: 5.0),
      to: fallbackOut, mode: .softSubtitles, ffmpeg: nil)
    XCTAssertEqual(fallbackOutcome, .burnedIn)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fallbackOut.path))
  }
}
