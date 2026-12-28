import AppKit
import SwiftUI
import XCTest

@testable import Lumado

final class SearchInteractionTests: XCTestCase {
  @MainActor func testQuickCaptureTypingAndClearing() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: root)
    defer {
      for job in studio.indexingJobs.values { job.cancel() }
      try? FileManager.default.removeItem(at: root)
    }
    studio.addSample()
    studio.notice = ""
    let access = MacAccess(read: { AccessState() }, request: { _ in }, open: { _ in false })
    let recorder = RecordingController(directory: root) { _ in }
    let view = NSHostingView(
      rootView: QuickCapture(studio: studio, recorder: recorder, access: access) { _ in })
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    func inspect(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(inspect) }
    // Exercise the native field editor. AXValue alone can update a field
    // without sending its edit notifications to SwiftUI.
    func visibleText() throws -> String {
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      return try Raster.recognize(XCTUnwrap(rep.cgImage)).lowercased()
    }
    func waitFor(_ heading: String) async throws -> String {
      var text = ""
      for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(100))
        text = try visibleText()
        if text.contains(heading) { return text }
      }
      XCTFail("Expected \(heading) in \(text)")
      return text
    }
    _ = try await waitFor("recent captures")
    let fields = inspect(view).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
    let field = try XCTUnwrap(fields.first)
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText("zzz-no-results", replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(editor.string, "zzz-no-results")
    let empty = try await waitFor("no matching captures")
    XCTAssertFalse(empty.contains("sample"))
    editor.insertText(
      "studio", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let matches = try await waitFor("search results")
    XCTAssertTrue(matches.contains("sample"))
    XCTAssertFalse(matches.contains("no matching captures"))
    editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    _ = try await waitFor("recent captures")
    XCTAssertEqual(studio.query, "")
  }
}
