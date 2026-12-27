import XCTest
import AVFoundation
import ImageIO
@testable import Glint

final class RecordTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// Full FFmpeg generates the input. The release helper is deliberately built
    /// without synthetic devices and runs only the app's conversion pipeline.
    private func fixture(_ target: URL, seconds: Double, sound: Bool) throws {
        let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        guard let path else { throw XCTSkip("Install a full FFmpeg with lavfi for synthetic recording tests.") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        var args = ["-loglevel", "error", "-nostdin", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30"]
        if sound {
            args += ["-f", "lavfi", "-i", "sine=frequency=650:sample_rate=48000",
                     "-f", "lavfi", "-i", "sine=frequency=320:sample_rate=48000",
                     "-map", "0:v", "-map", "1:a", "-map", "2:a", "-c:a", "aac"]
        }
        task.arguments = args + ["-t", String(seconds), "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2", target.path]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    func testRegionOnRotatedLeftDisplay() {
        let display = CGRect(x: -1000, y: 500, width: 1000, height: 1800)
        let selection = CGRect(x: -200, y: 1275, width: 300, height: 275)
        let source = RecordOptions.sourceRect(selection: selection, screen: display)
        XCTAssertEqual(source, CGRect(x: 800, y: 750, width: 200, height: 275))
        let size = RecordOptions.pixels(area: source, scale: 2)
        XCTAssertEqual(size.width, 400)
        XCTAssertEqual(size.height, 550)
        let large = RecordOptions.pixels(area: CGRect(x: 0, y: 0, width: 4103, height: 2403), scale: 2)
        XCTAssertLessThanOrEqual(large.width * large.height, 4096 * 2304)
        XCTAssertEqual(large.height % 2, 0)
        XCTAssertEqual(large.width % 2, 0)
    }

    func testPauseResumeMixFastStartAndTrim() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true, microphone: true))
        try fixture(session.part(0), seconds: 7.5, sound: true)
        try FileManager.default.copyItem(at: session.part(0), to: session.part(1))
        let encoder = try RecordEncoder()
        let file = try await encoder.finish(session, parts: session.parts)
        let data = try Data(contentsOf: file)
        let moov = try XCTUnwrap(data.range(of: Data("moov".utf8)))
        let mdat = try XCTUnwrap(data.range(of: Data("mdat".utf8)))
        XCTAssertLessThan(moov.lowerBound, mdat.lowerBound)
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 15, accuracy: 0.12)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videos.count, 1)
        XCTAssertEqual(sounds.count, 1)
        let video = try await XCTUnwrap(videos.first).load(.timeRange, .formatDescriptions)
        let audio = try await XCTUnwrap(sounds.first).load(.timeRange, .formatDescriptions)
        XCTAssertEqual(video.0.duration.seconds, audio.0.duration.seconds, accuracy: 0.1)
        XCTAssertEqual(video.1.first?.mediaSubType.rawValue, kCMVideoCodecType_H264)
        XCTAssertEqual(audio.1.first?.mediaSubType.rawValue, kAudioFormatMPEG4AAC)
        let trimmed = root.appendingPathComponent("short.mp4")
        try await encoder.trim(file, start: 1.3, end: 2.8, to: trimmed)
        let shorter = try await AVURLAsset(url: trimmed).load(.duration)
        XCTAssertEqual(shorter.seconds, 1.5, accuracy: 0.1)
        XCTAssertFalse(encoder.isRunning)
    }

    func testRecoveryWithTruncatedTailAndFiveSecondGIF() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 240, fps: 10))
        try fixture(session.part(0), seconds: 5, sound: false)
        try Data([0, 1, 2]).write(to: session.part(1))
        let pending = try XCTUnwrap(RecordSession.pending(in: root).first)
        XCTAssertEqual(pending.parts.count, 2)
        let good = await pending.readableParts()
        XCTAssertEqual(good.count, 1)
        let encoder = try RecordEncoder()
        let file = try await encoder.finish(pending, parts: good)
        let images = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(images), 50)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(images, 0, nil)?.width, 240)
        XCTAssertFalse(encoder.isRunning)
        try pending.discard()
        XCTAssertTrue(RecordSession.pending(in: root).isEmpty)
    }

    func testSilentMovieAndInvalidTrim() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions())
        try fixture(session.part(0), seconds: 1, sound: false)
        let encoder = try RecordEncoder()
        let movie = try await encoder.finish(session, parts: session.parts)
        let audio = try await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        XCTAssertTrue(audio.isEmpty)
        let output = root.appendingPathComponent("invalid.mp4")
        do {
            try await encoder.trim(movie, start: 0.5, end: 0.3, to: output)
            XCTFail("An inverted range should be rejected.")
        } catch is RecordProblem {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(RecordSession.pending(in: root).flatMap(\.parts).count, 1)
    }

    func testNoCompleteSegmentsAreRetainedForManualRecovery() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true))
        try Data([0, 1, 2]).write(to: session.part(0))
        let encoder = try RecordEncoder()
        do {
            _ = try await encoder.finish(session, parts: await session.readableParts())
            XCTFail("A corrupt take must never yield a new capture.")
        } catch is RecordProblem {}
        XCTAssertFalse(encoder.isRunning)
        XCTAssertEqual(RecordSession.pending(in: root).flatMap(\.parts).count, 1)
    }

    func testCancelInFlight() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true))
        try fixture(session.part(0), seconds: 5, sound: false)
        let encoder = try RecordEncoder()
        let operation = Task { try await encoder.finish(session, parts: session.parts) }
        for _ in 0..<200 where !encoder.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(encoder.isRunning)
        encoder.cancel()
        do {
            _ = try await operation.value
            XCTFail("Cancellation unexpectedly wrote an output.")
        } catch is CancellationError {}
        XCTAssertFalse(encoder.isRunning)
        XCTAssertEqual(session.parts.count, 1)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: session.directory.path).contains {
            $0.hasSuffix(".gif") || $0.hasSuffix(".png")
        })
    }
}
