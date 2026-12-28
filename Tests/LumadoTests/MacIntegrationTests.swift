import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest

@testable import Lumado

final class MacIntegrationTests: XCTestCase {
  @MainActor func testDeniedRequestDoesNotCaptureOrBlockRetry() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let s = try Studio(at: root)
    var requests = 0
    var visits = 0
    let capture = Screenshot(
      s, preflight: { false },
      request: {
        requests += 1
        return false
      })
    capture.onSettings = { visits += 1 }
    for target in [Screenshot.Target.full, .window, .area(nil, nil)] {
      capture.take(target)
      capture.take(target)
      for _ in 0..<50 where capture.busy { await Task.yield() }
      XCTAssertFalse(capture.busy)
      XCTAssertTrue(capture.overlays.isEmpty)
      XCTAssertTrue(s.items.isEmpty)
    }
    XCTAssertEqual(requests, 3)
    XCTAssertEqual(visits, 3)
  }

  @MainActor func testLibraryDoesNotRequireAnAccountAndAcceptsPrivateDrop() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    let model = try XCTUnwrap(delegate.studio)
    let pb = NSPasteboard.withUniqueName()
    defer {
      pb.releaseGlobally()
      model.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    XCTAssertEqual(delegate.sharing.settings.destination, .local)
    XCTAssertTrue(delegate.sharing.jobs.isEmpty)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(delegate.status)
    var opens = 0
    model.onOpen = { opens += 1 }
    let file = root.appendingPathComponent("Test drop.png")
    try Raster.encode(Fixture.card()).write(to: file)
    XCTAssertTrue(pb.writeObjects([file as NSURL]))
    let target = delegate.dropTarget(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
    XCTAssertTrue(target.registeredDraggedTypes.contains(.fileURL))
    XCTAssertTrue(target.handle(pb))
    XCTAssertEqual(model.current?.title, "Test drop")
    XCTAssertEqual(model.preview?.width, 1440)
    pb.clearContents()
    pb.setData(try Raster.encode(Fixture.card(width: 600, height: 300)), forType: .png)
    XCTAssertTrue(target.handle(pb))
    XCTAssertEqual(model.current?.title, "Pasted image")
    XCTAssertEqual(model.preview?.width, 600)
    XCTAssertEqual(opens, 2)
    XCTAssertEqual(model.items.count, 2)
  }
  #if LUMADO_MAC_INTEGRATION
    // Only the generated account can be addressed here. No saved Lumado
    // destination uses this prefix. Never enumerate or modify existing items.
    func testDisposableKeychainRoundTrip() throws {
      let account = "lumado-fixture-" + UUID().uuidString
      let original = ShareCredentials(identifier: "fixture", secret: UUID().uuidString)
      try original.store(account)
      defer { try? ShareCredentials.forget(account) }
      XCTAssertEqual(try ShareCredentials.read(account).secret, original.secret)
      let rotated = ShareCredentials(identifier: "changed", secret: UUID().uuidString)
      try rotated.store(account)
      let latest = try ShareCredentials.read(account)
      XCTAssertEqual(latest.identifier, rotated.identifier)
      XCTAssertEqual(latest.secret, rotated.secret)
      try ShareCredentials.forget(account)
      XCTAssertThrowsError(try ShareCredentials.read(account))
    }

    @MainActor func testLocalCarbonDispatchAndRebinding() async throws {
      _ = NSApplication.shared
      let suite = "Lumado.Fixture." + UUID().uuidString
      let store = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer { store.removePersistentDomain(forName: suite) }
      store.set(["", "F18", "", "", ""], forKey: "shortcuts")
      let bindings = [("F18", kVK_F18)]
      var actions = [Int]()
      var commands: Shortcuts? = Shortcuts(defaults: store, bindings: bindings)
      defer { commands = nil }
      XCTAssertEqual(commands?.issues, [])
      commands?.trigger = { actions.append($0) }
      var event: EventRef?
      XCTAssertEqual(
        CreateEvent(
          nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
          GetCurrentEventTime(), EventAttributes(kEventAttributeNone), &event), noErr)
      let press = try XCTUnwrap(event)
      defer { ReleaseEvent(press) }
      var key = EventHotKeyID(signature: 0x474c_4e54, id: 1)
      XCTAssertEqual(
        SetEventParameter(
          press, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          MemoryLayout<EventHotKeyID>.size, &key), noErr)
      XCTAssertEqual(SendEventToEventTarget(press, GetApplicationEventTarget()), noErr)
      for _ in 0..<50 where actions.isEmpty { await Task.yield() }
      XCTAssertEqual(actions, [1])
      commands?.choices[4] = "F18"
      commands?.register()
      XCTAssertEqual(commands?.issues, [4])
      commands?.choices[1] = ""
      commands?.register()
      XCTAssertEqual(commands?.issues, [])
      commands = nil
      let reopened = Shortcuts(defaults: store, bindings: bindings)
      XCTAssertEqual(reopened.choices, ["", "", "", "", "F18"])
      XCTAssertTrue(reopened.issues.isEmpty)
    }
  #endif
}
