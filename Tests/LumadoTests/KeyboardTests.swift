import AppKit
import SwiftUI
import XCTest

@testable import Lumado

final class KeyboardTests: XCTestCase {
  @MainActor private func press(
    _ view: NSView, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ key: String = ""
  ) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: key,
      charactersIgnoringModifiers: key,
      isARepeat: false, keyCode: code)!
    view.keyDown(with: event)
  }

  @MainActor func testKeyboardSelectionConfirmCancelAndBounds() async throws {
    _ = NSApplication.shared
    let frame = CGRect(x: 0, y: 0, width: 800, height: 400)
    let picker = RegionPicker(frame: frame, image: Fixture.card())
    var results = [CGRect?]()
    picker.finish = { results.append($0) }
    XCTAssertEqual(picker.accessibilityLabel(), "Screenshot area")
    XCTAssertTrue(picker.isAccessibilityElement())
    press(picker, 124, [.option])
    press(picker, 126, [.shift])
    XCTAssertEqual(picker.selection, CGRect(x: 210, y: 100, width: 400, height: 201))
    XCTAssertEqual(picker.accessibilityValue() as? String, "400 by 201 points, left 210, top 99")
    let motion = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: CGPoint(x: 797, y: 397), modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
    picker.mouseMoved(with: motion)
    XCTAssertEqual(picker.selection, CGRect(x: 210, y: 100, width: 400, height: 201))
    press(picker, 36)
    press(picker, 53)
    XCTAssertEqual(
      results, [CGRect(x: 210.0 / 800, y: 0.25, width: 0.5, height: 201.0 / 400), nil])
    for _ in 0..<50 { press(picker, 123, [.option]) }
    XCTAssertEqual(picker.selection.minX, 0)
    let screen = try XCTUnwrap(NSScreen.screens.first)
    var recording: CGRect?
    let panel = RecordSelectionWindow(display: screen) { recording = $0 }
    let area = try XCTUnwrap(panel.contentView)
    XCTAssertFalse(panel.isVisible)
    XCTAssertEqual(area.accessibilityLabel(), "Recording area")
    press(area, 124)
    for _ in 0..<Int(screen.frame.width / 10) { press(area, 123, [.shift, .option]) }
    press(area, 36)
    XCTAssertEqual(recording?.width, 48)
    XCTAssertTrue(screen.frame.contains(try XCTUnwrap(recording)))
    press(area, 53)
    XCTAssertNil(recording)
  }
  @MainActor func testMagnifierLeavesSpaceForTheSelectedArea() {
    let frame = CGRect(x: 0, y: 0, width: 720, height: 360)
    let picker = RegionPicker(frame: frame, image: Fixture.card())
    picker.anchor = CGPoint(x: 96, y: 280)
    picker.point = CGPoint(x: 617, y: 104)
    XCTAssertFalse(picker.magnifierFrame.intersects(picker.selection))
    for p in [CGPoint(x: 688, y: 42), .zero, CGPoint(x: 720, y: 360)] {
      picker.point = p
      XCTAssertTrue(frame.contains(picker.magnifierFrame))
      XCTAssertFalse(picker.magnifierFrame.contains(p))
      XCTAssertGreaterThanOrEqual(picker.magnifierFrame.height, 64)
    }
  }
  @MainActor func testRetinaSelectionAndEditorCropStayPixelExact() async throws {
    _ = NSApplication.shared
    let image = Fixture.card(width: 1440, height: 900)
    let picker = RegionPicker(frame: CGRect(x: 0, y: 0, width: 720, height: 450), image: image)
    var selected: CGRect?
    picker.finish = { selected = $0 }
    for index in 1...60 {
      press(picker, index.isMultiple(of: 2) ? 124 : 126)
      press(picker, 36)
      let rect = try XCTUnwrap(selected)
      let capture = try Region(display: 1, rect: rect).crop(image)
      let edited = try Artwork(crop: rect).render(image)
      for crop in [capture, edited] {
        XCTAssertEqual(crop.width, 720)
        XCTAssertEqual(crop.height, 450)
      }
    }
    let fractional = CGRect(x: 0.1251, y: 0.2501, width: 0.5, height: 0.5)
    XCTAssertEqual(fractional.imagePixels(in: image), CGRect(x: 180, y: 224, width: 721, height: 451))
  }
  @MainActor func testEditSelectedMarkByKeyboardAndUndo() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let s = try Studio(at: root)
    defer {
      s.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    s.addSample()
    let view = DrawingView(studio: s)
    let start = try XCTUnwrap(s.current?.art)
    XCTAssertEqual(view.accessibilityLabel(), "Image markup canvas")
    press(view, 30, [], "]")
    XCTAssertEqual(s.activeMark, 0)
    XCTAssertEqual(
      view.accessibilityValue() as? String, start.marks[0].kind.rawValue.capitalized + " 1 of 1")
    press(view, 124, [.option])
    let moved = try XCTUnwrap(s.current?.art.marks.first)
    XCTAssertEqual(moved.points[0].x, start.marks[0].points[0].x + 10.0 / 1440, accuracy: 0.00001)
    press(view, 51)
    XCTAssertTrue(s.current!.art.marks.isEmpty)
    s.undo()
    XCTAssertEqual(s.current?.art.marks, [moved])
    s.undo()
    XCTAssertEqual(s.current?.art, start)
    press(view, 33, [], "[")
    press(view, 53)
    XCTAssertNil(s.activeMark)
    press(view, 15, [], "r")
    XCTAssertEqual(s.tool, .rectangle)
  }

}
