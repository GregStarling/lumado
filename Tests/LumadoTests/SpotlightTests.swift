import AVFoundation
import AppKit
import SwiftUI
import XCTest

@testable import Lumado

final class SpotlightTests: XCTestCase {
  private func whiteImage() throws -> CGImage {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
    return try XCTUnwrap(context.makeImage())
  }

  func testBrightRegionsAreAUnionAndNeverExposeRedactions() throws {
    let base = try whiteImage()
    let a = Mark(
      kind: .spotlight, points: [.init(x: 0.5, y: 0.75), .init(x: 0.1, y: 0.25)],
      rgb: [1, 0.35, 0.55])
    let b = Mark(kind: .spotlight, points: [.init(x: 0.4, y: 0.25), .init(x: 0.65, y: 0.75)])
    let redact = Mark(kind: .redact, points: [.init(x: 0.25, y: 0.3), .init(x: 0.35, y: 0.7)])
    let art = Artwork(marks: [redact, a, b])
    // Check the exported sRGB bytes directly. NSBitmapImageRep.colorAt can
    // reinterpret a CGImage using the host display's color profile.
    let rendered = try art.render(base)
    let bytes = try XCTUnwrap(rendered.dataProvider?.data) as Data
    XCTAssertEqual(rendered.colorSpace?.name, CGColorSpace.sRGB)
    XCTAssertEqual(rendered.bitsPerPixel, 32)
    func green(_ x: Int) -> Int { Int(bytes[100 * rendered.bytesPerRow + 4 * x + 1]) }
    for x in [70, 180, 230] { XCTAssertEqual(green(x), 255) }
    XCTAssertEqual(green(120), 0)
    XCTAssertEqual(green(320), 171, accuracy: 1)
    XCTAssertEqual(green(40), 89, accuracy: 1)
    let clipped = try Artwork(marks: [a], crop: CGRect(x: 0.7, y: 0, width: 0.3, height: 1)).render(
      base)
    let clear = NSBitmapImageRep(cgImage: clipped)
    XCTAssertEqual(try XCTUnwrap(clear.colorAt(x: 15, y: 100)).greenComponent, 1, accuracy: 0.01)
    XCTAssertEqual(Set(Tool.allCases.map(\.key)).count, Tool.allCases.count)
    XCTAssertEqual(Tool.highlight.key, "h")
  }

  @MainActor func testDragMoveResizeUndoExportAndReopen() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let board = NSPasteboard.withUniqueName()
    let studio = try Studio(at: dir)
    defer {
      for job in studio.indexingJobs.values { job.cancel() }
      board.releaseGlobally()
      try? FileManager.default.removeItem(at: dir)
    }
    studio.add(try whiteImage(), showPreview: false)
    let view = DrawingView(studio: studio)
    let w = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    w.contentView = view
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func drag(_ tool: Tool, _ x: Int, _ y: Int, _ endX: Int, _ endY: Int) {
      studio.tool = tool
      view.mouseDown(with: mouse(.leftMouseDown, x, y))
      view.mouseDragged(with: mouse(.leftMouseDragged, endX, endY))
      view.mouseUp(with: mouse(.leftMouseUp, endX, endY))
    }
    drag(.spotlight, 40, 40, 40, 41)
    XCTAssertEqual(studio.current?.art.marks.count, 0)
    drag(.spotlight, 40, 40, 160, 120)
    let original = try XCTUnwrap(studio.current?.art.marks.first)
    XCTAssertEqual(original.kind, .spotlight)
    XCTAssertEqual(original.rgb[1], 0.35, accuracy: 0.01)
    drag(.select, 90, 80, 130, 100)
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks.first?.box.minX), 0.2, accuracy: 0.001)
    drag(.select, 205, 145, 245, 165)
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks.first?.box.width), 0.4, accuracy: 0.001)
    studio.undo()
    XCTAssertEqual(try XCTUnwrap(studio.current?.art.marks.first?.box.width), 0.3, accuracy: 0.001)
    studio.redo()
    studio.activeMark = 0
    let defaults = (studio.spotlightColor, studio.color, studio.stroke)
    let before = try Raster.encode(XCTUnwrap(studio.preview))
    studio.toolbarColor = Color(.sRGB, red: 0, green: 1, blue: 0)
    studio.toolbarWidth = 16
    XCTAssertEqual(studio.toolbarWidth, 16)
    let restyled = try XCTUnwrap(studio.current?.art.marks.first)
    XCTAssertEqual(restyled.rgb[1], 1, accuracy: 0.001)
    XCTAssertEqual(restyled.rgb[0], 0, accuracy: 0.001)
    XCTAssertEqual(restyled.width, 16)
    XCTAssertEqual(studio.activeMark, 0)
    XCTAssertNotEqual(try Raster.encode(XCTUnwrap(studio.preview)), before)
    studio.undo()
    XCTAssertEqual(studio.current?.art.marks.first?.width, original.width)
    studio.undo()
    XCTAssertEqual(try Raster.encode(XCTUnwrap(studio.preview)), before)
    studio.redo()
    studio.redo()
    XCTAssertEqual(studio.current?.art.marks.first, restyled)
    XCTAssertEqual(studio.spotlightColor, defaults.0)
    XCTAssertEqual(studio.color, defaults.1)
    XCTAssertEqual(studio.stroke, defaults.2)
    let snapshot = try XCTUnwrap(studio.current)
    let expected = try Raster.encode(XCTUnwrap(studio.preview))
    studio.copy(snapshot, pasteboard: board)
    XCTAssertEqual(board.data(forType: .png), expected)
    let path = try studio.exported(snapshot)
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    XCTAssertEqual(try Data(contentsOf: path), expected)
    var shared: Data?
    studio.onShare = { file, _ in shared = try? Data(contentsOf: file) }
    studio.share(snapshot)
    XCTAssertEqual(shared, expected)
    let reopened = try Studio(at: dir)
    defer { for job in reopened.indexingJobs.values { job.cancel() } }
    XCTAssertEqual(reopened.current?.art, snapshot.art)
    XCTAssertEqual(try Raster.encode(XCTUnwrap(reopened.preview)), expected)
    XCTAssertNotEqual(try Data(contentsOf: studio.library.original(snapshot)), expected)
    studio.activeMark = 0
    studio.deleteMark()
    XCTAssertTrue(studio.current?.art.marks.isEmpty == true)
  }

  @MainActor func testAccessActionsAreExplicitAndIndependent() async throws {
    var permissions = AccessState()
    var requests = [AVMediaType]()
    var opened = [URL]()
    let access = MacAccess(
      read: { permissions },
      request: { type in
        requests.append(type)
        if type == .video {
          permissions.camera = .denied
        } else {
          permissions.microphone = .authorized
        }
      },
      open: {
        opened.append($0)
        return true
      })
    access.refresh()
    XCTAssertTrue(requests.isEmpty)
    XCTAssertTrue(opened.isEmpty)
    access.openPane()
    XCTAssertEqual(opened.last?.query, "Privacy_ScreenCapture")
    XCTAssertFalse(access.state.screen)
    await access.choose(.camera)
    XCTAssertEqual(requests, [.video])
    XCTAssertEqual(access.state.camera, .denied)
    XCTAssertEqual(access.state.microphone, .notDetermined)
    await access.choose(.camera)
    XCTAssertEqual(opened.last?.query, "Privacy_Camera")
    await access.choose(.microphone)
    XCTAssertEqual(requests, [.video, .audio])
    XCTAssertEqual(access.state.microphone, .authorized)
    permissions.screen = true
    permissions.camera = .restricted
    await access.choose(.camera)
    XCTAssertTrue(access.state.screen)
    XCTAssertEqual(opened.count, 2)
    XCTAssertEqual(requests.count, 2)
    let unavailable = MacAccess(read: { AccessState() }, open: { _ in false })
    unavailable.openPane()
    XCTAssertTrue(unavailable.message.contains("Screen & System Audio Recording"))
  }

  @MainActor func testManualRecoveryClearsOnlyTheRelevantInstructions() async {
    var reported = AccessState(screen: false, microphone: .denied, camera: .denied)
    let access = MacAccess(
      read: { reported }, request: { _ in XCTFail("Unexpected device prompt") },
      open: { _ in false })
    access.openPane()
    reported.camera = .authorized
    access.refresh()
    XCTAssertTrue(access.message.contains("Screen & System Audio Recording"))
    reported.screen = true
    access.refresh()
    XCTAssertTrue(access.message.isEmpty)
    await access.choose(.microphone)
    XCTAssertTrue(access.message.contains("Microphone"))
    reported.screen = false
    access.refresh()
    XCTAssertTrue(access.message.contains("Microphone"))
    reported.microphone = .authorized
    access.refresh()
    XCTAssertTrue(access.message.isEmpty)
  }

  @MainActor func testRevocationAndRecoveryDoNotPromptOnRefresh() async {
    let enabled = AccessState(screen: true, microphone: .authorized, camera: .authorized)
    var reported = enabled
    var opened = [URL]()
    let access = MacAccess(
      read: { reported }, request: { _ in XCTFail("Unexpected device prompt") },
      open: { opened.append($0); return true })
    XCTAssertEqual(access.state, enabled)
    reported = AccessState(screen: false, microphone: .denied, camera: .restricted)
    for _ in 0..<2 {
      access.refresh()
      XCTAssertEqual(access.state, reported)
    }
    XCTAssertTrue(opened.isEmpty)
    await access.choose(.camera)
    XCTAssertTrue(opened.isEmpty)
    await access.choose(.microphone)
    XCTAssertEqual(opened.map { $0.query }, ["Privacy_Microphone"])
    reported = enabled
    access.refresh()
    XCTAssertEqual(access.state, enabled)
    XCTAssertEqual(opened.count, 1)
    XCTAssertNil(access.pending)
  }

  @MainActor func testDraggingProvidesTheActualApplicationFileURL() async throws {
    _ = NSApplication.shared
    let url = URL(fileURLWithPath: "/Applications/Lumado.app", isDirectory: true)
    let access = MacAccess(read: { AccessState() }, request: { _ in }, open: { _ in false })
    let host = NSHostingView(rootView: AccessGuide(access: access, appURL: url, done: {}))
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    func source(_ view: NSView) -> AppDragSource? {
      if let v = view as? AppDragSource { return v }
      return view.subviews.compactMap { source($0) }.first
    }
    let tile = try XCTUnwrap(source(host))
    XCTAssertGreaterThan(tile.bounds.width, 280)
    XCTAssertGreaterThan(tile.bounds.height, 50)
    let icon = CGPoint(x: 34, y: tile.bounds.midY)
    // AppKit hitTest takes the point in the superview's coordinates.
    let parentPoint = tile.convert(icon, to: host.superview)
    XCTAssertTrue(host.hitTest(parentPoint) === tile)
    let drag = tile.draggingItem(at: icon)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let writer = try XCTUnwrap(drag.item as? NSPasteboardWriting)
    XCTAssertTrue(board.writeObjects([writer]))
    XCTAssertTrue(board.types?.contains(.fileURL) == true)
    let files = try XCTUnwrap(
      board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        as? [URL])
    XCTAssertEqual(files, [url])
  }
}
