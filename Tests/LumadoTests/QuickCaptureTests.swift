import AppKit
import XCTest

@testable import Lumado

final class QuickCaptureTests: XCTestCase {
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
        "Quick Capture", "Open Library", "Screenshot", "Annotate", "Capture Window", "Full Screen",
        "Scrolling Screenshot", "Record Video", "Record GIF",
      ])
    XCTAssertEqual(
      commands.compactMap { $0.representedObject as? QuickCapture.Action },
      [.launcher, .library, .screenshot, .annotate, .window, .display, .scroll, .video, .gif])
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
