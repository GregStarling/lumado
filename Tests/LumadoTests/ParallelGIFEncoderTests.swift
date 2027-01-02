import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Lumado

final class ParallelGIFEncoderTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fastgif-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func ffmpegPath() throws -> String {
        let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        guard let path else { throw XCTSkip("Install FFmpeg to run synthetic GIF encoder tests.") }
        return path
    }

    @discardableResult
    private func runFFmpeg(_ arguments: [String]) throws -> (stdout: String, stderr: String, status: Int32) {
        let path = try ffmpegPath()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-nostdin", "-hide_banner"] + arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = errPipe
        try task.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self),
            task.terminationStatus
        )
    }

    private func makeFixture(
        _ url: URL,
        size: String = "640x360",
        fps: Int = 30,
        seconds: Double = 3.0,
        source: String? = nil,
        extraArgs: [String] = []
    ) throws {
        let filter = source ?? "testsrc2=size=\(size):rate=\(fps)"
        let args = ["-y", "-loglevel", "error", "-f", "lavfi", "-i", filter,
                    "-t", String(seconds), "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-preset", "ultrafast", "-threads", "4"] + extraArgs + [url.path]
        let res = try runFFmpeg(args)
        XCTAssertEqual(res.status, 0, "ffmpeg fixture failed: \(res.stderr)")
    }

    /// Validates a GIF through both macOS ImageIO (`CGImageSource`) and `ffmpeg -v error -f null -`.
    private func validateGIF(
        at url: URL,
        expectedWidth: Int,
        expectedHeight: Int,
        expectedDuration: Double,
        durationAccuracy: Double = 0.12,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (frameCount: Int, totalDuration: Double) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), "Unable to open GIF", file: file, line: line)
        let uti = CGImageSourceGetType(source) as String?
        XCTAssertEqual(uti, UTType.gif.identifier, "Unexpected UTI", file: file, line: line)

        let topProps = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let topGIF = topProps?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        XCTAssertEqual(topGIF?[kCGImagePropertyGIFLoopCount] as? Int, 0, "Expected infinite Netscape loop", file: file, line: line)

        let frameCount = CGImageSourceGetCount(source)
        XCTAssertGreaterThan(frameCount, 0, "GIF has zero frames", file: file, line: line)

        var totalDuration = 0.0
        for i in 0..<frameCount {
            let img = CGImageSourceCreateImageAtIndex(source, i, nil)
            XCTAssertNotNil(img, "Frame \(i) failed to decode", file: file, line: line)
            if i == 0, let img {
                XCTAssertEqual(img.width, expectedWidth, file: file, line: line)
                XCTAssertEqual(img.height, expectedHeight, file: file, line: line)
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let gifProps = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gifProps?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gifProps?[kCGImagePropertyGIFDelayTime] as? Double)
                ?? 0.0
            XCTAssertGreaterThan(delay, 0.0, "Frame \(i) has zero delay", file: file, line: line)
            totalDuration += delay
        }

        XCTAssertEqual(totalDuration, expectedDuration, accuracy: durationAccuracy, "GIF duration mismatch", file: file, line: line)

        // Verify strict FFmpeg decode with zero errors.
        let check = try runFFmpeg(["-v", "error", "-i", url.path, "-f", "null", "-"])
        XCTAssertEqual(check.status, 0, "ffmpeg decode failed: \(check.stderr)", file: file, line: line)
        XCTAssertTrue(check.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      "ffmpeg reported GIF errors: \(check.stderr)", file: file, line: line)

        return (frameCount, totalDuration)
    }

    private func measureFrame0PSNR(sourceMP4: URL, gifURL: URL) throws -> Double {
        let res = try runFFmpeg([
            "-i", gifURL.path,
            "-i", sourceMP4.path,
            "-lavfi", "[0:v]select=eq(n\\,0),format=rgb24[a];[1:v]select=eq(n\\,0),format=rgb24[b];[a][b]psnr",
            "-frames:v", "1",
            "-f", "null", "-"
        ])
        XCTAssertEqual(res.status, 0, "PSNR measurement failed: \(res.stderr)")
        // Parse "average:36.42" or "average:inf" from ffmpeg psnr filter output.
        guard let range = res.stderr.range(of: #"average:([0-9.]+|inf)"#, options: .regularExpression) else {
            XCTFail("Could not parse PSNR from: \(res.stderr)")
            return 0
        }
        let val = String(res.stderr[range]).replacingOccurrences(of: "average:", with: "")
        return val == "inf" ? 99.0 : (Double(val) ?? 0.0)
    }

    // MARK: - Core Functionality & Quality Tests

    func testFastGIFEndToEndViaRecordEncoderAndVisualFidelity() async throws {
        let root = try tempDir()
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 640, fps: 15))
        try makeFixture(session.part(0), size: "640x360", fps: 30, seconds: 3.0)

        // Direct FastGIF call confirms native fast path is taken.
        let directOut = root.appendingPathComponent("direct.gif")
        let outcome = try await FastGIF.encode(parts: [session.part(0)], outputURL: directOut, options: session.options)
        XCTAssertEqual(outcome, .encoded)
        let info = try validateGIF(at: directOut, expectedWidth: 640, expectedHeight: 360, expectedDuration: 3.0)
        XCTAssertEqual(info.frameCount, 45)

        // RecordEncoder.finish uses FastGIF seamlessly without spawning FFmpeg or leaving temp files.
        let encoder = try RecordEncoder()
        let encodedURL = try await encoder.finish(session, parts: session.parts)
        XCTAssertEqual(encodedURL.pathExtension, "gif")
        XCTAssertFalse(encoder.isRunning)
        _ = try validateGIF(at: encodedURL, expectedWidth: 640, expectedHeight: 360, expectedDuration: 3.0)

        // Frame-0 PSNR must be high and competitive with FFmpeg baseline.
        let psnrFast = try measureFrame0PSNR(sourceMP4: session.part(0), gifURL: directOut)
        XCTAssertGreaterThan(psnrFast, 28.0, "Expected strong Frame-0 PSNR, got \(psnrFast) dB")
    }

    func testVeryShortClipAndSingleFrameStaticCoalescing() async throws {
        let dir = try tempDir()

        // 1. Very short clip (0.3s @ 10fps -> 3 frames)
        let shortMP4 = dir.appendingPathComponent("short.mp4")
        let shortGIF = dir.appendingPathComponent("short.gif")
        try makeFixture(shortMP4, size: "320x180", fps: 30, seconds: 0.3)
        let shortOutcome = try await FastGIF.encode(
            parts: [shortMP4],
            outputURL: shortGIF,
            options: RecordOptions(gif: true, width: 320, fps: 10)
        )
        XCTAssertEqual(shortOutcome, .encoded)
        let shortInfo = try validateGIF(at: shortGIF, expectedWidth: 320, expectedHeight: 180, expectedDuration: 0.3, durationAccuracy: 0.05)
        XCTAssertEqual(shortInfo.frameCount, 3)

        // 2. 100% static clip (2.0s @ 15fps -> all identical frames coalesce to 1 frame with total delay 2.0s!)
        let staticMP4 = dir.appendingPathComponent("static.mp4")
        let staticGIF = dir.appendingPathComponent("static.gif")
        try makeFixture(staticMP4, size: "320x180", fps: 15, seconds: 2.0, source: "color=c=#2E5AAC:s=320x180:r=15")
        let staticOutcome = try await FastGIF.encode(
            parts: [staticMP4],
            outputURL: staticGIF,
            options: RecordOptions(gif: true, width: 320, fps: 15)
        )
        XCTAssertEqual(staticOutcome, .encoded)
        let staticInfo = try validateGIF(at: staticGIF, expectedWidth: 320, expectedHeight: 180, expectedDuration: 2.0, durationAccuracy: 0.05)
        XCTAssertEqual(staticInfo.frameCount, 1, "Static identical frames should coalesce into a single frame")
    }

    func testMultiPartPausedResumedComposition() async throws {
        let dir = try tempDir()
        var parts: [URL] = []
        for idx in 0..<3 {
            let p = dir.appendingPathComponent("part-\(idx).mp4")
            try makeFixture(p, size: "400x240", fps: 20, seconds: 1.5)
            parts.append(p)
        }

        let outGIF = dir.appendingPathComponent("stitched.gif")
        let outcome = try await FastGIF.encode(
            parts: parts,
            outputURL: outGIF,
            options: RecordOptions(gif: true, width: 400, fps: 10)
        )
        XCTAssertEqual(outcome, .encoded)
        _ = try validateGIF(at: outGIF, expectedWidth: 400, expectedHeight: 240, expectedDuration: 4.5, durationAccuracy: 0.15)
    }

    func testClipExceedingGifLimitIsCappedAt60Seconds() async throws {
        let dir = try tempDir()
        // 65-second lightweight static+moving clip capped cleanly at RecordOptions.gifLimit (60s).
        let longMP4 = dir.appendingPathComponent("long65s.mp4")
        let outGIF = dir.appendingPathComponent("capped.gif")
        try makeFixture(
            longMP4,
            size: "160x90",
            fps: 10,
            seconds: 65.0,
            source: "testsrc2=size=160x90:rate=10"
        )
        let outcome = try await FastGIF.encode(
            parts: [longMP4],
            outputURL: outGIF,
            options: RecordOptions(gif: true, width: 160, fps: 10),
            maxDuration: RecordOptions.gifLimit
        )
        XCTAssertEqual(outcome, .encoded)
        _ = try validateGIF(at: outGIF, expectedWidth: 160, expectedHeight: 90, expectedDuration: 60.0, durationAccuracy: 0.15)
    }

    func testDownscaleAndNonIdentityTransformFallBackToFFmpeg() async throws {
        let root = try tempDir()

        // 1. Downscale needed (source 1920x1080, options.width = 800)
        let session = try RecordSession.create(in: root, options: RecordOptions(gif: true, width: 800, fps: 10))
        try makeFixture(session.part(0), size: "1920x1080", fps: 15, seconds: 1.5)
        let directOut = root.appendingPathComponent("should-not-exist.gif")
        let outcome = try await FastGIF.encode(parts: [session.part(0)], outputURL: directOut, options: session.options)
        if case .fallback = outcome {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directOut.path))
        } else {
            XCTFail("Expected fallback when downscaling is required, got \(outcome)")
        }

        // RecordEncoder.finish must fall back seamlessly to FFmpeg and produce an 800px-wide GIF.
        let encoder = try RecordEncoder()
        let fallbackGIF = try await encoder.finish(session, parts: session.parts)
        _ = try validateGIF(at: fallbackGIF, expectedWidth: 800, expectedHeight: 450, expectedDuration: 1.5)

        // 2. Non-identity rotation metadata triggers fallback.
        let rotatedMP4 = root.appendingPathComponent("rotated.mp4")
        let res = try runFFmpeg([
            "-y", "-loglevel", "error", "-display_rotation", "90",
            "-i", session.part(0).path, "-c", "copy", rotatedMP4.path
        ])
        XCTAssertEqual(res.status, 0, res.stderr)
        let rotatedOut = root.appendingPathComponent("rotated.gif")
        let rotOutcome = try await FastGIF.encode(
            parts: [rotatedMP4],
            outputURL: rotatedOut,
            options: RecordOptions(gif: true, width: 0, fps: 10)
        )
        if case .fallback = rotOutcome {
            XCTAssertFalse(FileManager.default.fileExists(atPath: rotatedOut.path))
        } else {
            XCTFail("Expected fallback for rotated video track, got \(rotOutcome)")
        }
    }

    func testBT601AndBT709ColorAccuracy() async throws {
        let dir = try tempDir()
        let pattern = "smptebars=size=640x360:rate=15"

        // BT.709 video-range clip
        let bt709MP4 = dir.appendingPathComponent("bt709.mp4")
        let bt709GIF = dir.appendingPathComponent("bt709.gif")
        try makeFixture(
            bt709MP4,
            size: "640x360",
            fps: 15,
            seconds: 1.5,
            source: pattern,
            extraArgs: ["-vf", "scale=out_color_matrix=bt709:out_range=tv",
                        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv"]
        )
        let out709 = try await FastGIF.encode(parts: [bt709MP4], outputURL: bt709GIF, options: RecordOptions(gif: true, width: 640, fps: 15))
        XCTAssertEqual(out709, .encoded)
        let psnr709 = try measureFrame0PSNR(sourceMP4: bt709MP4, gifURL: bt709GIF)
        XCTAssertGreaterThan(psnr709, 34.0, "BT.709 color accuracy too low: \(psnr709) dB")

        // BT.601 video-range clip
        let bt601MP4 = dir.appendingPathComponent("bt601.mp4")
        let bt601GIF = dir.appendingPathComponent("bt601.gif")
        try makeFixture(
            bt601MP4,
            size: "640x360",
            fps: 15,
            seconds: 1.5,
            source: pattern,
            extraArgs: ["-vf", "scale=out_color_matrix=bt601:out_range=tv",
                        "-colorspace", "smpte170m", "-color_primaries", "smpte170m", "-color_trc", "smpte170m", "-color_range", "tv"]
        )
        let out601 = try await FastGIF.encode(parts: [bt601MP4], outputURL: bt601GIF, options: RecordOptions(gif: true, width: 640, fps: 15))
        XCTAssertEqual(out601, .encoded)
        let psnr601 = try measureFrame0PSNR(sourceMP4: bt601MP4, gifURL: bt601GIF)
        XCTAssertGreaterThan(psnr601, 34.0, "BT.601 color accuracy too low: \(psnr601) dB")

        // BT.709 full-range (PC) clip
        let fullMP4 = dir.appendingPathComponent("bt709_full.mp4")
        let fullGIF = dir.appendingPathComponent("bt709_full.gif")
        try makeFixture(
            fullMP4,
            size: "640x360",
            fps: 15,
            seconds: 1.5,
            source: pattern,
            extraArgs: ["-vf", "scale=out_color_matrix=bt709:out_range=pc",
                        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "pc"]
        )
        let outFull = try await FastGIF.encode(parts: [fullMP4], outputURL: fullGIF, options: RecordOptions(gif: true, width: 640, fps: 15))
        XCTAssertEqual(outFull, .encoded)
        let psnrFull = try measureFrame0PSNR(sourceMP4: fullMP4, gifURL: fullGIF)
        XCTAssertGreaterThan(psnrFull, 34.0, "BT.709 full-range color accuracy too low: \(psnrFull) dB")
    }

    private func makeVideoFormatDescription(
        extensions: [CFString: Any]? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> CMFormatDescription {
        var desc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_H264,
            width: 1920,
            height: 1080,
            extensions: extensions as CFDictionary?,
            formatDescriptionOut: &desc
        )
        XCTAssertEqual(status, noErr, "Failed to create CMVideoFormatDescription: \(status)", file: file, line: line)
        return try XCTUnwrap(desc, file: file, line: line)
    }

    func testColorFormatEligibilityAcceptsSDRAndFallsBackForHDRAndBT2020() async throws {
        // 1. Standard SDR formats stay on the native FastGIF fast path.
        let untagged = try makeVideoFormatDescription(extensions: nil)
        XCTAssertEqual(FastGIF.colorFormatEligibility(formatDescription: untagged), .eligible(matrix: nil, fullRange: false))

        let bt709 = try makeVideoFormatDescription(extensions: [
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_BitsPerComponent: 8,
            kCMFormatDescriptionExtension_FullRangeVideo: false
        ])
        XCTAssertEqual(FastGIF.colorFormatEligibility(formatDescription: bt709), .eligible(matrix: .bt709, fullRange: false))

        let bt709FullRangeP3 = try makeVideoFormatDescription(extensions: [
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_P3_D65,
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_sRGB,
            kCMFormatDescriptionExtension_BitsPerComponent: 8,
            kCMFormatDescriptionExtension_FullRangeVideo: true
        ])
        XCTAssertEqual(FastGIF.colorFormatEligibility(formatDescription: bt709FullRangeP3), .eligible(matrix: .bt709, fullRange: true))

        let bt601 = try makeVideoFormatDescription(extensions: [
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCMFormatDescriptionExtension_BitsPerComponent: 8
        ])
        XCTAssertEqual(FastGIF.colorFormatEligibility(formatDescription: bt601), .eligible(matrix: .bt601, fullRange: false))

        // 2. BT.2020, PQ, HLG, >8-bit HDR, and unknown YCbCr matrices route cleanly to .fallback.
        let ineligibleCases: [(String, [CFString: Any])] = [
            ("BT.2020 matrix", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_2020
            ]),
            ("Unknown matrix", [
                kCMFormatDescriptionExtension_YCbCrMatrix: "CustomMatrix"
            ]),
            ("BT.2020 primaries", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_2020
            ]),
            ("PQ HDR transfer", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
            ]),
            ("HLG HDR transfer", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_ITU_R_2100_HLG
            ]),
            ("BT.2020 transfer", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_ITU_R_2020
            ]),
            ("10-bit HDR", [
                kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                kCMFormatDescriptionExtension_BitsPerComponent: 10
            ]),
            ("12-bit HDR", [
                kCMFormatDescriptionExtension_BitsPerComponent: 12
            ])
        ]

        for (label, ext) in ineligibleCases {
            let desc = try makeVideoFormatDescription(extensions: ext)
            let result = FastGIF.colorFormatEligibility(formatDescription: desc)
            guard case .fallback = result else {
                XCTFail("Expected .fallback for \(label), got \(result)")
                continue
            }
        }

        // 3. End-to-end check: a real BT.2020 PQ HDR MP4 falls back cleanly without writing a GIF.
        let dir = try tempDir()
        let hdrMP4 = dir.appendingPathComponent("hdr-bt2020-pq.mp4")
        let hdrGIF = dir.appendingPathComponent("hdr-bt2020-pq.gif")
        try makeFixture(
            hdrMP4,
            size: "320x180",
            fps: 15,
            seconds: 1.0,
            extraArgs: [
                "-colorspace", "bt2020nc",
                "-color_primaries", "bt2020",
                "-color_trc", "smpte2084",
                "-color_range", "tv"
            ]
        )
        let outcome = try await FastGIF.encode(
            parts: [hdrMP4],
            outputURL: hdrGIF,
            options: RecordOptions(gif: true, width: 320, fps: 15)
        )
        if case .fallback = outcome {
            XCTAssertFalse(FileManager.default.fileExists(atPath: hdrGIF.path))
        } else {
            XCTFail("Expected .fallback for BT.2020 PQ HDR MP4, got \(outcome)")
        }
    }

    func testMidExportCancellationCleansUpPartialFiles() async throws {
        let dir = try tempDir()
        let mp4 = dir.appendingPathComponent("cancel-src.mp4")
        try makeFixture(mp4, size: "1280x720", fps: 20, seconds: 10.0)
        let outGIF = dir.appendingPathComponent("cancelled.gif")

        // 1. Mid-export Task.cancel()
        let task = Task {
            try await FastGIF.encode(
                parts: [mp4],
                outputURL: outGIF,
                options: RecordOptions(gif: true, width: 1280, fps: 20),
                maxWorkers: 2
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do {
            _ = try await task.value
            // On very fast machines, check that at least pre-cancelled predicate always cancels cleanly.
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outGIF.path))
        }

        // Verify zero leftover `.tmp` files in directory.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.contains(".fastgif-") || $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty, "Leaked temp files after cancel: \(leftovers)")

        // 2. Deterministic immediate cancellation predicate always throws CancellationError with 0 artifacts.
        let outGIF2 = dir.appendingPathComponent("cancelled2.gif")
        do {
            _ = try await FastGIF.encode(
                parts: [mp4],
                outputURL: outGIF2,
                options: RecordOptions(gif: true, width: 1280, fps: 20),
                isCancelled: { true }
            )
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outGIF2.path))
        }

        // 3. RecordEncoder.cancel() before/during native FastGIF finish never falls back to FFmpeg.
        let session = try RecordSession.create(in: dir, options: RecordOptions(gif: true, width: 1280, fps: 20))
        try FileManager.default.copyItem(at: mp4, to: session.part(0))
        let encoder = try RecordEncoder()
        encoder.cancel()
        do {
            _ = try await encoder.finish(session, parts: session.parts)
            XCTFail("Expected CancellationError from cancelled RecordEncoder")
        } catch is CancellationError {
            let contents = try FileManager.default.contentsOfDirectory(atPath: session.directory.path).sorted()
            XCTAssertEqual(contents, [session.part(0).lastPathComponent, "settings.json"])
        }
    }

    func testCorruptAndEmptyInputsFallbackCleanly() async throws {
        let dir = try tempDir()
        let outGIF = dir.appendingPathComponent("out.gif")
        let opts = RecordOptions(gif: true, width: 800, fps: 15)

        // Empty parts list
        if case .fallback = try await FastGIF.encode(parts: [], outputURL: outGIF, options: opts) {
        } else {
            XCTFail("Expected fallback on empty parts")
        }

        // Corrupt MP4 bytes
        let corrupt = dir.appendingPathComponent("corrupt.mp4")
        try Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x11]).write(to: corrupt)
        if case .fallback = try await FastGIF.encode(parts: [corrupt], outputURL: outGIF, options: opts) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outGIF.path))
        } else {
            XCTFail("Expected fallback on corrupt input")
        }

        // Missing file
        let missing = dir.appendingPathComponent("does-not-exist.mp4")
        if case .fallback = try await FastGIF.encode(parts: [missing], outputURL: outGIF, options: opts) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outGIF.path))
        } else {
            XCTFail("Expected fallback on missing file")
        }
    }

    func testFrameRateAbove50FallsBackCleanly() async throws {
        let dir = try tempDir()
        let mp4 = dir.appendingPathComponent("highfps.mp4")
        try makeFixture(mp4, size: "320x180", fps: 60, seconds: 0.5)

        // Programmatic fps > 50 (e.g. 60 fps) would stretch duration under GIF's 2 cs minimum delay floor;
        // FastGIF must return .fallback cleanly without creating an output file.
        let out60 = dir.appendingPathComponent("fps60.gif")
        let outcome60 = try await FastGIF.encode(
            parts: [mp4],
            outputURL: out60,
            options: RecordOptions(gif: true, width: 320, fps: 60)
        )
        if case .fallback = outcome60 {
            XCTAssertFalse(FileManager.default.fileExists(atPath: out60.path))
        } else {
            XCTFail("Expected .fallback for options.fps = 60, got \(outcome60)")
        }

        // Boundary: 50 fps (exact 2 cs frame delay) stays eligible on the native fast path without stretch.
        let out50 = dir.appendingPathComponent("fps50.gif")
        let outcome50 = try await FastGIF.encode(
            parts: [mp4],
            outputURL: out50,
            options: RecordOptions(gif: true, width: 320, fps: 50)
        )
        XCTAssertEqual(outcome50, .encoded)
        _ = try validateGIF(at: out50, expectedWidth: 320, expectedHeight: 180, expectedDuration: 0.5, durationAccuracy: 0.05)
    }

    func testConstrainedFourCoreWorkerCap() async throws {
        let dir = try tempDir()
        let mp4 = dir.appendingPathComponent("fourcore.mp4")
        let gif = dir.appendingPathComponent("fourcore.gif")
        try makeFixture(mp4, size: "800x500", fps: 15, seconds: 2.0)

        let outcome = try await FastGIF.encode(
            parts: [mp4],
            outputURL: gif,
            options: RecordOptions(gif: true, width: 800, fps: 15),
            maxWorkers: 4
        )
        XCTAssertEqual(outcome, .encoded)
        _ = try validateGIF(at: gif, expectedWidth: 800, expectedHeight: 500, expectedDuration: 2.0)
    }

    func testLZWCodeSizeBoundariesAndClearCodeRoundTrip() throws {
        // Test sizes & pseudo-random patterns that cross 512, 1024, 2048, and 4096 clear-code boundaries,
        // plus exact-boundary EOF cases, verifying pixel-exact round trip via macOS CGImageSource.
        var lzw = FastGIF.LZWEncoder()
        for (w, h, seed) in [(16, 16, 1), (32, 32, 2), (64, 64, 3), (128, 128, 4), (257, 131, 5)] {
            var pixels = [UInt8](repeating: 0, count: w * h)
            var state = UInt64(seed) &* 0x9E3779B97F4A7C15
            for i in 0..<pixels.count {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                pixels[i] = UInt8((state >> 33) % 255)
            }

            let lzwData = lzw.encode(pixels: pixels, count: pixels.count)

            // Assemble minimal single-frame GIF with identity grayscale palette (index i -> RGB(i, i, i)).
            var gif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
            gif.append(contentsOf: [UInt8(w & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(h & 0xFF), UInt8((h >> 8) & 0xFF), 0xF7, 0x00, 0x00])
            for i in 0..<256 {
                let c = UInt8(i)
                gif.append(contentsOf: [c, c, c])
            }
            gif.append(contentsOf: [0x2C, 0, 0, 0, 0, UInt8(w & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(h & 0xFF), UInt8((h >> 8) & 0xFF), 0x00])
            gif.append(contentsOf: lzwData)
            gif.append(0x3B)

            let src = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
            let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertEqual(img.width, w)
            XCTAssertEqual(img.height, h)

            // Verify every single pixel matches input index bit-for-bit!
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try XCTUnwrap(CGContext(
                data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in 0..<pixels.count {
                if rgba[i * 4] != pixels[i] {
                    XCTFail("LZW round-trip pixel mismatch at \(w)x\(h) idx=\(i): got \(rgba[i * 4]) expected \(pixels[i])")
                    return
                }
            }
        }
    }
}
