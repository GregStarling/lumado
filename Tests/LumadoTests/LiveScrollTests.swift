#if LUMADO_LIVE_WINDOW
  import AppKit
  import ScreenCaptureKit
  import XCTest
  @testable import Lumado

  /// This test cannot select a display or another application's window.
  final class LiveScrollTests: XCTestCase {
    @MainActor func testScrollOwnWindowOnly() async throws {
      try await runScroll(withPointer: false)
    }

    @MainActor func testScrollSessionWithDrawnPointer() async throws {
      try await runScroll(withPointer: true)
    }

    #if LUMADO_LIVE_WHEEL
      @MainActor func testAutoScrollOwnWindowToBottom() async throws {
        guard CGPreflightPostEventAccess() else {
          throw Problem("Already authorized host required.")
        }
        try await runScroll(withPointer: false, automatic: true)
      }
    #endif

    @MainActor private func runScroll(withPointer: Bool, automatic: Bool = false) async throws {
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
        let label = NSTextField(labelWithString: "Section \(i + 1)     Lumado scrolling screenshot")
        label.font = NSFont.systemFont(ofSize: 20, weight: .medium)
        label.textColor = .black
        label.frame = CGRect(x: 22, y: 1158 - i * 50, width: 590, height: 38)
        content.addSubview(label)
      }
      view.documentView = content
      let container = NSView(frame: view.frame)
      container.addSubview(view)
      if withPointer {
        let pointer = NSView(frame: CGRect(x: 510, y: 121, width: 18, height: 18))
        pointer.wantsLayer = true
        pointer.layer?.backgroundColor = NSColor.black.cgColor
        pointer.layer?.cornerRadius = 9
        pointer.layer?.borderColor = NSColor.white.cgColor
        pointer.layer?.borderWidth = 2
        container.addSubview(pointer)
      }
      window.contentView = container
      if automatic {
        let area = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        window.setFrameOrigin(CGPoint(x: area.minX + 24, y: area.minY + 24))
        window.level = .floating
        window.ignoresMouseEvents = false
        window.hidesOnDeactivate = false
        window.orderFrontRegardless()
      } else {
        window.order(.below, relativeTo: 0)
      }
      defer { window.orderOut(nil) }
      let capture = Screenshot(s)
      func sample(_ offset: Int?) async throws -> CGImage {
        if let offset {
          view.contentView.scroll(to: CGPoint(x: 0, y: 800 - offset))
          view.reflectScrolledClipView(view.contentView)
        }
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
      let output: CGImage
      if automatic {
        // Only our own window is eligible. After the initial positioning,
        // only the production wheel driver can move the view.
        let screen = try XCTUnwrap(window.screen)
        let rect = window.frame
        let region = Region(
          display: screen.lumadoID,
          rect: CGRect(
            origin: screen.frame.relative(rect.origin),
            size: CGSize(
              width: rect.width / screen.frame.width, height: rect.height / screen.frame.height)))
        let driver = try XCTUnwrap(
          ScrollDriver.live(screen: screen, region: region, windows: [window.windowNumber]))
        var result: CGImage?
        let session = try ScrollSession(first: first) { result = $0 }
        defer { session.finish(false) }
        session.configure(driver)
        session.start { try await sample(nil) }
        for _ in 0..<450 where session.automatic {
          // XCTest runs the main run loop without NSApplication.run().
          while let event = NSApp.nextEvent(
            matching: .scrollWheel, until: .distantPast, inMode: .default, dequeue: true)
          {
            XCTAssertEqual(event.windowNumber, window.windowNumber)
            if event.window === window { NSApp.sendEvent(event) }
          }
          try await Task.sleep(for: .milliseconds(20))
        }
        output = try XCTUnwrap(result, session.status)
        XCTAssertEqual(view.contentView.bounds.minY, 0, accuracy: 0.01)
      } else if withPointer {
        // Exercise the real sample timer and last-frame check without
        // showing controls, touching the desktop or using the live library.
        var result: CGImage?
        var position = 0
        let session = try ScrollSession(first: first) { result = $0 }
        defer { session.finish(false) }
        session.start {
          position += 200
          guard position <= 800 else { throw Problem("Expected to finish at the last frame.") }
          let frame = try await sample(position)
          if position == 600 { session.requestFinish() }
          return frame
        }
        for _ in 0..<200 where result == nil && !session.warning {
          try await Task.sleep(for: .milliseconds(50))
        }
        output = try XCTUnwrap(result, session.status)
        XCTAssertEqual(position, 800)
      } else {
        var join = try ScrollJoin(first)
        for offset in [200, 400, 600, 800] {
          let moved = try await sample(offset)
          XCTAssertEqual(try join.append(moved), .appended(first.height / 2))
        }
        output = join.output
      }
      XCTAssertEqual(output.height, first.height * 3)
      s.add(output, title: "Scrolling screenshot", showPreview: false)
      let item = try XCTUnwrap(s.current)
      await s.indexingJobs[item.id]?.value
      let text = try XCTUnwrap(s.current?.text)
      XCTAssertTrue(
        text.contains("Section 1 ") && text.contains("Section 24 "), String(text.prefix(200)))
      XCTAssertEqual(s.items.count, 1)
      print(
        "SCROLL window-only pointer=\(withPointer) auto=\(automatic) \(first.width)x\(first.height) → \(output.width)x\(output.height) local editable PNG"
      )
      if let folder = ProcessInfo.processInfo.environment["LUMADO_SCROLL_FIXTURES"] {
        let filename =
          automatic ? "AutoScroll.png" : withPointer ? "ScrollPointer.png" : "Scroll.png"
        try Raster.encode(output).write(
          to: URL(fileURLWithPath: folder).appendingPathComponent(filename))
      }
    }
  }
#endif
