#if LUMADO_LIVE_WINDOW
  import AVFoundation
  import AppKit
  import ScreenCaptureKit
  import XCTest
  @testable import Lumado

  /// Opt in explicitly. Never request access or fall back to capturing a display.
  /// Only test-owned nonactivating windows are ever included.
  final class LiveWindowTests: XCTestCase {
    @MainActor func testIsolatedWindow() async throws {
      let app = NSApplication.shared
      app.setActivationPolicy(.prohibited)
      guard CGPreflightScreenCaptureAccess() else {
        throw Problem("Run from a host that already has screen capture permission.")
      }
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let s = try Studio(at: root)
      defer {
        s.indexingJobs.values.forEach { $0.cancel() }
        try? fm.removeItem(at: root)
      }
      let frame = CGRect(x: 10, y: 10, width: 960, height: 540)
      let panel = NSPanel(
        contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      panel.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
      panel.ignoresMouseEvents = true
      panel.isOpaque = true
      panel.hasShadow = false
      panel.backgroundColor = .red
      panel.order(.below, relativeTo: 0)
      defer { panel.orderOut(nil) }
      panel.display()
      try await Task.sleep(for: .milliseconds(300))
      let capture = Screenshot(s)
      var previews = 0
      s.onPreview = { _ in previews += 1 }
      func target() async throws -> SCContentFilter {
        let content = try await SCShareableContent.currentProcess
        let source = try XCTUnwrap(
          content.windows.first {
            $0.owningApplication?.processID == getpid()
              && $0.windowID == CGWindowID(panel.windowNumber)
          })
        return SCContentFilter(desktopIndependentWindow: source)
      }
      func red(_ image: CGImage) throws -> CGFloat {
        let rep = NSBitmapImageRep(cgImage: image)
        let color = try XCTUnwrap(
          rep.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB))
        return color.redComponent
      }
      let now = { ProcessInfo.processInfo.systemUptime }
      for i in 0...5 {
        let start = now()
        let filter = try await target()
        let image = try await capture.render(filter, points: frame.size)
        let ms = (now() - start) * 1000
        s.add(image)
        let total = (now() - start) * 1000
        XCTAssertEqual(previews, i + 1)
        guard try red(image) > 0.85 else { return XCTFail("Missing window color") }
        print(
          "WINDOW \(image.width)x\(image.height) sample=\(i) capture_ms=\(ms) preview_ms=\(total)")
      }
      let crop = Region(display: 0, rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
      let old = try crop.crop(XCTUnwrap(s.preview))
      s.add(old, region: crop)
      let prior = try XCTUnwrap(s.current)
      panel.backgroundColor = .blue
      panel.display()
      try await Task.sleep(for: .milliseconds(150))
      let filter = try await target()
      let next = try await capture.render(filter, points: frame.size)
      s.add(try crop.crop(next), region: crop, prior: prior)
      XCTAssertEqual(s.previous?.id, prior.id)
      XCTAssertEqual(s.current?.version, 2)
      XCTAssertLessThan(try red(XCTUnwrap(s.preview)), 0.15)
      XCTAssertEqual(s.preview?.width, old.width)
      var options = RecordOptions()
      options.clicks = false
      options.cursor = false
      let session = try RecordSession.create(in: root, options: options)
      for index in 0..<3 {
        let writer = RecordSegment()
        try await writer.start(
          filter: filter, area: CGRect(origin: .zero, size: frame.size), options: options,
          file: session.part(index))
        let start = now()
        var paints = 0
        while now() - start < 5 {
          panel.backgroundColor = NSColor(
            srgbRed: (paints / 15).isMultiple(of: 2) ? 1 : 0, green: CGFloat(paints % 30) / 30,
            blue: 0.2, alpha: 1)
          panel.display()
          paints += 1
          try await Task.sleep(for: .milliseconds(20))
        }
        try await writer.end()
        print("WINDOW segment=\(index) paints=\(paints) seconds=\(now()-start)")
        try await Task.sleep(for: .milliseconds(350))
      }
      let parts = await session.readableParts()
      XCTAssertEqual(parts.count, 3)
      let result = try await RecordEncoder().finish(session, parts: parts)
      let asset = AVURLAsset(url: result)
      let duration = try await asset.load(.duration).seconds
      let audio = try await asset.loadTracks(withMediaType: .audio)
      XCTAssertTrue(audio.isEmpty)
      let tracks = try await asset.loadTracks(withMediaType: .video)
      let video = try XCTUnwrap(tracks.first)
      let formats = try await video.load(.formatDescriptions)
      XCTAssertEqual(formats.first?.mediaSubType, .h264)
      let size = try await video.load(.naturalSize)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
      reader.add(output)
      XCTAssertTrue(reader.startReading())
      var times = [Double]()
      while let buffer = output.copyNextSampleBuffer() {
        times.append(buffer.presentationTimeStamp.seconds)
      }
      XCTAssertEqual(reader.status, .completed)
      times.sort()
      let gap = zip(times.dropFirst(), times).map { $0 - $1 }.max() ?? 0
      print(
        "WINDOW recording=\(size) seconds=\(duration) frames=\(times.count) fps=\(Double(times.count)/duration) max_gap=\(gap)"
      )
      XCTAssertEqual(duration, 15, accuracy: 1.5)
      XCTAssertGreaterThan(times.count, 300)
      XCTAssertLessThan(gap, 0.5)
      let decoder = AVAssetImageGenerator(asset: asset)
      decoder.requestedTimeToleranceBefore = .zero
      decoder.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 15)
      for offset in [0, 5, 10] {
        var samples = [CGFloat]()
        for tick in 0...8 {
          let time = CMTime(value: Int64(offset * 10 + tick + 5), timescale: 10)
          let decoded = try await decoder.image(at: time)
          samples.append(try red(decoded.image))
        }
        XCTAssertGreaterThan((samples.max() ?? 0) - (samples.min() ?? 0), 0.6)
      }
    }

    #if LUMADO_DISPLAY_DIAGNOSTIC
      // ScreenCaptureKit places a single included window at the output origin.
      // Make that window display-sized so a crop has the same coordinates as a real display.
      @MainActor func testIsolatedDisplayMarker() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard CGPreflightScreenCaptureAccess() else {
          throw Problem("Screen capture is unavailable.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = Screenshot(try Studio(at: root))
        // Build the full display frame with an explicit allowlist. ScreenCaptureKit
        // excludes the desktop and dock for this filter. Never use an exclusion list.
        // Normal desktop composition excludes windows layered behind the wallpaper.
        // Use a transparent panel with a two-point marker near the lower corner.
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let boxInPanel = CGRect(x: 80, y: 80, width: 96, height: 96)
        let marker = NSPanel(
          contentRect: screen.frame,
          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        marker.setFrame(screen.frame, display: false)
        marker.hasShadow = false
        marker.ignoresMouseEvents = true
        marker.hidesOnDeactivate = false
        marker.isOpaque = false
        marker.backgroundColor = .clear
        let dot = NSView(frame: boxInPanel.insetBy(dx: 47, dy: 47))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.red.cgColor
        marker.contentView?.addSubview(dot)
        marker.level = .normal
        marker.orderFrontRegardless()
        defer { marker.orderOut(nil) }
        marker.display()
        try await Task.sleep(for: .milliseconds(150))
        let content = try await SCShareableContent.currentProcess
        let window = try XCTUnwrap(
          content.windows.first {
            $0.owningApplication?.processID == getpid()
              && $0.windowID == CGWindowID(marker.windowNumber)
          })
        let display = try XCTUnwrap(content.displays.first { $0.displayID == screen.lumadoID })
        let isolated = SCContentFilter(display: display, including: [window])
        isolated.includeMenuBar = false
        XCTAssertTrue(window.isOnScreen)
        if #available(macOS 15.2, *) {
          guard isolated.includedWindows.map(\.windowID) == [window.windowID] else {
            return XCTFail("Unexpected window filter")
          }
        }
        let full = try await capture.render(isolated, points: display.frame.size)
        marker.orderOut(nil)
        // AppKit can extend a borderless panel by a point on each edge.
        XCTAssertTrue(window.frame.contains(display.frame))
        let box = CGRect(
          x: boxInPanel.minX, y: display.frame.height - boxInPanel.maxY,
          width: boxInPanel.width, height: boxInPanel.height)
        let location = Region(
          display: display.displayID,
          rect: CGRect(
            x: box.minX / display.frame.width, y: 1 - box.maxY / display.frame.height,
            width: box.width / display.frame.width, height: box.height / display.frame.height))
        let region = try location.crop(full)
        XCTAssertEqual(full.width, Int(display.frame.width * CGFloat(isolated.pointPixelScale)))
        XCTAssertEqual(full.height, Int(display.frame.height * CGFloat(isolated.pointPixelScale)))
        let rep = NSBitmapImageRep(cgImage: region)
        let dotColor = try XCTUnwrap(
          rep.colorAt(x: region.width / 2, y: region.height / 2)?.usingColorSpace(.sRGB))
        guard dotColor.redComponent > 0.85, dotColor.greenComponent < 0.3,
          dotColor.blueComponent < 0.3
        else {
          return XCTFail("Missing display marker at \(box)")
        }
        let corner = try XCTUnwrap(rep.colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(corner.redComponent, 0.5)
        print("WINDOW display=\(full.width)x\(full.height) region=\(region.width)x\(region.height)")
      }
    #endif
  }
#endif
