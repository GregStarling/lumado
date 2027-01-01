import AVFoundation
import AppKit
import XCTest

@testable import Lumado

final class LaunchAndTrimPerformanceTests: XCTestCase {
  private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  @discardableResult
  private func runSystemFFmpeg(_ arguments: [String]) throws -> String {
    let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
    guard let path else {
      throw XCTSkip("Install a full FFmpeg with lavfi for synthetic video trim tests.")
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = ["-loglevel", "error", "-nostdin"] + arguments
    let out = Pipe()
    let err = Pipe()
    task.standardOutput = out
    task.standardError = err
    try task.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    XCTAssertEqual(
      task.terminationStatus, 0,
      "ffmpeg failed: \(String(decoding: errData, as: UTF8.self))")
    return String(decoding: data, as: UTF8.self)
  }

  private func makeH264Fixture(
    at url: URL, seconds: Double = 10, audio: Bool = true, size: String = "640x360",
    videoToolbox: Bool = false
  ) throws {
    var args = ["-y", "-f", "lavfi", "-i", "testsrc2=size=\(size):rate=30"]
    if audio {
      args += ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-map", "0:v", "-map", "1:a"]
    } else {
      args += ["-map", "0:v"]
    }
    if videoToolbox {
      args += [
        "-t", String(seconds), "-c:v", "h264_videotoolbox", "-b:v", "3M", "-g", "60",
        "-allow_sw", "1", "-video_track_timescale", "600",
      ]
    } else {
      args += [
        "-t", String(seconds), "-c:v", "libx264", "-preset", "ultrafast",
        "-g", "60", "-keyint_min", "60", "-sc_threshold", "0", "-pix_fmt", "yuv420p",
      ]
    }
    if audio { args += ["-c:a", "aac"] }
    args += ["-movflags", "+faststart", url.path]
    try runSystemFFmpeg(args)
  }

  /// Assert strict privacy & decode integrity using native AVFoundation + full AVAssetReader decode.
  private func assertPrivacySafeTrimOutput(
    _ url: URL, expectedDuration: Double, expectAudio: Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let asset = AVURLAsset(url: url)
    let playable = try await asset.load(.isPlayable)
    XCTAssertTrue(playable, "Trimmed output must be playable", file: file, line: line)

    let duration = try await asset.load(.duration).seconds
    XCTAssertEqual(duration, expectedDuration, accuracy: 0.20, file: file, line: line)

    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    XCTAssertEqual(videoTracks.count, 1, file: file, line: line)
    let videoTrack = try XCTUnwrap(videoTracks.first, file: file, line: line)

    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(audioTracks.count, expectAudio ? 1 : 0, file: file, line: line)

    // Verify ZERO pre-cut frames (no edit-list pre-roll, packet 0 is sync keyframe displayed at t=0).
    let segments = try await videoTrack.load(.segments).filter { !$0.isEmpty }
    XCTAssertEqual(segments.count, 1, file: file, line: line)
    let seg = try XCTUnwrap(segments.first, file: file, line: line)
    let sourceStart = seg.timeMapping.source.start.seconds
    XCTAssertEqual(seg.timeMapping.target.start.seconds, 0, accuracy: 0.015, file: file, line: line)

    let cursor = try XCTUnwrap(
      videoTrack.makeSampleCursorAtFirstSampleInDecodeOrder(), file: file, line: line)
    XCTAssertTrue(
      cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue,
      "First packet must be a full sync keyframe", file: file, line: line)
    XCTAssertEqual(
      cursor.presentationTimeStamp.seconds, sourceStart, accuracy: 0.005,
      "First packet PTS must match edit-list start (zero hidden pre-cut frames)",
      file: file, line: line)

    var packetCount = 0
    while true {
      let pts = cursor.presentationTimeStamp.seconds
      XCTAssertGreaterThanOrEqual(
        pts, sourceStart - 0.002,
        "Found pre-cut packet with PTS \(pts) < sourceStart \(sourceStart)",
        file: file, line: line)
      packetCount += 1
      if cursor.stepInDecodeOrder(byCount: 1) == 0 { break }
    }
    XCTAssertGreaterThan(packetCount, 0, file: file, line: line)

    // Full native AVAssetReader decode across the entire trimmed clip (including any splice).
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    reader.add(output)
    XCTAssertTrue(reader.startReading(), file: file, line: line)
    var decoded = 0
    while output.copyNextSampleBuffer() != nil { decoded += 1 }
    XCTAssertEqual(
      reader.status, .completed, "AVAssetReader failed: \(String(describing: reader.error))",
      file: file, line: line)
    XCTAssertEqual(decoded, packetCount, file: file, line: line)

    // Verify full FFmpeg strict decode with -xerror (0 decode errors).
    try runSystemFFmpeg(["-v", "error", "-xerror", "-i", url.path, "-f", "null", "-"])
  }

  private func extractFramePNG(_ video: URL, at seconds: Double?, to png: URL) throws -> Data {
    var args = ["-y"]
    if let seconds { args += ["-ss", String(format: "%.6f", seconds)] }
    args += ["-i", video.path, "-frames:v", "1", png.path]
    try runSystemFFmpeg(args)
    return try Data(contentsOf: png)
  }

  // MARK: - Win 1: Lazy Cold Launch

  @MainActor
  func testStudioEagerSelectDefaultAndLazyOptOut() throws {
    let dir = try folder()
    let lib = try Library(at: dir)
    let older = Capture(
      id: "older", group: "older", version: 1, title: "Older", suffix: "png", indexed: true)
    let newest = Capture(
      id: "newest", group: "newest", version: 1, title: "Newest", suffix: "png",
      art: Artwork(marks: [Mark(kind: .blur, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.5)])]),
      indexed: true)
    try lib.store(older, data: Raster.encode(Fixture.card(width: 240, height: 160, palette: 1)))
    try lib.store(newest, data: Raster.encode(Fixture.card(width: 480, height: 320, palette: 0)))

    // Default initializer preserves eager selection for existing callers and tests.
    let eager = try Studio(at: dir)
    XCTAssertEqual(eager.selected, newest.id)
    XCTAssertNotNil(eager.base)
    XCTAssertEqual(eager.preview?.width, 480)

    // Lazy launch skips decoding and rendering until ensureInitialSelection() is called.
    let lazy = try Studio(at: dir, eagerSelect: false)
    XCTAssertEqual(lazy.items.count, 2)
    XCTAssertNil(lazy.selected)
    XCTAssertNil(lazy.base)
    XCTAssertNil(lazy.preview)

    lazy.ensureInitialSelection()
    XCTAssertEqual(lazy.selected, newest.id)
    XCTAssertNotNil(lazy.base)
    XCTAssertEqual(lazy.preview?.width, 480)

    // Calling ensureInitialSelection() after an explicit selection preserves that selection.
    lazy.select(older)
    XCTAssertEqual(lazy.selected, older.id)
    lazy.ensureInitialSelection()
    XCTAssertEqual(lazy.selected, older.id)
    XCTAssertEqual(lazy.preview?.width, 240)
  }

  @MainActor
  func testAppDelegateBootstrapDefersLibraryWindowAndSelectionUntilOpen() throws {
    _ = NSApplication.shared
    let dir = try folder()
    let lib = try Library(at: dir)
    let older = Capture(
      id: "cap-older", group: "cap-older", version: 1, title: "Older", suffix: "png", indexed: true)
    let newest = Capture(
      id: "cap-newest", group: "cap-newest", version: 1, title: "Newest", suffix: "png", indexed: true)
    try lib.store(older, data: Raster.encode(Fixture.card(width: 200, height: 120, palette: 1)))
    try lib.store(newest, data: Raster.encode(Fixture.card(width: 400, height: 240, palette: 0)))

    // Login / QuickCapture bootstrap creates zero Library NSWindow and decodes zero captures.
    let delegate = AppDelegate()
    try delegate.bootstrap(at: dir, isolated: true)
    defer {
      delegate.launcher?.orderOut(nil)
      if delegate.hasLibraryWindow { delegate.window.orderOut(nil) }
      delegate.studio.indexingJobs.values.forEach { $0.cancel() }
    }
    XCTAssertFalse(delegate.hasLibraryWindow)
    XCTAssertNil(delegate.studio.selected)
    XCTAssertNil(delegate.studio.preview)
    XCTAssertEqual(delegate.quickPopover.appearance?.name, .aqua)

    // QuickCapture window, popover, and retention check must NOT force Library construction.
    let launcher = delegate.makeLauncher()
    delegate.launcher = launcher
    launcher.contentView?.layoutSubtreeIfNeeded()
    delegate.configureQuickPopover()
    _ = delegate.expiredCaptureCount(for: .days30)
    XCTAssertFalse(delegate.hasLibraryWindow)
    XCTAssertNil(delegate.studio.selected)
    XCTAssertNil(delegate.studio.preview)

    // Opening Library lazily selects the newest capture and builds the Library window once.
    delegate.open()
    XCTAssertTrue(delegate.hasLibraryWindow)
    XCTAssertEqual(delegate.studio.selected, newest.id)
    XCTAssertEqual(delegate.studio.preview?.width, 400)
    XCTAssertEqual(delegate.window.appearance?.name, .aqua)

    // Opening a specific item from QuickCapture after lazy launch selects that item directly.
    let delegate2 = AppDelegate()
    try delegate2.bootstrap(at: dir, isolated: true)
    defer {
      if delegate2.hasLibraryWindow { delegate2.window.orderOut(nil) }
      delegate2.studio.indexingJobs.values.forEach { $0.cancel() }
    }
    XCTAssertFalse(delegate2.hasLibraryWindow)
    XCTAssertNil(delegate2.studio.selected)
    delegate2.performQuickAction(.open(older))
    XCTAssertTrue(delegate2.hasLibraryWindow)
    XCTAssertEqual(delegate2.studio.selected, older.id)
    XCTAssertEqual(delegate2.studio.preview?.width, 200)
  }

  // MARK: - Win 2: Privacy-Safe Smart-Cut Trim

  func testSmartCutMidGOPZeroPreCutFramesAndVisualAccuracy() async throws {
    let dir = try folder()
    let src = dir.appendingPathComponent("src.mp4")
    let out = dir.appendingPathComponent("trimmed.mp4")
    try makeH264Fixture(at: src, seconds: 10, audio: true)

    let encoder = try RecordEncoder()
    let strategy = try await encoder.trimWithStrategy(src, start: 2.3, end: 8.8, to: out)
    XCTAssertEqual(strategy, .smartCutSplice)
    try await assertPrivacySafeTrimOutput(out, expectedDuration: 6.5, expectAudio: true)

    // Confirm frame 0 visually matches t = 2.3s (and NOT t = 0.0s).
    let out0 = dir.appendingPathComponent("out0.png")
    let srcStart = dir.appendingPathComponent("src_start.png")
    let srcZero = dir.appendingPathComponent("src_zero.png")
    _ = try extractFramePNG(out, at: nil, to: out0)
    _ = try extractFramePNG(src, at: 2.3, to: srcStart)
    _ = try extractFramePNG(src, at: 0.0, to: srcZero)

    let psnrStart = try measurePSNR(out0, srcStart)
    let psnrZero = try measurePSNR(out0, srcZero)
    XCTAssertGreaterThan(psnrStart, 32.0, "Frame 0 should match source at t=2.3s")
    XCTAssertGreaterThan(psnrStart - psnrZero, 10.0, "Frame 0 must not leak t=0.0s pre-cut content")
  }

  func testSmartCutExactKeyframeOneFrameBeforeAndSilentVideo() async throws {
    let dir = try folder()
    let src = dir.appendingPathComponent("src.mp4")
    try makeH264Fixture(at: src, seconds: 10, audio: true)
    let encoder = try RecordEncoder()

    // Exact keyframe cut (K = 2.0s) uses direct stream copy with zero pre-cut frames.
    let exactOut = dir.appendingPathComponent("exact.mp4")
    let exactStrategy = try await encoder.trimWithStrategy(src, start: 2.0, end: 8.0, to: exactOut)
    XCTAssertEqual(exactStrategy, .smartCutStreamCopy)
    try await assertPrivacySafeTrimOutput(exactOut, expectedDuration: 6.0, expectAudio: true)

    // 1 frame before keyframe (start = 1.96s, K = 2.0s) cleanly splices tiny head + tail.
    let oneFrameOut = dir.appendingPathComponent("oneframe.mp4")
    let oneFrameStrategy = try await encoder.trimWithStrategy(src, start: 1.96, end: 8.0, to: oneFrameOut)
    XCTAssertEqual(oneFrameStrategy, .smartCutSplice)
    try await assertPrivacySafeTrimOutput(oneFrameOut, expectedDuration: 6.04, expectAudio: true)

    // Video with no audio track trims cleanly via Smart-Cut.
    let silentSrc = dir.appendingPathComponent("silent.mp4")
    let silentOut = dir.appendingPathComponent("silent_out.mp4")
    try makeH264Fixture(at: silentSrc, seconds: 10, audio: false)
    let silentStrategy = try await encoder.trimWithStrategy(silentSrc, start: 2.3, end: 8.3, to: silentOut)
    XCTAssertEqual(silentStrategy, .smartCutSplice)
    try await assertPrivacySafeTrimOutput(silentOut, expectedDuration: 6.0, expectAudio: false)
  }

  func testSmartCutVideoToolboxRecordingSplicesCleanlyForAVFoundation() async throws {
    let dir = try folder()
    let src = dir.appendingPathComponent("vt.mp4")
    let out = dir.appendingPathComponent("vt_out.mp4")
    try makeH264Fixture(at: src, seconds: 10, audio: true, videoToolbox: true)

    let encoder = try RecordEncoder()
    let strategy = try await encoder.trimWithStrategy(src, start: 2.3, end: 8.3, to: out)
    XCTAssertEqual(strategy, .smartCutSplice)
    try await assertPrivacySafeTrimOutput(out, expectedDuration: 6.0, expectAudio: true)
  }

  func testSmartCutFallbacksForShortClipHEVCInvalidRangeMissingFileAndCancel() async throws {
    let dir = try folder()
    let src = dir.appendingPathComponent("src.mp4")
    try makeH264Fixture(at: src, seconds: 10, audio: true)
    let encoder = try RecordEncoder()

    // Short clip (< 2s remaining after keyframe) falls back cleanly to unthrottled full re-encode.
    let shortOut = dir.appendingPathComponent("short.mp4")
    let shortStrategy = try await encoder.trimWithStrategy(src, start: 2.3, end: 3.8, to: shortOut)
    XCTAssertEqual(shortStrategy, .fullReencode)
    try await assertPrivacySafeTrimOutput(shortOut, expectedDuration: 1.5, expectAudio: true)

    // Non-H.264 (HEVC) input falls back cleanly to full H.264 re-encode.
    let hevcSrc = dir.appendingPathComponent("hevc.mp4")
    try runSystemFFmpeg([
      "-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
      "-t", "8", "-c:v", "hevc_videotoolbox", "-b:v", "2M", "-tag:v", "hvc1",
      "-c:a", "aac", hevcSrc.path,
    ])
    let hevcOut = dir.appendingPathComponent("hevc_out.mp4")
    let hevcStrategy = try await encoder.trimWithStrategy(hevcSrc, start: 2.3, end: 7.3, to: hevcOut)
    XCTAssertEqual(hevcStrategy, .fullReencode)
    try await assertPrivacySafeTrimOutput(hevcOut, expectedDuration: 5.0, expectAudio: true)

    // Invalid ranges & missing file throw RecordProblem without creating an output file.
    for (badStart, badEnd) in [(5.0, 2.0), (-1.0, 3.0), (2.0, 2.0), (Double.nan, 3.0)] {
      let badOut = dir.appendingPathComponent(UUID().uuidString + ".mp4")
      do {
        try await encoder.trim(src, start: badStart, end: badEnd, to: badOut)
        XCTFail("Expected RecordProblem for invalid range \(badStart)..\(badEnd)")
      } catch is RecordProblem {}
      XCTAssertFalse(FileManager.default.fileExists(atPath: badOut.path))
    }

    let missingOut = dir.appendingPathComponent("missing_out.mp4")
    do {
      try await encoder.trim(dir.appendingPathComponent("does-not-exist.mp4"), start: 1, end: 4, to: missingOut)
      XCTFail("Expected error for missing input")
    } catch is RecordProblem {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: missingOut.path))

    // Pre-cancelled encoder throws CancellationError without running FFmpeg or writing output.
    let cancelled = try RecordEncoder()
    cancelled.cancel()
    let cancelOut = dir.appendingPathComponent("cancel_out.mp4")
    do {
      try await cancelled.trim(src, start: 2.3, end: 8.3, to: cancelOut)
      XCTFail("Expected CancellationError")
    } catch is CancellationError {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: cancelOut.path))
  }

  private func measurePSNR(_ a: URL, _ b: URL) throws -> Double {
    let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
    guard let path else { throw XCTSkip("Missing system ffmpeg for PSNR verification") }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = ["-nostdin", "-i", a.path, "-i", b.path, "-lavfi", "psnr", "-f", "null", "-"]
    let err = Pipe()
    task.standardOutput = FileHandle.nullDevice
    task.standardError = err
    try task.run()
    let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    guard let line = text.split(separator: "\n").last(where: { $0.contains("PSNR") }),
          let avgRange = line.range(of: "average:") else {
      throw RecordProblem("Could not parse PSNR output: \(text)")
    }
    let token = String(line[avgRange.upperBound...].split(separator: " ").first ?? "")
    return token == "inf" ? .infinity : (Double(token) ?? 0)
  }
}
