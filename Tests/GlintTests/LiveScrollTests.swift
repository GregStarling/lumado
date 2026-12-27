#if GLINT_LIVE_WINDOW
  import AppKit
  import ScreenCaptureKit
  import XCTest
  @testable import Glint

  /// This test cannot select a display or another application's window.
  final class LiveScrollTests: XCTestCase {
    @MainActor func testScrollOwnWindowOnly() async throws {
      NSApplication.shared.setActivationPolicy(.prohibited)
      guard CGPreflightScreenCaptureAccess() else {
        throw Problem("Already authorized host required.")
      }
      let fm = FileManager.default
      let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let s = try Studio(at: dir)
      defer {
        s.indexingJobs.values.forEach { $0.cancel() }
        try? fm.removeItem(at: dir)
      }
      let size = CGSize(width: 640, height: 400)
      let window = NSPanel(
        contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.isOpaque = true
      window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
      window.ignoresMouseEvents = true
      window.hasShadow = false
      let view = NSScrollView(frame: CGRect(origin: .zero, size: size))
      view.hasVerticalScroller = false
      view.hasHorizontalScroller = false
      let content = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 1200))
      content.wantsLayer = true
      content.layer?.backgroundColor = NSColor.white.cgColor
      for i in 0..<24 {
        let label = NSTextField(labelWithString: "Section \(i + 1)     Glint scrolling screenshot")
        label.font = NSFont.systemFont(ofSize: 20, weight: .medium)
        label.textColor = .black
        label.frame = CGRect(x: 22, y: 1158 - i * 50, width: 590, height: 38)
        content.addSubview(label)
      }
      view.documentView = content
      window.contentView = view
      window.order(.below, relativeTo: 0)
      defer { window.orderOut(nil) }
      let capture = Screenshot(s)
      func sample(_ offset: Int) async throws -> CGImage {
        view.contentView.scroll(to: CGPoint(x: 0, y: 800 - offset))
        view.reflectScrolledClipView(view.contentView)
        window.display()
        try await Task.sleep(for: .milliseconds(230))
        let mine = try await SCShareableContent.currentProcess
        let target = try XCTUnwrap(
          mine.windows.first {
            $0.windowID == CGWindowID(window.windowNumber)
              && $0.owningApplication?.processID == getpid()
          })
        return try await capture.render(
          SCContentFilter(desktopIndependentWindow: target), points: size)
      }
      let first = try await sample(0)
      var join = try ScrollJoin(first)
      for offset in [200, 400, 600, 800] {
        let moved = try await sample(offset)
        XCTAssertEqual(try join.append(moved), .appended(first.height / 2))
      }
      XCTAssertEqual(join.output.height, first.height * 3)
      s.add(join.output, title: "Scrolling screenshot", showPreview: false)
      let item = try XCTUnwrap(s.current)
      await s.indexingJobs[item.id]?.value
      let text = try XCTUnwrap(s.current?.text)
      XCTAssertTrue(
        text.contains("Section 1 ") && text.contains("Section 24 "), String(text.prefix(200)))
      XCTAssertEqual(s.items.count, 1)
      print(
        "SCROLL window-only \(first.width)x\(first.height) x5 → \(join.output.width)x\(join.output.height) local editable PNG"
      )
      if let folder = ProcessInfo.processInfo.environment["GLINT_SCROLL_FIXTURES"] {
        try Raster.encode(join.output).write(
          to: URL(fileURLWithPath: folder).appendingPathComponent("Scroll.png"))
      }
    }
  }
#endif
