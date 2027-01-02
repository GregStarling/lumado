import XCTest
import AVFoundation
import ImageIO
@testable import Lumado

final class RecordTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// Full FFmpeg generates fixtures and measures decoded output. The release
    /// helper runs only the app's conversion pipeline.
    @discardableResult
    private func ffmpeg(_ arguments: [String]) throws -> String {
        let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        guard let path else { throw XCTSkip("Install a full FFmpeg with lavfi for synthetic recording tests.") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-loglevel", "error", "-nostdin"] + arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    private func fixture(_ target: URL, seconds: Double, sound: Bool, size: String = "320x180") throws {
        var args = ["-f", "lavfi", "-i", "testsrc2=size=\(size):rate=30"]
        if sound {
            args += ["-f", "lavfi", "-i", "sine=frequency=650:sample_rate=48000",
                     "-f", "lavfi", "-i", "sine=frequency=320:sample_rate=48000",
                     "-map", "0:v", "-map", "1:a", "-map", "2:a", "-c:a", "aac"]
        }
        try ffmpeg(args + ["-t", String(seconds), "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2", target.path])
    }

    /// Compare presentation times of decoded white frames and tone onsets.
    /// Checking track durations alone misses both phase offsets and accumulating drift.
    func testAudioCuesStayWithinOneFrameOfVideoAcrossTwoResumes() async throws {
        let session = try RecordSession.create(in: folder(), options: RecordOptions(systemAudio: true, microphone: true))
        let video = "color=black:s=320x180:r=30,drawbox=color=white:t=fill:enable='eq(n,15)+eq(n,45)+eq(n,105)+eq(n,135)'"
        let system = "aevalsrc='if(between(t,0.5,0.58)+between(t,4.5,4.58),0.5*sin(2*PI*800*t),0)':s=48000"
        // The second input begins 250 ms later. Its first sample is not at movie time zero.
        let mic = "aevalsrc='if(between(t,1.25,1.33)+between(t,3.25,3.33),0.5*sin(2*PI*440*t),0)':s=44100"
        try ffmpeg(["-f", "lavfi", "-i", video, "-f", "lavfi", "-i", system, "-itsoffset", "0.25",
                    "-f", "lavfi", "-i", mic, "-map", "0:v", "-map", "1:a", "-map", "2:a",
                    "-t", "5", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2", "-c:a", "aac",
                    session.part(0).path])
        for index in 1...2 { try FileManager.default.copyItem(at: session.part(0), to: session.part(index)) }
        let file = try await RecordEncoder().finish(session, parts: session.parts)
        let white = "signalstats,metadata=mode=select:key=lavfi.signalstats.YAVG:value=128:function=greater," +
            "metadata=mode=print:key=lavfi.signalstats.YAVG:file=-"
        let tones = "silencedetect=n=-30dB:d=0.12,ametadata=mode=print:key=lavfi.silence_end:file=-"
        let frames = try ffmpeg(["-i", file.path, "-an", "-vf", white, "-f", "null", "-"])
        let sound = try ffmpeg(["-i", file.path, "-vn", "-af", tones, "-f", "null", "-"])
        let flashes = frames.split(separator: "\n").filter { $0.hasPrefix("frame:") }
            .compactMap { Double($0.split(separator: ":").last ?? "") }
        let beeps = sound.split(separator: "\n").filter { $0.hasPrefix("lavfi.silence_end=") }
            .compactMap { Double($0.dropFirst("lavfi.silence_end=".count)) }
        XCTAssertEqual(flashes.count, 12)
        XCTAssertEqual(beeps.count, 12)
        let offsets = zip(flashes, beeps).map { abs($0 - $1) }
        let worst = try XCTUnwrap(offsets.max())
        let duration = try await AVURLAsset(url: file).load(.duration).seconds
        print("Recording \(duration)s, \(offsets.count) cues, maximum A/V offset \(worst * 1000) ms")
        XCTAssertEqual(duration, 15, accuracy: 0.12)
        XCTAssertLessThanOrEqual(worst, 1.0 / 30)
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

    func testGIFCaptureDimensionsAndFrameInterval() {
        let screen4K = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        // GIF with width=800 downscales in GPU hardware at capture time with even axes & target fps.
        let gif800 = RecordOptions(gif: true, width: 800, fps: 15)
        let scaled = gif800.capturePixels(area: screen4K, scale: 2)
        XCTAssertEqual(scaled.width, 800)
        XCTAssertEqual(scaled.height, 450)
        XCTAssertEqual(scaled.width % 2, 0)
        XCTAssertEqual(scaled.height % 2, 0)
        XCTAssertEqual(gif800.captureFrameInterval, CMTime(value: 1, timescale: 15))

        // Small region smaller than target width is never upscaled.
        let small = gif800.capturePixels(area: CGRect(x: 0, y: 0, width: 200, height: 150), scale: 2)
        XCTAssertEqual(small.width, 400)
        XCTAssertEqual(small.height, 300)

        // Odd target width is even-aligned for H.264 4:2:0.
        let oddGif = RecordOptions(gif: true, width: 799, fps: 10)
        let oddScaled = oddGif.capturePixels(area: screen4K, scale: 2)
        XCTAssertEqual(oddScaled.width, 798)
        XCTAssertEqual(oddScaled.height % 2, 0)
        XCTAssertEqual(oddGif.captureFrameInterval, CMTime(value: 1, timescale: 10))

        // width == 0 preserves native capture resolution while still honoring target GIF fps.
        let nativeGif = RecordOptions(gif: true, width: 0, fps: 12)
        let nativeSize = nativeGif.capturePixels(area: screen4K, scale: 2)
        XCTAssertEqual(nativeSize.width, 3840)
        XCTAssertEqual(nativeSize.height, 2160)
        XCTAssertEqual(nativeGif.captureFrameInterval, CMTime(value: 1, timescale: 12))

        // Non-GIF MP4 capture preserves full resolution and 30fps regardless of gif width/fps.
        let mp4 = RecordOptions(gif: false, width: 800, fps: 15)
        let mp4Size = mp4.capturePixels(area: screen4K, scale: 2)
        XCTAssertEqual(mp4Size.width, 3840)
        XCTAssertEqual(mp4Size.height, 2160)
        XCTAssertEqual(mp4.captureFrameInterval, CMTime(value: 1, timescale: 30))

        XCTAssertGreaterThanOrEqual(RecordEncoder.exportThreads, 2)
        XCTAssertLessThanOrEqual(RecordEncoder.exportThreads, 8)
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
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 640, fps: 10))
        try fixture(session.part(0), seconds: 5, sound: false, size: "800x450")
        let bytes = try Data(contentsOf: session.part(0))
        let index = try XCTUnwrap(bytes.range(of: Data("moov".utf8)))
        try bytes.prefix(index.lowerBound - 4).write(to: session.part(1))
        let pending = try XCTUnwrap(RecordSession.pending(in: root).first)
        XCTAssertEqual(pending.parts.count, 2)
        let good = await pending.readableParts()
        XCTAssertEqual(good, [pending.part(0)])
        let encoder = try RecordEncoder()
        let operation = Task { try await encoder.finish(pending, parts: good) }
        let child = try await waitForGIFChild(encoder, in: pending, writing: true)
        let file = try await operation.value
        try assertReaped(child)
        let images = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(images), 50)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(images, 0, nil)?.width, 640)
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(images, 49, nil))
        var total = 0.0
        for index in 0..<CGImageSourceGetCount(images) {
            let properties = CGImageSourceCopyPropertiesAtIndex(images, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            total += try XCTUnwrap(gif?[kCGImagePropertyGIFDelayTime] as? Double)
        }
        XCTAssertEqual(total, 5, accuracy: 0.01)
        XCTAssertEqual(pending.parts.count, 2)
        XCTAssertFalse(encoder.isRunning)
        try pending.discard()
        XCTAssertTrue(RecordSession.pending(in: root).isEmpty)
    }

    func testRecoverySkipsAudioOnlyAndTruncatedMediaWithIntactIndex() async throws {
        let root = try folder()
        let session = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
        let input = root.appendingPathComponent("source.mp4")
        try fixture(input, seconds: 1, sound: true)
        try ffmpeg(["-i", input.path, "-vn", "-c", "copy", session.part(0).path])
        try ffmpeg(["-i", input.path, "-c", "copy", "-movflags", "+faststart", session.part(1).path])
        let bytes = try Data(contentsOf: session.part(1))
        try bytes.prefix(bytes.count / 2).write(to: session.part(2))
        try bytes.write(to: session.part(3))
        let pending = try XCTUnwrap(RecordSession.pending(in: root).first)
        let good = await pending.readableParts()
        XCTAssertEqual(good, [pending.part(1), pending.part(3)])
        let file = try await RecordEncoder().finish(pending, parts: good)
        let duration = try await AVURLAsset(url: file).load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
        XCTAssertEqual(pending.parts.count, 4)
    }

    func testRecoveryKeepsOriginalsWhenTracksChangeAcrossResume() async throws {
        let root = try folder()
        let two = root.appendingPathComponent("dual.mp4")
        let one = root.appendingPathComponent("single.mp4")
        let silent = root.appendingPathComponent("silent.mp4")
        let resized = root.appendingPathComponent("resized.mp4")
        let resampled = root.appendingPathComponent("resampled.mp4")
        try fixture(two, seconds: 1, sound: true)
        try ffmpeg(["-i", two.path, "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", one.path])
        try ffmpeg(["-i", two.path, "-an", "-c", "copy", silent.path])
        try ffmpeg(["-i", one.path, "-c:v", "copy", "-ar", "44100", "-c:a", "aac", resampled.path])
        try fixture(resized, seconds: 1, sound: false, size: "640x360")
        let sound = RecordOptions(systemAudio: true, microphone: true)
        let muted = RecordOptions()
        let cases = [(sound, silent, one), (sound, one, silent), (sound, two, one), (sound, one, resampled),
                     (sound, silent, silent), (muted, silent, resized), (muted, one, one)]
        for (options, first, second) in cases {
            let session = try RecordSession.create(in: root, options: options)
            try FileManager.default.copyItem(at: first, to: session.part(0))
            try FileManager.default.copyItem(at: second, to: session.part(1))
            let parts = await session.readableParts()
            XCTAssertEqual(parts.count, 2)
            do {
                _ = try await RecordEncoder().finish(session, parts: parts)
                XCTFail("Incompatible parts must never produce a replacement recording")
            } catch let problem as RecordProblem {
                XCTAssertTrue(problem.localizedDescription.contains("Open folder"))
            }
            XCTAssertEqual(try Data(contentsOf: session.part(0)), try Data(contentsOf: first))
            XCTAssertEqual(try Data(contentsOf: session.part(1)), try Data(contentsOf: second))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: session.directory.path).count, 3)
        }
        XCTAssertEqual(RecordSession.pending(in: root).count, cases.count)
        // Accept a single mixed track as well as single-input and silent sessions.
        for options in [sound, RecordOptions(systemAudio: true), RecordOptions(microphone: true), muted] {
            let session = try RecordSession.create(in: root, options: options)
            let enabled = options.microphone || options.systemAudio
            for index in 0...1 {
                try FileManager.default.copyItem(at: enabled ? one : silent, to: session.part(index))
            }
            let file = try await RecordEncoder().finish(session, parts: session.parts)
            let tracks = try await AVURLAsset(url: file).loadTracks(withMediaType: .audio)
            XCTAssertEqual(tracks.count, enabled ? 1 : 0)
        }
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
        // Downscale 800px -> 640px routes through the FFmpeg fallback so this test verifies child-process reaping.
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 640))
        try Data([0, 1, 2]).write(to: session.part(0))
        let encoder = try RecordEncoder()
        do {
            _ = try await encoder.finish(session, parts: await session.readableParts())
            XCTFail("A corrupt take must never yield a new capture.")
        } catch is RecordProblem {}
        XCTAssertFalse(encoder.isRunning)
        XCTAssertEqual(RecordSession.pending(in: root).flatMap(\.parts).count, 1)
    }

    func testCancelDuringPaletteGeneration() async throws {
        try await cancelGIF(waitForOutput: false)
    }

    func testCancelWhileWritingGIF() async throws {
        try await cancelGIF(waitForOutput: true)
    }

    private func waitForGIFChild(_ encoder: RecordEncoder, in session: RecordSession, writing: Bool) async throws -> Int32? {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            if let running = encoder.runningProcessID {
                let files = try FileManager.default.contentsOfDirectory(at: session.directory,
                    includingPropertiesForKeys: [.fileSizeKey])
                let startedOutput = try files.contains {
                    guard $0.pathExtension == "gif" else { return false }
                    return (try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0
                }
                if writing ? startedOutput : !files.contains(where: { $0.pathExtension == "png" }) { return running }
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }

    private func assertReaped(_ pid: Int32?) throws {
        // Signal 0 sends no signal. Ask the OS whether the observed child was reaped.
        let child = try XCTUnwrap(pid)
        let result = kill(child, 0)
        let error = errno
        XCTAssertEqual(result, -1)
        XCTAssertEqual(error, ESRCH)
    }

    private func cancelGIF(waitForOutput: Bool) async throws {
        let root = try folder()
        // Downscale 800px -> 640px routes through the FFmpeg fallback so this test verifies child-process reaping.
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 640))
        try fixture(session.part(0), seconds: 5, sound: false, size: "800x450")
        let encoder = try RecordEncoder()
        let operation = Task { try await encoder.finish(session, parts: session.parts) }
        let pid = try await waitForGIFChild(encoder, in: session, writing: waitForOutput)
        encoder.cancel()
        do {
            _ = try await operation.value
            XCTFail("Cancellation unexpectedly wrote an output.")
        } catch is CancellationError {}
        XCTAssertFalse(encoder.isRunning)
        try assertReaped(pid)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: session.directory.path).sorted(),
                       [session.part(0).lastPathComponent, "settings.json"])
        let recovered = try XCTUnwrap(RecordSession.pending(in: root).first)
        let playable = await recovered.readableParts()
        XCTAssertEqual(playable.count, 1)
    }
}
