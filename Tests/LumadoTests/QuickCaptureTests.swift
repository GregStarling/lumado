import AppKit
import SwiftUI
import XCTest

@testable import Lumado

final class QuickCaptureTests: XCTestCase {
  @MainActor func testRecordAndGIFStayInQuickCaptureAndCloseBackToHome() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    let window = delegate.makeLauncher()
    delegate.launcher = window
    let content = window.contentView
    XCTAssertEqual(window.appearance?.name, .aqua)
    let recorder = try XCTUnwrap(delegate.recorder)
    let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
    delegate.performQuickAction(.video)
    XCTAssertTrue(recorder.showsSetup)
    XCTAssertFalse(recorder.options.gif)
    recorder.options.microphone = true
    delegate.performQuickAction(.gif)
    XCTAssertTrue(recorder.showsSetup)
    XCTAssertTrue(recorder.options.gif)
    XCTAssertTrue(window.contentView === content)
    XCTAssertFalse(NSApp.windows.contains { !windows.contains(ObjectIdentifier($0)) && $0.isVisible })
    XCTAssertFalse(try XCTUnwrap(window.delegate?.windowShouldClose?(window)))
    XCTAssertFalse(recorder.showsSetup)
    XCTAssertEqual(delegate.quickPopover.appearance?.name, .aqua)
    XCTAssertEqual(window.appearance?.name, .aqua)
    XCTAssertEqual(delegate.window.appearance?.name, .aqua)
    XCTAssertTrue(delegate.windowShouldClose(window))
    delegate.performQuickAction(.video)
    XCTAssertTrue(recorder.options.microphone)
    recorder.close()
    XCTAssertFalse(recorder.showsSetup)
    XCTAssertTrue(window.contentView === content)
    XCTAssertTrue(delegate.studio.items.isEmpty)
  }

  @MainActor func testTimedScreenshotCanCancelAndRechecksAccessAtFiveSeconds() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studio = try Studio(at: root)
    var granted = true
    var checks = 0
    let capture = Screenshot(studio, preflight: {
      checks += 1
      return granted
    }, request: { false })
    let timer = capture.countdown
    var panels = [NSPanel]()
    timer.present = { panels.append($0) }  // Never display controls over the user's desktop.
    var cancellations = 0
    var denied = 0
    capture.onCancelTimer = { cancellations += 1 }
    capture.onSettings = { denied += 1 }
    func start() async {
      capture.take(.area(nil, nil), mode: .screenshot, delayed: true)
      for _ in 0..<50 where capture.busy { await Task.yield() }
    }
    await start()
    let view = try XCTUnwrap(panels.first?.contentView as? NSHostingView<CountdownBar>)
    XCTAssertEqual(timer.remaining, 5)
    view.rootView.cancel()
    XCTAssertEqual(cancellations, 1)
    XCTAssertFalse(timer.isRunning)
    XCTAssertNil(panels.first?.contentView)
    let startTime = ContinuousClock.now
    await start()
    granted = false  // No real screen access, even at the end of the countdown.
    await start()
    XCTAssertEqual(panels.count, 2)
    XCTAssertEqual(checks, 2)
    var ticks = [Int]()
    // The panel closes before the capture task rechecks access on the main actor.
    while (timer.isRunning || capture.busy) && startTime.duration(to: .now) < .seconds(8) {
      if timer.isRunning, ticks.last != timer.remaining { ticks.append(timer.remaining) }
      try await Task.sleep(for: .milliseconds(40))
    }
    XCTAssertFalse(capture.busy)
    XCTAssertGreaterThan(checks, 2)
    XCTAssertEqual(ticks, [5, 4, 3, 2, 1])
    XCTAssertGreaterThanOrEqual(startTime.duration(to: .now), .seconds(5))
    XCTAssertNil(panels.last?.contentView)
    XCTAssertEqual(denied, 1)
    XCTAssertEqual(cancellations, 1)
    XCTAssertFalse(timer.isRunning)
    XCTAssertTrue(capture.overlays.isEmpty)
    XCTAssertTrue(studio.items.isEmpty)
  }

  @MainActor func testClickForFullScreenOnlyInQuickPicker() async throws {
    _ = NSApplication.shared
    let picker = RegionPicker(
      frame: CGRect(x: 0, y: 0, width: 400, height: 200), image: Fixture.card())
    let window = NSWindow(
      contentRect: picker.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = picker
    var results = [CGRect?]()
    picker.finish = { results.append($0) }
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click() {
      picker.mouseDown(with: mouse(.leftMouseDown, 100, 50))
      picker.mouseUp(with: mouse(.leftMouseUp, 100, 50))
    }
    click()
    XCTAssertTrue(results.isEmpty)
    picker.clickForDisplay = true
    click()
    picker.mouseDown(with: mouse(.leftMouseDown, 300, 150))
    picker.mouseDragged(with: mouse(.leftMouseDragged, 100, 50))
    picker.mouseUp(with: mouse(.leftMouseUp, 100, 50))
    picker.rightMouseDown(with: mouse(.rightMouseDown, 100, 50))
    XCTAssertEqual(results, [unitSquare, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), nil])
  }

  @MainActor func testAnnotateSkipsThePreviewAction() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      for job in studio.indexingJobs.values { job.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    var opened = 0
    var previewed = 0
    studio.onOpen = { opened += 1 }
    studio.onPreview = { _ in previewed += 1 }
    let image = Fixture.card(width: 200, height: 100)
    let region = Region(display: 1, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    let capture = Screenshot(studio)
    studio.tool = .crop
    try capture.saveSelection(image, region: region, mode: .annotate)
    XCTAssertEqual(studio.tool, .arrow)
    XCTAssertEqual(studio.preview?.width, 100)
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(previewed, 0)
    try capture.saveSelection(image, region: region, mode: .screenshot)
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(previewed, 1)
    XCTAssertEqual(studio.items.count, 2)
  }

  @MainActor func testDockMenuAndLoginLaunch() async throws {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    let menu = try XCTUnwrap(delegate.applicationDockMenu(app))
    let commands = menu.items.filter { !$0.isSeparatorItem }
    XCTAssertEqual(
      commands.map(\.title),
      [
        "Quick Capture", "Open Library", "Screenshot", "Screenshot in 5 Seconds", "Annotate", "Capture Window", "Full Screen",
        "Scrolling Screenshot", "Record Video", "Record GIF",
      ])
    XCTAssertEqual(
      commands.compactMap { $0.representedObject as? QuickCapture.Action },
      [.launcher, .library, .screenshot, .timedScreenshot, .annotate, .window, .display, .scroll, .video, .gif])
    XCTAssertTrue(
      commands.allSatisfy {
        $0.target === delegate && $0.action == #selector(AppDelegate.dispatchQuickAction(_:))
      })
    XCTAssertFalse(AppDelegate.isLoginLaunch(nil))
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass),
      eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    XCTAssertFalse(AppDelegate.isLoginLaunch(event))
    event.setParam(
      NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
    XCTAssertTrue(AppDelegate.isLoginLaunch(event))
  }
}
