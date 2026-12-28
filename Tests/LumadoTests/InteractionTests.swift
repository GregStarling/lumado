import AppKit
import XCTest

@testable import Lumado

final class InteractionTests: XCTestCase {
  @MainActor func testDrawingMouseWorkflow() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = try Studio(at: dir)
    defer {
      model.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    model.addSample()
    XCTAssertEqual(model.items.count, 2)
    XCTAssertEqual(model.current?.version, 2)
    let view = DrawingView(studio: model)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 360), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = view
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func drag(_ tool: Tool, _ x: Int, _ y: Int, _ endX: Int, _ endY: Int) {
      model.tool = tool
      view.mouseDown(with: event(.leftMouseDown, x, y))
      view.mouseDragged(with: event(.leftMouseDragged, endX, endY))
      view.mouseUp(with: event(.leftMouseUp, endX, endY))
    }
    drag(.rectangle, 72, 36, 216, 108)
    XCTAssertEqual(model.current?.art.marks.count, 2)
    drag(.select, 100, 60, 172, 96)
    let moved = try XCTUnwrap(model.current?.art.marks.last)
    XCTAssertEqual(moved.box.minX, 0.2, accuracy: 0.002)
    XCTAssertEqual(moved.box.minY, 0.2, accuracy: 0.002)
    drag(.select, 293, 149, 340, 165)
    XCTAssertGreaterThan(try XCTUnwrap(model.current?.art.marks.last?.box.width), moved.box.width)
    model.deleteMark()
    XCTAssertEqual(model.current?.art.marks.count, 1)
    drag(.arrow, 5, 5, 400, 60)
    drag(.step, 150, 180, 150, 180)
    XCTAssertEqual(model.current?.art.marks.last?.label, "1")
    drag(.crop, 180, 90, 540, 270)
    XCTAssertEqual(model.preview?.width, 720)
    XCTAssertEqual(model.preview?.height, 360)
    model.undo()
    XCTAssertEqual(model.preview?.width, 1440)
    model.redo()
    XCTAssertEqual(model.preview?.width, 720)
    let reopened = try Studio(at: dir)
    XCTAssertEqual(reopened.current?.art, model.current?.art)
    XCTAssertEqual(reopened.preview?.height, 360)
    reopened.indexingJobs.values.forEach { $0.cancel() }
  }
  @MainActor func testSyntheticSelectionAndCancel() async throws {
    _ = NSApplication.shared
    let view = RegionPicker(
      frame: NSRect(x: 0, y: 0, width: 720, height: 360), image: Fixture.card())
    let window = NSWindow(
      contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    var results = [CGRect?]()
    view.finish = { results.append($0) }
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, 540, 270))
    view.mouseUp(with: event(.leftMouseUp, 180, 90))
    view.rightMouseDown(with: event(.rightMouseDown, 330, 100))
    XCTAssertEqual(results, [CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), nil])
  }
}
