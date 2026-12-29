import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Lumado

final class RouteTests: XCTestCase {
  @MainActor func testEscapeDiscardsAndUnregistersDuringFinalRead() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    let capture = Screenshot(studio, preflight: { true }, request: { false })
    let app = AppDelegate()
    app.capturer = capture
    app.recorder = RecordingController(directory: dir) { _ in }
    XCTAssertTrue(app.canRelaunchForUpdate)
    defer {
      capture.dismiss()
      capture.scrolling?.finish(false)
      try? FileManager.default.removeItem(at: dir)
    }
    capture.take(.area(nil, nil), mode: .scroll)
    for _ in 0..<100 where capture.busy { try await Task.sleep(for: .milliseconds(10)) }
    let picker = try XCTUnwrap(capture.overlays.first?.contentView as? RegionPicker)
    XCTAssertFalse(app.canRelaunchForUpdate)
    picker.finish?(unitSquare)
    let session = try XCTUnwrap(capture.scrolling)
    XCTAssertFalse(app.canRelaunchForUpdate)
    session.requestFinish()
    XCTAssertTrue(session.finishing)
    XCTAssertFalse(app.canRelaunchForUpdate)

    // Dispatch a hotkey notification inside this test process only.
    var ref: EventRef?
    XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
      GetCurrentEventTime(), 0, &ref), noErr)
    let event = try XCTUnwrap(ref)
    defer { ReleaseEvent(event) }
    var key = EventHotKeyID(signature: 0x5343_524C, id: 1)
    XCTAssertEqual(SetEventParameter(event, EventParamName(kEventParamDirectObject),
      EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key), noErr)
    XCTAssertEqual(SendEventToEventTarget(event, GetApplicationEventTarget()), noErr)
    XCTAssertNil(capture.scrolling)
    XCTAssertTrue(app.canRelaunchForUpdate)
    XCTAssertNotEqual(SendEventToEventTarget(event, GetApplicationEventTarget()), noErr)
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertTrue(studio.items.isEmpty)
  }

  @MainActor func testHiddenRingAtSelectionTimerAndFinish() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    let capture = Screenshot(studio, preflight: { true }, request: { false })
    defer {
      capture.dismiss()
      capture.scrolling?.finish(false)
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    typealias Recorder = Screenshot.SCScreenshotManager
    Recorder.reads = []
    Recorder.generations = []
    capture.take(.area(nil, nil), mode: .scroll)
    for _ in 0..<100 where capture.busy { try await Task.sleep(for: .milliseconds(10)) }
    let picker = try XCTUnwrap(capture.overlays.first?.contentView as? RegionPicker)
    XCTAssertTrue(picker.scrollMode)
    let start = Recorder.reads.count
    _ = try XCTUnwrap(Recorder.reads.first)
    XCTAssertTrue(Recorder.reads.allSatisfy { $0 }, "First display read leaked a helper")
    picker.finish?(CGRect(x: 0, y: 0, width: 1, height: 1))
    let session = try XCTUnwrap(capture.scrolling)
    for _ in 0..<100 where Recorder.reads.count == start {
      try await Task.sleep(for: .milliseconds(20))
    }
    let timed = Recorder.reads.count
    XCTAssertGreaterThan(timed, start)
    XCTAssertTrue(Recorder.reads.dropFirst(start).allSatisfy { $0 }, "Timed read leaked a helper")
    session.requestFinish()
    for _ in 0..<100 where capture.scrolling != nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(capture.scrolling)
    XCTAssertGreaterThan(Recorder.reads.count, timed)
    XCTAssertTrue(Recorder.reads.dropFirst(timed).allSatisfy { $0 }, "Final read leaked a helper")
    let generations = Recorder.generations.dropFirst(start - 1)
    for (prior, next) in zip(generations, generations.dropFirst()) {
      XCTAssertGreaterThan(next, prior, "A sample reused the previous pointer IDs")
    }
    XCTAssertEqual(studio.items.count, 1)
    let file = studio.library.original(try XCTUnwrap(studio.current))
    let image = try Raster.load(file)
    let pixels = NSBitmapImageRep(cgImage: image)
    func red(_ x: Int) throws -> CGFloat {
      let color = try XCTUnwrap(pixels.colorAt(x: x, y: 160)?.usingColorSpace(.sRGB))
      return color.redComponent
    }
    XCTAssertLessThan(try red(60), 0.1, "Page artwork should remain")
    XCTAssertGreaterThan(try red(160), 0.99, "Pointer layer should be absent")
  }
}

extension RouteTests {
  /// Only the in-memory catalog is visible to these calls. No access prompts,
  /// display capture or changes to system privacy settings.
  @MainActor func testRecaptureAfterPermissionAndDisplayChanges() async throws {
    typealias Catalog = Screenshot.SCShareableContent
    typealias Recorder = Screenshot.SCScreenshotManager
    let main = Screenshot.SCDisplay(displayID: 11, frame: CGRect(x: 0, y: 0, width: 640, height: 480))
    let other = Screenshot.SCDisplay(
      displayID: 22, frame: CGRect(x: -320, y: -80, width: 320, height: 320))
    let region = Region(display: 22, rect: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: root)
    var granted = false, requests = 0, visits = 0
    let capture = Screenshot(
      studio, preflight: { granted },
      request: { requests += 1; return false })
    capture.onSettings = { visits += 1 }
    Catalog.testDisplays = [main, other]
    Recorder.selected = []
    defer {
      Catalog.testDisplays = nil
      Recorder.selected = []
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    func recapture() async throws {
      capture.take(.area(region, studio.current))
      for _ in 0..<100 where capture.busy { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertFalse(capture.busy)
    }
    try await recapture()
    XCTAssertEqual(visits, 1)
    XCTAssertTrue(Recorder.selected.isEmpty)
    XCTAssertTrue(studio.items.isEmpty)
    granted = true
    try await recapture()
    XCTAssertEqual(Recorder.selected, [22])
    let first = try XCTUnwrap(studio.current)
    XCTAssertEqual(first.region, region)
    XCTAssertEqual(studio.preview?.width, 160)
    XCTAssertEqual(studio.preview?.height, 80)
    granted = false
    try await recapture()
    XCTAssertEqual(requests, 2)
    XCTAssertEqual(visits, 2)
    XCTAssertEqual(studio.selected, first.id)
    granted = true
    Catalog.testDisplays = [main]
    try await recapture()
    XCTAssertTrue(studio.failure?.contains("disconnected") == true)
    XCTAssertEqual(Recorder.selected, [22])
    XCTAssertEqual(studio.items.count, 1)
    studio.failure = nil
    Catalog.testDisplays = [other, main]
    try await recapture()
    XCTAssertEqual(Recorder.selected, [22, 22])
    XCTAssertEqual(studio.current?.group, first.group)
    XCTAssertEqual(studio.current?.version, 2)
    XCTAssertEqual(try studio.library.load().count, 2)
  }
}
