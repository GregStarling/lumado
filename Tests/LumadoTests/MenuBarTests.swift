import AppKit
import XCTest

@testable import Lumado

private final class MenuDrag: NSObject, NSDraggingInfo {
  var draggingSourceOperationMask: NSDragOperation = .copy
  let draggingPasteboard = NSPasteboard.withUniqueName()
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func resetSpringLoading() {}
  func slideDraggedImage(to screenPoint: NSPoint) {}
  override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
    classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}

final class MenuBarTests: XCTestCase {
  @MainActor func testPhotographerHasASeparateMenuBarTemplate() async throws {
    _ = NSApplication.shared
    let menu = try XCTUnwrap(MenuBar.icon)
    XCTAssertTrue(menu.isValid)
    XCTAssertTrue(menu.isTemplate)
    XCTAssertEqual(menu.size, NSSize(width: 18, height: 18))
    let fullColor = LumadoMark.mark
    XCTAssertTrue(fullColor.isValid)
    XCTAssertFalse(fullColor.isTemplate)
    XCTAssertTrue(fullColor.representations.contains { $0.pixelsWide >= 512 && $0.hasAlpha })
    XCTAssertFalse(fullColor === menu)
  }

  @MainActor func testFileDropFromDragPasteboard() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let delegate = AppDelegate()
    let studio = try Studio(at: root)
    delegate.studio = studio
    let drag = MenuDrag()
    let board = drag.draggingPasteboard
    defer {
      board.releaseGlobally()
      for job in studio.indexingJobs.values { job.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    var opens = 0
    studio.onOpen = { opens += 1 }
    let target = delegate.dropTarget(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
    XCTAssertNil(target.hitTest(NSPoint(x: 10, y: 10)))
    XCTAssertTrue(target.registeredDraggedTypes.contains(.fileURL))
    XCTAssertEqual(target.draggingEntered(drag), [])
    XCTAssertFalse(target.performDragOperation(drag))
    XCTAssertEqual(opens, 0)
    XCTAssertTrue(studio.items.isEmpty)

    let sample = root.appendingPathComponent("Harbor sample.png")
    let img = Fixture.card(width: 360, height: 180)
    try Raster.encode(img).write(to: sample)
    board.clearContents()
    XCTAssertTrue(board.writeObjects([sample as NSURL]))
    drag.draggingSourceOperationMask = .move
    XCTAssertEqual(target.draggingEntered(drag), [])
    drag.draggingSourceOperationMask = .copy
    XCTAssertEqual(target.draggingEntered(drag), .copy)
    XCTAssertTrue(target.performDragOperation(drag))
    XCTAssertEqual(opens, 1)
    XCTAssertEqual(studio.current?.title, "Harbor sample")
    XCTAssertEqual(studio.preview?.width, 360)
    let stored = try studio.library.load()
    XCTAssertEqual(stored.count, 1)
    let dest = studio.library.original(try XCTUnwrap(stored.first))
    XCTAssertNotEqual(dest, sample)
    let loaded = try Raster.load(dest)
    XCTAssertEqual(loaded.width, 360)
    XCTAssertEqual(loaded.height, 180)
    XCTAssertTrue(FileManager.default.fileExists(atPath: sample.path))

    board.clearContents()
    XCTAssertTrue(board.setData(try Raster.encode(img), forType: .png))
    XCTAssertEqual(target.draggingEntered(drag), .copy)
    XCTAssertTrue(target.performDragOperation(drag))
    XCTAssertEqual(studio.current?.title, "Pasted image")
    XCTAssertEqual(studio.items.count, 2)
    board.clearContents()
    XCTAssertTrue(board.writeObjects([root as NSURL]))
    XCTAssertFalse(target.performDragOperation(drag))
    XCTAssertEqual(studio.items.count, 2)
  }
}

extension MenuBarTests {
  @MainActor func testDeliveryNeedsNoHoverAndHoverAloneNeverImports() async throws {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: root)
    delegate.studio = studio
    let drag = MenuDrag()
    let board = drag.draggingPasteboard
    defer {
      board.releaseGlobally()
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    let target = delegate.dropTarget(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
    let file = root.appendingPathComponent("Tower.png")
    let source = try Raster.encode(Fixture.card(width: 400, height: 1200))
    try source.write(to: file)
    XCTAssertTrue(board.writeObjects([file as NSURL]))
    XCTAssertEqual(target.draggingEntered(drag), .copy)
    target.draggingExited(drag)
    XCTAssertTrue(try studio.library.load().isEmpty)
    // Direct callback coverage only. AppKit controls delivery of actual drags.
    let fresh = delegate.dropTarget(frame: target.frame)
    XCTAssertTrue(fresh.performDragOperation(drag))
    XCTAssertEqual(studio.items.count, 1)
    XCTAssertEqual(fresh.draggingEntered(drag), .copy)
    XCTAssertTrue(fresh.prepareForDragOperation(drag))
    XCTAssertTrue(fresh.performDragOperation(drag))
    XCTAssertEqual(try studio.library.load().count, 2)
    XCTAssertEqual(studio.preview?.height, 1200)
    XCTAssertEqual(try Data(contentsOf: file), source)
  }

  @MainActor func testCameraCutoutAndPositionHint() async {
    let left = CGRect(x: 0, y: 950, width: 663, height: 32)
    let right = CGRect(x: 848, y: 950, width: 664, height: 32)
    func at(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 953.5, width: 24, height: 24) }
    XCTAssertFalse(MenuBar.clearsCamera(at(683), left: left, right: right))
    XCTAssertFalse(MenuBar.clearsCamera(at(645), left: left, right: right))
    XCTAssertTrue(MenuBar.clearsCamera(at(635), left: left, right: right))
    XCTAssertTrue(MenuBar.clearsCamera(at(1175), left: left, right: right))
    XCTAssertTrue(MenuBar.clearsCamera(at(683), left: nil, right: nil))
    XCTAssertFalse(MenuBar.clearsCamera(.zero, left: nil, right: nil))
    XCTAssertNil(MenuBar.initialDistance(rightArea: nil))
    XCTAssertEqual(MenuBar.initialDistance(rightArea: right), 265)
    XCTAssertEqual(
      MenuBar.initialDistance(rightArea: CGRect(x: 0, y: 0, width: 480, height: 26)), 192)
  }

  #if LUMADO_MENU_TEST
    // Opt in on a logged-in desktop. The status button and library are real,
    // but the dragging sender uses a private pasteboard, not a Finder gesture.
    @MainActor func testMenuPlacementAndImport() async throws {
      let app = NSApplication.shared
      let prior = app.mainMenu
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let delegate = AppDelegate()
      try delegate.bootstrap(at: root, isolated: true)
      delegate.menus()
      let item = try XCTUnwrap(delegate.status)
      let drag = MenuDrag()
      defer {
        delegate.quickPopover.close()
        NSStatusBar.system.removeStatusItem(item)
        app.mainMenu = prior
        drag.draggingPasteboard.releaseGlobally()
        for job in delegate.studio.indexingJobs.values { job.cancel() }
        try? FileManager.default.removeItem(at: root)
      }
      let button = try XCTUnwrap(item.button)
      for _ in 0..<35 {
        try await Task.sleep(for: .milliseconds(50))
        if let host = button.window, host.screen != nil, host.occlusionState.contains(.visible) {
          break
        }
      }
      let window = try XCTUnwrap(button.window)
      let screen = try XCTUnwrap(window.screen)
      print(
        "Lumado button", button.accessibilityFrame(), "visible",
        window.occlusionState.contains(.visible))
      XCTAssertTrue(window.occlusionState.contains(.visible))
      XCTAssertTrue(
        MenuBar.clearsCamera(
          button.accessibilityFrame(), left: screen.auxiliaryTopLeftArea,
          right: screen.auxiliaryTopRightArea))
      XCTAssertNotNil(button.image)
      XCTAssertEqual(button.action, #selector(AppDelegate.showQuickPopover(_:)))
      let target = try XCTUnwrap(button.subviews.compactMap { $0 as? DropTarget }.first)
      XCTAssertTrue(target.frame.contains(CGPoint(x: button.bounds.midX, y: button.bounds.midY)))
      let initial = delegate.studio.items.count
      delegate.performQuickAction(.locate)
      try await Task.sleep(for: .milliseconds(180))
      XCTAssertTrue(delegate.quickPopover.isShown)
      delegate.quickPopover.close()
      XCTAssertEqual(delegate.studio.items.count, initial)
      delegate.showQuickPopover(button)
      XCTAssertTrue(delegate.quickPopover.isShown)
      delegate.showQuickPopover(button)
      XCTAssertFalse(delegate.quickPopover.isShown)
      let source = root.appendingPathComponent("Test sample.png")
      let bytes = try Raster.encode(Fixture.card(width: 800, height: 450))
      try bytes.write(to: source)
      XCTAssertTrue(drag.draggingPasteboard.writeObjects([source as NSURL]))
      XCTAssertEqual(target.draggingEntered(drag), .copy)
      XCTAssertTrue(button.isHighlighted)
      XCTAssertTrue(target.performDragOperation(drag))
      XCTAssertFalse(button.isHighlighted)
      let records = try delegate.studio.library.load()
      XCTAssertEqual(records.count, initial + 1)
      let saved = try XCTUnwrap(records.first)
      XCTAssertEqual(saved.title, "Test sample")
      XCTAssertEqual(saved.id, delegate.studio.selected)
      XCTAssertEqual(try Raster.load(delegate.studio.library.original(saved)).width, 800)
      XCTAssertEqual(try Data(contentsOf: source), bytes)
      print("Menu fixture imported one file, reopened record matches, source intact")
    }
  #endif
}
