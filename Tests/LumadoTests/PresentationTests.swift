import AVFoundation
import AppKit
import Speech
import XCTest

@testable import Lumado

final class PresentationTests: XCTestCase {
  private func work() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  private func run(_ command: String, _ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: command)
    p.arguments = args
    try p.run()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
  }

  private func makeClip(in root: URL, sound: Bool) throws -> URL {
    let source = root.appendingPathComponent("source.mp4")
    let tool = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
    guard let tool else { throw XCTSkip("Install FFmpeg for fixture generation.") }
    var args = [
      "-loglevel", "error", "-nostdin", "-f", "lavfi", "-i",
      "color=c=0x125a67:s=960x540:r=30,drawbox=x=160:y=90:w=50:h=70:color=white:t=fill",
    ]
    if sound {
      let voice = root.appendingPathComponent("synthetic.aiff")
      try run(
        "/usr/bin/say",
        ["-o", voice.path, "Please open the window and click the green button to continue."])
      args += ["-i", voice.path, "-c:a", "aac", "-af", "apad"]
    }
    try run(tool, args + ["-t", "5", "-c:v", "libx264", "-preset", "ultrafast", source.path])
    return source
  }

  func testTimelineEscapesPauseAndControlPanel() throws {
    var path = PointerTrack()
    let area = CGRect(x: -100, y: 700, width: 500, height: 300)
    path.sample(time: 0, point: CGPoint(x: 150, y: 850), pressed: true, in: area, ignoring: nil)
    path.sample(time: 0.1, point: CGPoint(x: 155, y: 850), pressed: false, in: area, ignoring: area)
    path.sample(time: 1.1, point: .zero, pressed: true, in: area, ignoring: nil)
    let joined = PointerTrack.joined([path, path], durations: [0.9, 0.6])
    XCTAssertEqual(joined.at(0)?.point, CGPoint(x: 0.5, y: 0.5))
    XCTAssertNil(joined.at(0.8)?.point)
    XCTAssertEqual(joined.at(0.92)?.point, CGPoint(x: 0.5, y: 0.5))
    XCTAssertEqual(joined.samples.filter(\.click).map(\.time), [0, 0.9])
    let movie = MovieRenderer(track: joined, style: MovieStyle(zoom: true, halo: true), cues: [])
    XCTAssertEqual(movie.transform(at: 0.8, in: area), .identity)
    XCTAssertThrowsError(try Caption.parse("0 2 hello\n1 2 overlap", duration: 3))
    XCTAssertThrowsError(try Caption.parse("0 nan hello", duration: 3))
    XCTAssertThrowsError(try Caption.parse("0 20 hello", duration: 3))
    let cues = try Caption.parse("0.25 1.5 Press here\n1.5 2.5 Done", duration: 3)
    XCTAssertTrue(Caption.subtitles(cues).contains("00:00:00,250 --> 00:00:01,500\nPress here"))
  }

  func testPresentationExportAndDecodedFrames() async throws {
    let dir = try work()
    let raw = try makeClip(in: dir, sound: true)
    let before = try Data(contentsOf: raw)
    var path = PointerTrack()
    path.sample(
      time: 0.2, point: CGPoint(x: 0.5, y: 0.5), pressed: true, in: unitSquare, ignoring: nil)
    path.sample(
      time: 2.6, point: CGPoint(x: 1.2, y: 0.5), pressed: false, in: unitSquare, ignoring: nil)
    let renderer = MovieRenderer(
      track: path, style: MovieStyle(zoom: true, halo: true),
      cues: try Caption.parse("0.5 2 Click the green button", duration: 5))
    let dest = dir.appendingPathComponent("presentation.mp4")
    try await renderer.export(raw, to: dest)
    XCTAssertEqual(before, try Data(contentsOf: raw))
    let asset = AVURLAsset(url: dest)
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, 5, accuracy: 0.1)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(audio.count, 1)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    func image(_ seconds: Double) async throws -> CGImage {
      try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
    let during = try await image(1)
    let after = try await image(3)
    XCTAssertEqual(during.width, 960)
    func rgb(_ frame: CGImage, _ x: Int, _ y: Int) -> NSColor {
      NSBitmapImageRep(cgImage: frame.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!)
        .colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!
    }
    XCTAssertGreaterThan(rgb(after, 185, 110).redComponent, 0.9)
    XCTAssertLessThan(rgb(during, 185, 110).redComponent, 0.3)
    XCTAssertGreaterThan(rgb(during, 497, 270).redComponent, 0.45)
    XCTAssertLessThan(rgb(after, 480, 270).redComponent, 0.2)
    let words = try Raster.recognize(during)
    XCTAssertTrue(words.lowercased().contains("green"), words)
    XCTAssertFalse(try Raster.recognize(after).lowercased().contains("green"))
    if let folder = ProcessInfo.processInfo.environment["LUMADO_MOVIE_FIXTURES"] {
      let target = URL(fileURLWithPath: folder)
      try FileManager.default.copyItem(
        at: dest, to: target.appendingPathComponent("Presentation.mp4"))
      try Raster.encode(during).write(to: target.appendingPathComponent("During.png"))
    }
    do {
      try await renderer.export(raw, to: dest)
      XCTFail("Never replace the first export")
    } catch { XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path)) }
  }

  func testLocalTranscriptionAndSilentFallback() async throws {
    guard #available(macOS 26, *) else { throw XCTSkip("Automatic captions require macOS 26.") }
    let silent = try makeClip(in: work(), sound: false)
    do {
      _ = try await LocalCaptions.generate(silent)
      XCTFail("Silent movie must report missing sound")
    } catch { XCTAssertTrue(error.localizedDescription.contains("No audio track")) }
    guard SpeechTranscriber.isAvailable,
      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current),
      locale.language.languageCode?.identifier == "en",
      await SpeechTranscriber.installedLocales.contains(locale)
    else {
      throw XCTSkip("English speech model not installed.")
    }
    let clip = try makeClip(in: work(), sound: true)
    let captions = try await LocalCaptions.generate(clip)
    let lines = captions.map(\.line).joined(separator: "\n")
    print("Generated from synthetic speech", lines)
    XCTAssertTrue(lines.lowercased().contains("window"))
    XCTAssertTrue(lines.lowercased().contains("button"))
    XCTAssertFalse(try Caption.parse(lines, duration: 5).isEmpty)
  }

  func testRapidClicksContinueZoomSmoothly() throws {
    var path = PointerTrack()
    for (time, x) in [(0.0, 0.4), (0.55, 0.4), (0.70, 0.8)] {
      path.sample(
        time: time, point: CGPoint(x: x, y: 0.5), pressed: true, in: unitSquare, ignoring: nil)
      path.sample(
        time: time + 0.04, point: CGPoint(x: x, y: 0.5), pressed: false, in: unitSquare,
        ignoring: nil)
    }
    let renderer = MovieRenderer(track: path, style: MovieStyle(zoom: true), cues: [])
    for time in [0.55, 0.70] {
      let a = renderer.transform(at: time - 0.001, in: unitSquare)
      let b = renderer.transform(at: time, in: unitSquare)
      XCTAssertEqual(b.a, 1.52, accuracy: 0.001)
      XCTAssertEqual(a.a, b.a, accuracy: 0.001)
      XCTAssertEqual(a.tx, b.tx, accuracy: 0.001)
    }
    XCTAssertEqual(renderer.transform(at: 3, in: unitSquare), .identity)
  }

  func testReopenSubtitleFile() throws {
    let cues = try Caption.parse(
      "0.123 1.5 Hello there\n1.5 3.75 Save the edited movie.", duration: 5)
    let srt = Caption.subtitles(cues)
    XCTAssertEqual(try Caption.readSubtitles(srt, duration: 5), cues)
    XCTAssertEqual(
      try Caption.readSubtitles(srt.replacingOccurrences(of: "\n", with: "\r\n"), duration: 5), cues
    )
    XCTAssertThrowsError(try Caption.readSubtitles(srt, duration: 1))
    XCTAssertThrowsError(try Caption.readSubtitles("1\n00:00:00,000 --> nope\ntext", duration: 5))
  }
}
