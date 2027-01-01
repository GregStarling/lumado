import AppKit
import QuartzCore
import SwiftUI
import XCTest

@testable import Lumado

final class CanvasPerformanceTests: XCTestCase {
  private func makeQuadrantImage(width: Int = 400, height: Int = 200) throws -> CGImage {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // AppKit/CGContext bottom-left origin:
    // Bottom-left = Blue, Bottom-right = Yellow, Top-left = Red, Top-right = Green
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height / 2))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
    return try XCTUnwrap(ctx.makeImage())
  }

  private func makeWhiteImage(width: Int = 400, height: Int = 200) throws -> CGImage {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try XCTUnwrap(ctx.makeImage())
  }

  @MainActor private func mouse(
    _ window: NSWindow, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  @MainActor private func key(
    _ window: NSWindow?, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ chars: String = ""
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil, characters: chars,
      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
  }

  private func pixelRGBA(in image: CGImage, x: Int, yFromBottom: Int) throws -> (UInt8, UInt8, UInt8, UInt8) {
    // CGImage dataProvider stores rows top-to-bottom
    let yFromTop = image.height - 1 - yFromBottom
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    let offset = yFromTop * ctx.bytesPerRow + x * 4
    return (ptr[offset], ptr[offset + 1], ptr[offset + 2], ptr[offset + 3])
  }

  @MainActor private func compositeView(_ view: DrawingView, scale: CGFloat) throws -> CGImage {
    let w = Int(view.bounds.width * scale)
    let h = Int(view.bounds.height * scale)
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.scaleBy(x: scale, y: scale)
    // Render GPU imageLayer + overlayView identically to CoreAnimation compositing
    view.imageLayer.render(in: ctx)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    view.overlayView.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    return try XCTUnwrap(ctx.makeImage())
  }

  @MainActor func testGPULayerVisualParityAt1xAnd2xRetinaAndNoImplicitAnimations() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeQuadrantImage(), showPreview: false)
    let view = DrawingView(studio: studio)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    // Verify layer configuration & disabled implicit CoreAnimation actions
    XCTAssertTrue(view.wantsLayer)
    XCTAssertEqual(view.imageLayer.contentsGravity, .resize)
    XCTAssertEqual(view.imageLayer.frame, CGRect(x: 0, y: 0, width: 400, height: 200))
    for actionKey in ["contents", "bounds", "position", "frame", "hidden"] {
      XCTAssertTrue(view.imageLayer.actions?[actionKey] is NSNull, "Missing NSNull action for \(actionKey)")
    }

    // Verify orientation parity at 1x and 2x Retina (no accidental Y-flip!)
    for scale: CGFloat in [1, 2] {
      let rendered = try compositeView(view, scale: scale)
      XCTAssertEqual(rendered.width, Int(400 * scale))
      XCTAssertEqual(rendered.height, Int(200 * scale))
      let s = Int(scale)
      let bl = try pixelRGBA(in: rendered, x: 50 * s, yFromBottom: 50 * s)
      let br = try pixelRGBA(in: rendered, x: 350 * s, yFromBottom: 50 * s)
      let tl = try pixelRGBA(in: rendered, x: 50 * s, yFromBottom: 150 * s)
      let tr = try pixelRGBA(in: rendered, x: 350 * s, yFromBottom: 150 * s)
      // Bottom-left = Blue, Bottom-right = Yellow, Top-left = Red, Top-right = Green
      XCTAssertGreaterThan(bl.2, 240); XCTAssertLessThan(bl.0, 15)
      XCTAssertGreaterThan(br.0, 240); XCTAssertGreaterThan(br.1, 240); XCTAssertLessThan(br.2, 15)
      XCTAssertGreaterThan(tl.0, 240); XCTAssertLessThan(tl.1, 15)
      XCTAssertGreaterThan(tr.1, 240); XCTAssertLessThan(tr.0, 15)
    }

    // Verify imageLayer contents identity stays untouched across 20 mouseDragged frames
    let previewBeforeDrag = try XCTUnwrap(view.imageLayer.contents) as AnyObject
    studio.tool = .rectangle
    view.mouseDown(with: mouse(window, .leftMouseDown, 40, 40))
    for step in 1...20 {
      view.mouseDragged(with: mouse(window, .leftMouseDragged, CGFloat(40 + step * 10), CGFloat(40 + step * 5)))
      let currentContents = try XCTUnwrap(view.imageLayer.contents) as AnyObject
      XCTAssertTrue(currentContents === previewBeforeDrag, "imageLayer.contents should not change during regular drag")
    }
    view.mouseUp(with: mouse(window, .leftMouseUp, 240, 140))
    let previewAfterCommit = try XCTUnwrap(view.imageLayer.contents) as AnyObject
    XCTAssertFalse(previewAfterCommit === previewBeforeDrag, "imageLayer.contents should update after commit")
  }

  @MainActor func testLiveSpotlightDragCompositePreservesRedactionsAndDimming() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeWhiteImage(), showPreview: false)
    // Add a redaction + an initial spotlight
    let redact = Mark(kind: .redact, points: [CGPoint(x: 0.25, y: 0.3), CGPoint(x: 0.35, y: 0.7)])
    let spot1 = Mark(kind: .spotlight, points: [CGPoint(x: 0.1, y: 0.25), CGPoint(x: 0.5, y: 0.75)])
    studio.edit(Artwork(marks: [redact, spot1]))

    let view = DrawingView(studio: studio)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    // Start dragging a second spotlight
    studio.tool = .spotlight
    view.mouseDown(with: mouse(window, .leftMouseDown, 220, 50))
    view.mouseDragged(with: mouse(window, .leftMouseDragged, 320, 150))

    let live = try compositeView(view, scale: 1)
    // Inside redaction (x=120, y=100) must stay black (never exposed!)
    let redactedPx = try pixelRGBA(in: live, x: 120, yFromBottom: 100)
    XCTAssertEqual(redactedPx.1, 0, accuracy: 2)
    // Inside second draft spotlight (x=270, y=100) must stay bright white
    let brightPx = try pixelRGBA(in: live, x: 270, yFromBottom: 100)
    XCTAssertGreaterThan(brightPx.1, 245)
    // Outside all spotlights (x=370, y=100) must be dimmed once (~171)
    let dimmedPx = try pixelRGBA(in: live, x: 370, yFromBottom: 100)
    XCTAssertEqual(Int(dimmedPx.1), 171, accuracy: 3)

    view.mouseUp(with: mouse(window, .leftMouseUp, 320, 150))

    // Also verify nudging a spotlight mark reuses cached pre-spotlight underlay (0 extra renders)
    let rendersBeforeNudge = view.spotlightUnderlayRenderCount
    studio.tool = .select
    studio.activeMark = 1 // spot1
    let spotStartX = try XCTUnwrap(studio.current?.art.marks[1].points[0].x)
    for _ in 0..<5 {
      view.keyDown(with: key(window, 124, [.option]))
    }
    XCTAssertEqual(view.spotlightUnderlayRenderCount, rendersBeforeNudge, "Spotlight nudge must reuse cached underlay")
    XCTAssertTrue(view.hasPendingNudge)
    view.flushPendingNudge()
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertEqual(
      try XCTUnwrap(studio.current?.art.marks[1].points[0].x),
      spotStartX + 50.0 / 400.0, accuracy: 1e-6)

    // Verify crop preview parity: crop to top-right green quadrant -> imageLayer displays green at 1x & 2x
    studio.add(try makeQuadrantImage(), title: "CropCheck", showPreview: false)
    studio.edit(Artwork(crop: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)))
    for scale: CGFloat in [1, 2] {
      let cropped = try compositeView(view, scale: scale)
      let px = try pixelRGBA(in: cropped, x: 200 * Int(scale), yFromBottom: 100 * Int(scale))
      XCTAssertGreaterThan(px.1, 240); XCTAssertLessThan(px.0, 15); XCTAssertLessThan(px.2, 15)
    }
  }

  @MainActor func testDebouncedArrowNudgeBurstSingleUndoAndFlushInvariants() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeWhiteImage(width: 1000, height: 500), title: "Capture A", showPreview: false)
    studio.edit(Artwork(marks: [
      Mark(kind: .rectangle, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.4)], width: 4)
    ]))
    let capA = try XCTUnwrap(studio.current)
    let startArt = capA.art

    let view = DrawingView(studio: studio)
    view.nudgeDebounceInterval = 0.08
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 250), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    studio.tool = .select
    studio.activeMark = 0
    let undoBeforeBurst = studio.undoList.count

    // 1. 20x rapid arrow-key nudge burst -> deferred commit, immediate coordinates, single undo step
    for _ in 0..<20 {
      view.keyDown(with: key(window, 124, [.option]))
    }
    XCTAssertTrue(view.hasPendingNudge)
    XCTAssertEqual(studio.undoList.count, undoBeforeBurst, "Burst must not synchronously push 20 undo steps")
    let expectedX = startArt.marks[0].points[0].x + 200.0 / 1000.0
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks[0].points[0].x), expectedX, accuracy: 1e-6)

    // Wait for debounce timer to flush
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertEqual(studio.undoList.count, undoBeforeBurst + 1, "20-key burst must collapse into 1 clean undo step")
    XCTAssertEqual(studio.activeMark, 0, "Selection should remain active after nudge flush")
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks[0].points[0].x), expectedX, accuracy: 1e-6)

    // Single undo returns to exact pre-burst position
    studio.undo()
    XCTAssertEqual(studio.current?.art, startArt)

    // 2. Undo mid-nudge: flushes pending nudge first, then reverts cleanly to startArt
    studio.tool = .select
    studio.activeMark = 0
    for _ in 0..<5 { view.keyDown(with: key(window, 124, [.option])) }
    XCTAssertTrue(view.hasPendingNudge)
    studio.undo()
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertEqual(studio.current?.art, startArt)
    studio.redo()
    XCTAssertEqual(
      try XCTUnwrap(studio.current?.art.marks[0].points[0].x),
      startArt.marks[0].points[0].x + 50.0 / 1000.0, accuracy: 1e-6)

    // 3. Delete mid-nudge: flushes nudge, then deletes; 1st undo restores nudged mark, 2nd restores pre-nudge
    studio.tool = .select
    studio.activeMark = 0
    let beforeDeleteNudge = try XCTUnwrap(studio.current?.art.marks[0].points[0].x)
    view.keyDown(with: key(window, 124, [.option]))
    XCTAssertTrue(view.hasPendingNudge)
    view.keyDown(with: key(window, 51))
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertTrue(studio.current?.art.marks.isEmpty == true)
    studio.undo()
    XCTAssertEqual(
      try XCTUnwrap(studio.current?.art.marks[0].points[0].x),
      beforeDeleteNudge + 10.0 / 1000.0, accuracy: 1e-6)
    studio.undo()
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks[0].points[0].x), beforeDeleteNudge, accuracy: 1e-6)

    // 4. Copy mid-nudge: flushes synchronously before rendering clipboard PNG
    studio.tool = .select
    studio.activeMark = 0
    let previewBeforeCopyNudge = try Raster.encode(XCTUnwrap(studio.preview))
    for _ in 0..<8 { view.keyDown(with: key(window, 126, [.option])) }
    XCTAssertTrue(view.hasPendingNudge)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    studio.copyCurrent(to: board)
    XCTAssertFalse(view.hasPendingNudge)
    let copiedData = try XCTUnwrap(board.data(forType: .png))
    XCTAssertNotEqual(copiedData, previewBeforeCopyNudge, "Copied PNG must include flushed nudge")
    XCTAssertEqual(copiedData, try Raster.encode(XCTUnwrap(studio.preview)))

    // 5. Switch captures mid-nudge: flushes capture A before switching to capture B
    let capACurrentID = try XCTUnwrap(studio.selected)
    studio.add(try makeQuadrantImage(), title: "Capture B", showPreview: false)
    let capB = try XCTUnwrap(studio.current)
    let capARef = try XCTUnwrap(studio.items.first { $0.id == capACurrentID })
    studio.select(capARef)
    studio.tool = .select
    studio.activeMark = 0
    let preSwitchX = try XCTUnwrap(studio.current?.art.marks[0].points[0].x)
    for _ in 0..<4 { view.keyDown(with: key(window, 124, [.option])) }
    XCTAssertTrue(view.hasPendingNudge)
    studio.select(capB)
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertTrue(studio.current?.art.marks.isEmpty == true, "Capture B must remain untouched")
    let updatedCapA = try XCTUnwrap(studio.items.first { $0.id == capARef.id })
    XCTAssertEqual(updatedCapA.art.marks[0].points[0].x, preSwitchX + 40.0 / 1000.0, accuracy: 1e-6)

    // 6. Escape, tool change, color/width restyle, mouseDown, resignFirstResponder, window removal flush
    studio.select(updatedCapA)
    studio.tool = .select
    studio.activeMark = 0
    view.keyDown(with: key(window, 124))
    XCTAssertTrue(view.hasPendingNudge)
    studio.toolbarWidth = 10
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertEqual(studio.current?.art.marks[0].width, 10)

    view.keyDown(with: key(window, 124))
    XCTAssertTrue(view.hasPendingNudge)
    view.keyDown(with: key(window, 53)) // Escape
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertNil(studio.activeMark)

    studio.activeMark = 0
    view.keyDown(with: key(window, 124))
    XCTAssertTrue(view.hasPendingNudge)
    _ = view.resignFirstResponder()
    XCTAssertFalse(view.hasPendingNudge)

    studio.activeMark = 0
    view.keyDown(with: key(window, 124))
    XCTAssertTrue(view.hasPendingNudge)
    window.contentView = nil // triggers viewWillMove(toWindow: nil)
    XCTAssertFalse(view.hasPendingNudge)
  }

  @MainActor func testSpotlightUnderlayCacheHitsInvalidatesAndReleasesOnCaptureSwitch() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeWhiteImage(), title: "First", showPreview: false)
    let redact = Mark(kind: .redact, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.2, y: 0.2)])
    let spot = Mark(kind: .spotlight, points: [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.6, y: 0.7)])
    studio.edit(Artwork(marks: [redact, spot]))
    let first = try XCTUnwrap(studio.current)

    studio.add(try makeQuadrantImage(), title: "Second", showPreview: false)
    let second = try XCTUnwrap(studio.current)
    studio.select(first)

    let view = DrawingView(studio: studio)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    // Cold spotlight click renders underlay once
    studio.tool = .spotlight
    XCTAssertFalse(view.hasCachedSpotlightUnderlay)
    view.mouseDown(with: mouse(window, .leftMouseDown, 200, 100))
    view.mouseUp(with: mouse(window, .leftMouseUp, 200, 100))
    XCTAssertTrue(view.hasCachedSpotlightUnderlay)
    XCTAssertEqual(view.spotlightUnderlayRenderCount, 1)

    // 5 repeated spotlight clicks hit cache (0 additional renders)
    for _ in 0..<5 {
      view.mouseDown(with: mouse(window, .leftMouseDown, 210, 110))
      view.mouseDragged(with: mouse(window, .leftMouseDragged, 260, 140))
      view.mouseUp(with: mouse(window, .leftMouseUp, 260, 140))
    }
    XCTAssertEqual(view.spotlightUnderlayRenderCount, 1, "Adding/dragging spotlights must reuse cached pre-spotlight underlay")

    // Adding a non-spotlight mark invalidates cache -> next spotlight click re-renders once
    var art = try XCTUnwrap(studio.current?.art)
    art.marks.append(Mark(kind: .rectangle, points: [CGPoint(x: 0.7, y: 0.1), CGPoint(x: 0.9, y: 0.3)]))
    studio.edit(art)
    studio.tool = .spotlight
    view.mouseDown(with: mouse(window, .leftMouseDown, 200, 100))
    view.mouseUp(with: mouse(window, .leftMouseUp, 200, 100))
    XCTAssertEqual(view.spotlightUnderlayRenderCount, 2, "Editing a non-spotlight mark must invalidate underlay cache")

    // Switching captures immediately releases cached underlay CGImage
    studio.select(second)
    XCTAssertFalse(view.hasCachedSpotlightUnderlay, "Switching captures must release cached underlay immediately")
  }

  @MainActor func testBadConditionsZoomDuringDrag500PtPenAndHugeAccountNudge() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeQuadrantImage(width: 800, height: 400), title: "ZoomTarget", showPreview: false)
    let view = DrawingView(studio: studio)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    // 1. Zoom 1x -> 4x during active drag updates imageLayer.frame and commits exact normalized coords
    studio.tool = .rectangle
    view.mouseDown(with: mouse(window, .leftMouseDown, 100, 50)) // (0.25, 0.25) at 1x
    view.setFrameSize(NSSize(width: 1600, height: 800)) // 4x zoom mid-drag!
    XCTAssertEqual(view.imageLayer.frame, CGRect(x: 0, y: 0, width: 1600, height: 800))
    view.mouseDragged(with: mouse(window, .leftMouseDragged, 1200, 600)) // (0.75, 0.75) at 4x
    view.mouseUp(with: mouse(window, .leftMouseUp, 1200, 600))
    let rectMark = try XCTUnwrap(studio.current?.art.marks.last)
    XCTAssertEqual(rectMark.box.minX, 0.25, accuracy: 0.005)
    XCTAssertEqual(rectMark.box.minY, 0.25, accuracy: 0.005)
    XCTAssertEqual(rectMark.box.maxX, 0.75, accuracy: 0.005)
    XCTAssertEqual(rectMark.box.maxY, 0.75, accuracy: 0.005)

    // 2. 500-point freehand pen stroke drag
    view.setFrameSize(NSSize(width: 400, height: 200))
    studio.tool = .pen
    let layerBeforePen = try XCTUnwrap(view.imageLayer.contents) as AnyObject
    view.mouseDown(with: mouse(window, .leftMouseDown, 20, 100))
    for i in 1...500 {
      let t = CGFloat(i) / 500.0
      view.mouseDragged(with: mouse(window, .leftMouseDragged, 20 + t * 360, 100 + sin(t * 20) * 40))
    }
    XCTAssertTrue((try XCTUnwrap(view.imageLayer.contents) as AnyObject) === layerBeforePen)
    view.mouseUp(with: mouse(window, .leftMouseUp, 380, 100))
    XCTAssertEqual(studio.current?.art.marks.last?.points.count, 501)

    // 3. Huge account (5,000 items in library) + 20x rapid nudge burst + removing capture mid-nudge
    let extra = (0..<5000).map { idx in
      Capture(group: "g\(idx)", version: 1, title: "Capture \(idx)", suffix: "png")
    }
    studio.items.append(contentsOf: extra)
    XCTAssertGreaterThanOrEqual(studio.items.count, 5001)

    studio.tool = .select
    studio.activeMark = 0
    let t0 = CFAbsoluteTimeGetCurrent()
    for _ in 0..<20 {
      view.keyDown(with: key(window, 124, [.option]))
    }
    let burstMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    XCTAssertLessThan(burstMs, 100.0, "20x nudge burst with 5,000 items should stay fast (measured \(burstMs) ms)")
    XCTAssertTrue(view.hasPendingNudge)

    // Removing the selected capture mid-nudge discards pending nudge safely without crashing
    if let selectedCap = studio.items.first(where: { $0.id == studio.selected }) {
      studio.remove(selectedCap)
    }
    XCTAssertFalse(view.hasPendingNudge)
    XCTAssertNil(studio.pendingMarkOverride)
  }

  @MainActor func testDebouncedColorPickerDragSingleUndoLiveOverlayAndPinFlush() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }

    studio.add(try makeWhiteImage(width: 800, height: 400), title: "ColorTarget", showPreview: false)
    let startMark = Mark(
      kind: .rectangle, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)],
      rgb: [1, 0, 0], width: 12)
    studio.edit(Artwork(marks: [startMark]))
    let startArt = try XCTUnwrap(studio.current?.art)

    let view = DrawingView(studio: studio)
    view.nudgeDebounceInterval = 0.08
    studio.restyleDebounceInterval = 0.08
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()

    studio.tool = .select
    studio.activeMark = 0
    let undoBefore = studio.undoList.count

    // 1. 60-tick rapid ColorPicker drag -> deferred commit, 0 undo growth during drag, live overlay color
    let t0 = CFAbsoluteTimeGetCurrent()
    for tick in 1...60 {
      let t = CGFloat(tick) / 60.0
      studio.toolbarColor = Color(.sRGB, red: 1.0 - t, green: t, blue: 0.25)
    }
    let dragMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    XCTAssertLessThan(dragMs, 50.0, "60-tick ColorPicker drag should stay fast (measured \(dragMs) ms)")
    XCTAssertTrue(studio.hasPendingRestyle)
    XCTAssertEqual(studio.undoList.count, undoBefore, "60-tick ColorPicker drag must not push 60 undo entries")
    let liveMark = try XCTUnwrap(studio.current?.art.marks.first)
    XCTAssertEqual(liveMark.rgb[0], 0.0, accuracy: 0.01)
    XCTAssertEqual(liveMark.rgb[1], 1.0, accuracy: 0.01)
    XCTAssertEqual(liveMark.rgb[2], 0.25, accuracy: 0.01)

    // Live overlay displays the new green border before debounce flush
    let liveComposite = try compositeView(view, scale: 1)
    let liveBorderPx = try pixelRGBA(in: liveComposite, x: 80, yFromBottom: 100)
    XCTAssertGreaterThan(liveBorderPx.1, 200, "Overlay should show live green stroke before flush")

    // Wait for debounce timer to flush into a single undo entry
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertFalse(studio.hasPendingRestyle)
    XCTAssertEqual(studio.undoList.count, undoBefore + 1, "60-tick drag must coalesce into 1 undo step")
    XCTAssertEqual(studio.activeMark, 0, "Selection must remain active after color restyle flush")

    // Single undo reverts cleanly to exact pre-drag color
    studio.undo()
    XCTAssertEqual(studio.current?.art, startArt)

    // 2. Pin button flushes pending arrow nudge synchronously before invoking onPin(image)
    studio.tool = .select
    studio.activeMark = 0
    let preNudgePNG = try Raster.encode(XCTUnwrap(studio.preview))
    for _ in 0..<6 {
      view.keyDown(with: key(window, 124, [.option]))
    }
    XCTAssertTrue(view.hasPendingNudge)
    var pinnedImage: CGImage?
    studio.onPin = { pinnedImage = $0 }
    studio.pinCurrent()
    XCTAssertFalse(view.hasPendingNudge)
    let pinnedNudgePNG = try Raster.encode(XCTUnwrap(pinnedImage))
    XCTAssertNotEqual(pinnedNudgePNG, preNudgePNG, "Pin must include flushed arrow nudge")
    XCTAssertEqual(pinnedNudgePNG, try Raster.encode(XCTUnwrap(studio.preview)))

    // 3. Pin button flushes pending ColorPicker drag synchronously before invoking onPin(image)
    studio.tool = .select
    studio.activeMark = 0
    let preColorPNG = try Raster.encode(XCTUnwrap(studio.preview))
    studio.toolbarColor = Color(.sRGB, red: 0, green: 0, blue: 1)
    XCTAssertTrue(studio.hasPendingRestyle)
    pinnedImage = nil
    studio.pinCurrent()
    XCTAssertFalse(studio.hasPendingRestyle)
    let pinnedColorPNG = try Raster.encode(XCTUnwrap(pinnedImage))
    XCTAssertNotEqual(pinnedColorPNG, preColorPNG, "Pin must include flushed color restyle")
    XCTAssertEqual(pinnedColorPNG, try Raster.encode(XCTUnwrap(studio.preview)))

    // 4. Deleting selected capture mid-color-drag cleans up safely
    studio.tool = .select
    studio.activeMark = 0
    studio.toolbarColor = Color(.sRGB, red: 0.5, green: 0.2, blue: 0.8)
    XCTAssertTrue(studio.hasPendingRestyle)
    if let cap = studio.items.first(where: { $0.id == studio.selected }) {
      studio.remove(cap)
    }
    XCTAssertFalse(studio.hasPendingRestyle)
    XCTAssertNil(studio.pendingMarkOverride)
  }
}
