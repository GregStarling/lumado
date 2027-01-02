import AVFoundation
import Foundation

struct RecordOptions: Codable {
    var gif = false
    var width = 800  // 0 preserves the capture size.
    var fps = 15
    var systemAudio = false
    var microphone = false
    var camera = false
    var countdown = true
    var clicks = true
    var cursor = true

    static let gifLimit: TimeInterval = 60

    /// Convert the selected area in AppKit screen points to ScreenCaptureKit display points.
    static func sourceRect(selection: CGRect, screen: CGRect) -> CGRect {
        let area = selection.standardized.intersection(screen)
        guard !area.isNull else { return .zero }
        return CGRect(x: area.minX - screen.minX, y: screen.maxY - area.maxY,
                      width: area.width, height: area.height)
    }

    /// Keep both axes even for 4:2:0 and within the H.264 encoder's 4K envelope.
    static func pixels(area: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        let factor = min(scale, 4096 / max(1, area.width), 4096 / max(1, area.height),
                         sqrt(4096 * 2304 / max(1, area.width * area.height)))
        return (max(2, Int(area.width * factor) / 2 * 2), max(2, Int(area.height * factor) / 2 * 2))
    }

    /// Capture dimensions for ScreenCaptureKit. GIF captures downscale in GPU hardware
    /// directly to the target width (when > 0) instead of recording full resolution and
    /// discarding pixels later in software FFmpeg.
    func capturePixels(area: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        let native = Self.pixels(area: area, scale: scale)
        guard gif, width > 0, native.width > width else { return native }
        let targetWidth = max(2, width / 2 * 2)
        let scaledHeight = Int((Double(native.height) * Double(targetWidth) / Double(native.width)).rounded())
        let targetHeight = max(2, scaledHeight / 2 * 2)
        return (targetWidth, targetHeight)
    }

    /// Capture frame interval for ScreenCaptureKit. GIF captures directly at target FPS.
    var captureFrameInterval: CMTime {
        let rate = gif ? max(1, fps) : 30
        return CMTime(value: 1, timescale: CMTimeScale(rate))
    }
}

struct RecordProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct RecordSession {
    let directory: URL
    let options: RecordOptions

    static func create(in root: URL, options: RecordOptions) throws -> Self {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(options).write(to: folder.appendingPathComponent("settings.json"), options: .atomic)
        return Self(directory: folder, options: options)
    }

    static func pending(in root: URL) -> [Self] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        return folders.compactMap { folder -> Self? in
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let data = try? Data(contentsOf: folder.appendingPathComponent("settings.json")),
                  let options = try? JSONDecoder().decode(RecordOptions.self, from: data) else { return nil }
            return Self(directory: folder, options: options)
        }
    }

    func part(_ number: Int) -> URL {
        directory.appendingPathComponent(String(format: "part-%08d.mp4", number))
    }

    var parts: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.range(of: #"^part-[0-9]{8}\.mp4$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// An interrupted writer can leave no index, audio alone, or even a valid
    /// index referencing media beyond EOF. isPlayable accepts the latter two.
    func readableParts() async -> [URL] {
        var playable: [URL] = []
        for file in parts {
            if Task.isCancelled { break }
            let asset = AVURLAsset(url: file)
            do {
                guard try await asset.load(.isPlayable), try await asset.load(.duration).seconds > 0,
                      let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
                let tracks = try await asset.load(.tracks).filter { $0.mediaType == .video || $0.mediaType == .audio }
                guard tracks.contains(where: { $0.mediaType == .video }),
                      tracks.allSatisfy({ track in
                          guard let last = track.makeSampleCursorAtLastSampleInDecodeOrder() else { return false }
                          let range = last.currentSampleStorageRange
                          return range.offset >= 0 && range.length > 0 && range.offset <= Int64(size) - range.length
                      }) else { continue }
                playable.append(file)
            } catch {
                continue
            }
        }
        return playable
    }

    func discard() throws {
        try FileManager.default.removeItem(at: directory)
    }
}

/// Each encoder owns exactly one child at a time. Work runs off the UI thread.
/// Cancellation between stages is sticky so closing a window can't start another process.
final class RecordEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    private let executable: URL

    static var availableHelper: URL? {
        let bundle = Bundle.main.bundleURL
        var choices = [bundle.appendingPathComponent("Contents/Helpers/ffmpeg")]
        if bundle.pathExtension != "app" {
            choices += [URL(fileURLWithPath: ".build/record-tools/ffmpeg"),
                        URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"),
                        URL(fileURLWithPath: "/usr/local/bin/ffmpeg")]
        }
        return choices.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    init(executable: URL? = availableHelper) throws {
        guard let executable else {
            throw RecordProblem("Missing FFmpeg helper. Reinstall the complete Lumado app to record or convert video.")
        }
        self.executable = executable
    }

    var runningProcessID: Int32? {
        lock.withLock {
            guard let child, child.isRunning else { return nil }
            return child.processIdentifier
        }
    }

    var isRunning: Bool { runningProcessID != nil }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let child, child.isRunning { child.terminate() }
        }
    }

    static var exportThreads: Int {
        min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
    }

    private static var trimThreadCount: Int {
        max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
    }

    private func run(_ arguments: [String], in directory: URL, threads: Int = exportThreads) throws {
        let task = Process()
        task.executableURL = executable
        task.currentDirectoryURL = directory
        let filterThreads = String(max(2, min(threads, Self.exportThreads)))
        var base = ["-nostdin", "-hide_banner", "-loglevel", "error", "-n",
                    "-filter_threads", filterThreads, "-filter_complex_threads", filterThreads]
        if threads > 0 { base += ["-threads", String(threads)] }
        task.arguments = base + arguments
        task.standardOutput = FileHandle.nullDevice
        let diagnostic = Pipe()
        task.standardError = diagnostic
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try task.run()
            child = task
        }
        let details = diagnostic.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        try lock.withLock {
            child = nil
            if cancelled { throw CancellationError() }
        }
        guard task.terminationStatus == 0 else {
            let reason = String(decoding: details.prefix(512), as: UTF8.self)
            throw RecordProblem("Couldn’t finish the recording. Check disk space and try again. \(reason)")
        }
    }

    /// The concat demuxer matches streams by position. A silent first part can
    /// hide every later audio track, even though FFmpeg reports success.
    private struct TrackLayout: Equatable {
        let type: AVMediaType
        let codec: FourCharCode
        let timeScale: CMTimeScale
        var dimensions: CGSize?
        var rate: Double?
        var channels: UInt32?
    }

    struct PartValidation: Equatable {
        let audioCount: Int
        let canCopyAudio: Bool
    }

    /// Check whether a single-take 1-audio-track MP4 can safely stream-copy its
    /// AAC audio track without resampling or re-encoding.
    private static func isAudioCopySafe(video: AVAssetTrack, audio: AVAssetTrack) async throws -> Bool {
        let (audioFormats, audioRange, audioSegments) = try await audio.load(
            .formatDescriptions, .timeRange, .segments)
        let (videoRange, videoSegments) = try await video.load(.timeRange, .segments)

        guard let audioFormat = audioFormats.first,
              CMFormatDescriptionGetMediaSubType(audioFormat) == kAudioFormatMPEG4AAC
        else { return false }

        // Reject empty edit segments (e.g. late-start microphone gap) or multi-segment edits.
        guard audioSegments.count == 1, videoSegments.count == 1,
              let audioSeg = audioSegments.first, !audioSeg.isEmpty,
              let videoSeg = videoSegments.first, !videoSeg.isEmpty
        else { return false }

        // Verify 1:1 playback rate (no rate-scaled edit list) and near-zero target start.
        let audioSrcDur = audioSeg.timeMapping.source.duration
        let audioTgtDur = audioSeg.timeMapping.target.duration
        let videoSrcDur = videoSeg.timeMapping.source.duration
        let videoTgtDur = videoSeg.timeMapping.target.duration
        let audioTgtStart = audioSeg.timeMapping.target.start
        let videoTgtStart = videoSeg.timeMapping.target.start
        let audioSrcStart = audioSeg.timeMapping.source.start
        let videoSrcStart = videoSeg.timeMapping.source.start
        guard audioSrcDur.isNumeric, audioTgtDur.isNumeric,
              videoSrcDur.isNumeric, videoTgtDur.isNumeric,
              audioTgtStart.isNumeric, videoTgtStart.isNumeric,
              audioSrcStart.isNumeric, videoSrcStart.isNumeric,
              abs(audioSrcDur.seconds - audioTgtDur.seconds) <= 0.005,
              abs(videoSrcDur.seconds - videoTgtDur.seconds) <= 0.005,
              abs(audioTgtStart.seconds) <= 0.025,
              abs(videoTgtStart.seconds) <= 0.025,
              abs(audioTgtStart.seconds - videoTgtStart.seconds) <= 0.025
        else { return false }

        // Verify aligned track start and matching duration.
        guard videoRange.start.isNumeric, videoRange.duration.isNumeric,
              audioRange.start.isNumeric, audioRange.duration.isNumeric
        else { return false }
        let videoStart = videoRange.start.seconds
        let audioStart = audioRange.start.seconds
        let videoDur = videoRange.duration.seconds
        let audioDur = audioRange.duration.seconds
        guard videoDur > 0, audioDur > 0,
              abs(audioStart - videoStart) <= 0.025,
              abs(audioStart) <= 0.025,
              abs(videoStart) <= 0.025,
              abs(audioDur - videoDur) <= 0.05
        else { return false }

        // Verify first-sample PTS alignment via sample cursors. Allow standard AAC
        // encoder priming (1024 FFmpeg / 2112 CoreAudio samples <= 60 ms) in audio
        // source edit start, and B-frame reorder offset matched by video source edit start.
        guard let videoFirst = video.makeSampleCursorAtFirstSampleInDecodeOrder()?.presentationTimeStamp,
              let audioFirst = audio.makeSampleCursorAtFirstSampleInDecodeOrder()?.presentationTimeStamp,
              videoFirst.isNumeric, audioFirst.isNumeric
        else { return false }
        let videoFirstSec = videoFirst.seconds
        let audioFirstSec = audioFirst.seconds
        guard abs(audioFirstSec) <= 0.025,
              audioSrcStart.seconds >= audioFirstSec - 0.005,
              audioSrcStart.seconds - audioFirstSec <= 0.06,
              abs(videoFirstSec - videoSrcStart.seconds) <= 0.025
        else { return false }

        return true
    }

    func validateParts(_ parts: [URL], options: RecordOptions) async throws -> PartValidation {
        let incompatible = RecordProblem("Recording parts have different audio or video formats. " +
            "Your originals are safe. Choose Open folder to recover them separately.")
        var expected: [TrackLayout]?
        var singleTakeTracks: (video: AVAssetTrack, audio: AVAssetTrack)?
        for file in parts {
            try Task.checkCancellation()
            let tracks = try await AVURLAsset(url: file).load(.tracks)
            var layout = [TrackLayout]()
            var firstVideo: AVAssetTrack?
            var firstAudio: AVAssetTrack?
            for track in tracks {
                let (formats, scale) = try await track.load(.formatDescriptions, .naturalTimeScale)
                guard let format = formats.first else { throw incompatible }
                var item = TrackLayout(type: track.mediaType, codec: format.mediaSubType.rawValue, timeScale: scale)
                if track.mediaType == .video {
                    item.dimensions = try await track.load(.naturalSize)
                    if firstVideo == nil { firstVideo = track }
                } else if track.mediaType == .audio {
                    guard let audio = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
                        throw incompatible
                    }
                    item.rate = audio.mSampleRate
                    item.channels = audio.mChannelsPerFrame
                    if firstAudio == nil { firstAudio = track }
                }
                layout.append(item)
            }
            if let expected, expected != layout { throw incompatible }
            expected = layout
            if parts.count == 1, let firstVideo, let firstAudio {
                singleTakeTracks = (firstVideo, firstAudio)
            }
        }
        guard let expected, expected.filter({ $0.type == .video }).count == 1 else { throw incompatible }
        let count = expected.filter { $0.type == .audio }.count
        let inputs = options.gif ? 0 : [options.systemAudio, options.microphone].filter { $0 }.count
        // A recording with both inputs may already have one mixed track.
        guard count <= inputs, count > 0 || inputs == 0 else {
            throw RecordProblem("The saved audio tracks don’t match your recording settings. " +
                "Your originals are safe. Choose Open folder to inspect them.")
        }
        let canCopyAudio: Bool
        if !options.gif, parts.count == 1, count == 1, let tracks = singleTakeTracks {
            canCopyAudio = (try? await Self.isAudioCopySafe(video: tracks.video, audio: tracks.audio)) ?? false
        } else {
            canCopyAudio = false
        }
        return PartValidation(audioCount: count, canCopyAudio: canCopyAudio)
    }

    func finish(_ session: RecordSession, parts: [URL]) async throws -> URL {
        guard !parts.isEmpty, parts.allSatisfy(session.parts.contains) else {
            throw RecordProblem("No finished video segments were found. Keep the recording folder for manual recovery.")
        }
        let validation = try await validateParts(parts, options: session.options)
        let audioCount = validation.audioCount
        let canCopyAudio = validation.canCopyAudio
        let directory = session.directory
        let options = session.options
        return try await Task.detached(priority: .userInitiated) { [self] in
            let id = UUID().uuidString
            let output = directory.appendingPathComponent(id + (options.gif ? ".gif" : ".mp4"))
            do {
                // Fast-path 1: Native VideoToolbox parallel GIF89a encoder.
                if options.gif {
                    if isCancelled || Task.isCancelled { throw CancellationError() }
                    let outcome = try await FastGIF.encode(
                        parts: parts,
                        outputURL: output,
                        options: options,
                        maxDuration: RecordOptions.gifLimit,
                        isCancelled: { [self] in self.isCancelled || Task.isCancelled }
                    )
                    if outcome == .encoded {
                        return output
                    }
                    if isCancelled || Task.isCancelled { throw CancellationError() }
                }

                // Fast-path 2: Lossless AAC stream-copy for single-take 1-audio-track MP4s
                // whose tracks are aligned and already AAC. Falls back cleanly on any error.
                if !options.gif && canCopyAudio {
                    do {
                        try run(["-i", parts[0].path, "-xerror", "-abort_on", "empty_output_stream",
                                 "-map", "0:v:0", "-map", "0:a:0",
                                 "-c:v", "copy", "-c:a", "copy",
                                 "-map_metadata", "-1", "-movflags", "+faststart", output.path],
                                in: directory)
                        return output
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Clear any partial output before fallback because run() passes -n.
                        try? FileManager.default.removeItem(at: output)
                    }
                }

                let paths = parts.map { "file '\($0.lastPathComponent)'\n" }.joined()
                let list = directory.appendingPathComponent(id + ".txt")
                try paths.write(to: list, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: list) }
                // All parts of a take share codec parameters. Keep native MP4 H.264
                // packets instead of needlessly round-tripping through Annex B.
                let source = ["-f", "concat", "-safe", "1", "-auto_convert", "0", "-i", list.path]
                if options.gif {
                    let palette = directory.appendingPathComponent(id + ".png")
                    defer { try? FileManager.default.removeItem(at: palette) }
                    let width = options.width == 0 ? "iw" : "min(iw\\,\(options.width))"
                    let filter = "fps=\(options.fps),scale=\(width):-2:flags=lanczos"
                    // Two independent passes bound memory on long recordings.
                    try run(source + ["-an", "-vf", filter + ",palettegen=reserve_transparent=1",
                                      "-frames:v", "1", "-update", "1", palette.path], in: directory)
                    try run(source + ["-i", palette.path, "-an", "-filter_complex",
                                      "[0:v]\(filter)[frames];[frames][1:v]paletteuse=dither=bayer",
                                      "-loop", "0", "-t", String(RecordOptions.gifLimit), output.path], in: directory)
                } else {
                    // amix pairs samples by index. Honor each track's packet timestamps first,
                    // including late microphone starts and gaps at pause/resume boundaries.
                    let align = "aresample=async=1:first_pts=0:min_hard_comp=0.005"
                    var audio = ["-an"]
                    if audioCount > 1 {
                        let mix = "[0:a:0]\(align)[a];[0:a:1]\(align)[b];[a][b]amix=inputs=2:duration=longest[mix]"
                        audio = ["-filter_complex", mix, "-map", "[mix]"]
                    } else if audioCount == 1 {
                        audio = ["-map", "0:a:0", "-af", align]
                    }
                    if audioCount > 0 { audio += ["-c:a", "aac", "-b:a", "192k"] }
                    try run(source + ["-xerror", "-abort_on", "empty_output_stream", "-map", "0:v:0", "-c:v", "copy"] + audio +
                            ["-map_metadata", "-1", "-movflags", "+faststart", output.path], in: directory)
                }
                return output
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
        }.value
    }

    enum TrimStrategy: Equatable, Sendable {
        case smartCutStreamCopy
        case smartCutSplice
        case fullReencode
    }

    private struct SmartCutPlan: Sendable {
        let effectiveStart: Double
        let effectiveEnd: Double
        let keyframeTime: Double
        let isExactKeyframe: Bool
        let hasAudio: Bool
        let hasBFrames: Bool
        let profile: String
        let level: String?
        let timeScale: CMTimeScale
        let fps: Double
        let fpsRational: String
        let sar: String?

        var headDuration: Double { isExactKeyframe ? 0 : (keyframeTime - effectiveStart) }
        var tailDuration: Double { effectiveEnd - keyframeTime }
        var expectedDuration: Double { effectiveEnd - effectiveStart }
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        String(format: "%.6f", max(0, seconds))
    }

    private func checkCancelled() throws {
        try Task.checkCancellation()
        try lock.withLock {
            if cancelled { throw CancellationError() }
        }
    }

    /// Probe the source file natively via AVFoundation (no external ffprobe required)
    /// to determine whether a privacy-safe Smart-Cut is eligible.
    private static func planSmartCut(for file: URL, start: Double, end: Double) async -> SmartCutPlan? {
        let asset = AVURLAsset(url: file)
        do {
            guard try await asset.load(.isPlayable) else { return nil }
            let assetDuration = try await asset.load(.duration).seconds
            guard assetDuration.isFinite, assetDuration > start else { return nil }
            let effectiveEnd = min(end, assetDuration)
            guard effectiveEnd > start else { return nil }

            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard videoTracks.count == 1, audioTracks.count <= 1 else { return nil }
            let videoTrack = videoTracks[0]
            guard try await videoTrack.load(.canProvideSampleCursors) else { return nil }

            let (formats, timeScale, nominalFPS, transform, segments) = try await videoTrack.load(
                .formatDescriptions, .naturalTimeScale, .nominalFrameRate, .preferredTransform, .segments
            )
            guard transform.isIdentity, timeScale > 0 else { return nil }
            let fps = Double(nominalFPS)
            guard fps.isFinite, fps >= 1.0, fps <= 240.0 else { return nil }

            let activeSegments = segments.filter { !$0.isEmpty }
            guard activeSegments.count == 1, let segment = activeSegments.first else { return nil }
            let srcDur = segment.timeMapping.source.duration.seconds
            let tgtDur = segment.timeMapping.target.duration.seconds
            guard abs(srcDur - tgtDur) < 0.01 else { return nil }

            guard formats.count == 1, let desc = formats.first,
                  CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_H264 else {
                return nil
            }
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            guard dims.width > 0, dims.height > 0, dims.width % 2 == 0, dims.height % 2 == 0 else {
                return nil
            }

            guard let atoms = CMFormatDescriptionGetExtension(
                desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
            ) as? [String: Any],
            let avcC = atoms["avcC"] as? Data, avcC.count >= 4, avcC[0] == 1 else {
                return nil
            }
            let profile: String
            switch avcC[1] {
            case 66: profile = "baseline"
            case 77: profile = "main"
            case 100: profile = "high"
            default: return nil  // High10/High422/High444 etc. -> fallback to full re-encode
            }
            let levelNum = Int(avcC[3])
            let level: String? = (10...62).contains(levelNum) ? "\(levelNum / 10).\(levelNum % 10)" : nil

            var sar: String?
            if let par = CMFormatDescriptionGetExtension(
                desc, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio
            ) as? [String: Any],
               let h = par[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? Int,
               let v = par[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? Int,
               h > 0, v > 0, h != v {
                sar = "\(h)/\(v)"
            }

            let sourceRange = segment.timeMapping.source
            let targetRange = segment.timeMapping.target
            func movieTime(_ samplePTS: CMTime) -> Double {
                CMTimeMapTimeFromRangeToRange(samplePTS, fromRange: sourceRange, toRange: targetRange).seconds
            }

            let startMovie = CMTime(seconds: start, preferredTimescale: timeScale)
            let startSource = CMTimeMapTimeFromRangeToRange(startMovie, fromRange: targetRange, toRange: sourceRange)
            guard let cursor = videoTrack.makeSampleCursor(presentationTimeStamp: startSource) else { return nil }

            // Step back slightly in decode order so B-frame reordering never skips a keyframe at `start`.
            for _ in 0..<4 where movieTime(cursor.presentationTimeStamp) > start + 0.0005 {
                if cursor.stepInDecodeOrder(byCount: -1) == 0 { break }
            }

            let nominalFrameDuration = 1.0 / fps
            var hasBFrames = false
            var sampleDuration: CMTime?
            var keyframeTime: Double?
            var scanned = 0
            let maxScanFrames = 600

            while scanned < maxScanFrames {
                let pts = cursor.presentationTimeStamp
                let dts = cursor.decodeTimeStamp
                let dur = cursor.currentSampleDuration
                let mPTS = movieTime(pts)
                if dts.isNumeric, abs(pts.seconds - dts.seconds) > 0.0005 {
                    hasBFrames = true
                }
                if dur.isNumeric, dur.value > 0, dur.timescale > 0 {
                    let durSec = dur.seconds
                    if durSec < nominalFrameDuration * 0.70 || durSec > nominalFrameDuration * 1.35 {
                        return nil  // Variable frame rate -> safe full re-encode fallback
                    }
                    if sampleDuration == nil { sampleDuration = dur }
                }
                if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue, mPTS >= start - 0.001 {
                    keyframeTime = max(0, mPTS)
                    break
                }
                scanned += 1
                if cursor.stepInDecodeOrder(byCount: 1) == 0 { break }
            }

            guard let foundK = keyframeTime, foundK < effectiveEnd else { return nil }

            // Verify no Open-GOP leading B-frames decoded after K have PTS < K.
            for _ in 0..<16 {
                if cursor.stepInDecodeOrder(byCount: 1) == 0 { break }
                let pts = cursor.presentationTimeStamp
                let dts = cursor.decodeTimeStamp
                let dur = cursor.currentSampleDuration
                let mPTS = movieTime(pts)
                if mPTS < foundK - 0.0005 { return nil }  // Open GOP -> safe fallback
                if dts.isNumeric, abs(pts.seconds - dts.seconds) > 0.0005 { hasBFrames = true }
                if dur.isNumeric, dur.value > 0, dur.timescale > 0 {
                    let durSec = dur.seconds
                    if durSec < nominalFrameDuration * 0.70 || durSec > nominalFrameDuration * 1.35 {
                        return nil
                    }
                }
            }

            let tailDuration = effectiveEnd - foundK
            // Smart-Cut only pays off when there is a meaningful stream-copied tail (>= 2s).
            guard tailDuration >= 2.0 else { return nil }

            let isExactKeyframe = (foundK - start) <= max(0.002, nominalFrameDuration * 0.45)
            if !isExactKeyframe {
                let headDuration = foundK - start
                guard headDuration >= nominalFrameDuration * 0.45, headDuration <= 15.0 else { return nil }
            }

            let fpsRational: String
            if let dur = sampleDuration, dur.value > 0, dur.timescale > 0 {
                fpsRational = "\(dur.timescale)/\(dur.value)"
            } else {
                fpsRational = String(format: "%.6f", fps)
            }

            return SmartCutPlan(
                effectiveStart: isExactKeyframe ? foundK : start,
                effectiveEnd: effectiveEnd,
                keyframeTime: foundK,
                isExactKeyframe: isExactKeyframe,
                hasAudio: !audioTracks.isEmpty,
                hasBFrames: profile == "baseline" ? false : hasBFrames,
                profile: profile,
                level: level,
                timeScale: timeScale,
                fps: fps,
                fpsRational: fpsRational,
                sar: sar
            )
        } catch {
            return nil
        }
    }

    /// Strict native verification: confirms zero pre-cut frames (no elst pre-roll / no negative PTS),
    /// sync keyframe at packet 0, monotonic DTS, accurate duration, and clean AVAssetReader decode
    /// across the start and splice boundary.
    private static func verifyVideoTrackPrivacyAndTiming(
        at url: URL,
        expectedDuration: Double,
        fps: Double,
        requireAudio: Bool,
        spliceTime: Double?
    ) async -> Bool {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int), size > 0 else {
            return false
        }
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.load(.isPlayable) else { return false }
            let duration = try await asset.load(.duration).seconds
            let durationTolerance = max(0.20, 3.0 / max(1.0, fps))
            guard duration.isFinite, abs(duration - expectedDuration) <= durationTolerance else {
                return false
            }

            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard videoTracks.count == 1, let videoTrack = videoTracks.first,
                  try await videoTrack.load(.canProvideSampleCursors) else {
                return false
            }

            if requireAudio {
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                guard !audioTracks.isEmpty, let audioTrack = audioTracks.first else { return false }
                let audioRange = try await audioTrack.load(.timeRange)
                guard abs(audioRange.duration.seconds - expectedDuration) <= 0.40 else { return false }
            }

            let segments = try await videoTrack.load(.segments).filter { !$0.isEmpty }
            guard segments.count == 1, let seg = segments.first else { return false }
            let sourceStart = seg.timeMapping.source.start.seconds
            let targetStart = seg.timeMapping.target.start.seconds
            guard targetStart >= -0.002, targetStart <= 0.015 else { return false }

            guard let cursor = videoTrack.makeSampleCursorAtFirstSampleInDecodeOrder() else { return false }
            // Packet 0 MUST be a full sync keyframe displayed at t = 0 (no hidden pre-cut frames!).
            guard cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue else { return false }
            let firstPTS = cursor.presentationTimeStamp.seconds
            guard abs(firstPTS - sourceStart) <= 0.005 else { return false }

            // Scan initial samples covering start + splice window for negative movie PTS or DTS regression.
            var lastDTS = -Double.infinity
            let scanLimit = max(90, Int(((spliceTime ?? 0) + 1.0) * fps) + 15)
            for _ in 0..<scanLimit {
                let pts = cursor.presentationTimeStamp.seconds
                let dts = cursor.decodeTimeStamp.seconds
                if pts < sourceStart - 0.002 { return false }
                if dts.isFinite {
                    if dts < lastDTS - 0.0005 { return false }
                    lastDTS = dts
                }
                if cursor.stepInDecodeOrder(byCount: 1) == 0 { break }
            }

            // Smoke-decode frames spanning the splice boundary (or start) with Apple's AVAssetReader
            // to guarantee hardware/QuickTime compatibility across the H.264 stream transition.
            let reader = try AVAssetReader(asset: asset)
            let checkStart = max(0, (spliceTime ?? 0) - 0.12)
            let checkLength = min(duration - checkStart, 0.30)
            if checkLength > 0.01 {
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: checkStart, preferredTimescale: 600),
                    duration: CMTime(seconds: checkLength, preferredTimescale: 600)
                )
            }
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            guard reader.startReading() else { return false }
            var decodedFrames = 0
            while decodedFrames < 10, output.copyNextSampleBuffer() != nil {
                decodedFrames += 1
            }
            if reader.status == .failed || decodedFrames == 0 {
                reader.cancelReading()
                return false
            }
            reader.cancelReading()
            return true
        } catch {
            return false
        }
    }

    /// Execute Smart-Cut into a temporary work directory and atomically move into `output`
    /// only after passing strict privacy and decode verification.
    private func attemptSmartCut(_ file: URL, plan: SmartCutPlan, to output: URL) async throws -> TrimStrategy? {
        let parent = output.deletingLastPathComponent()
        let workDir = parent.appendingPathComponent(".lumado-trim-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: workDir) }

        let candidate = workDir.appendingPathComponent("candidate.mp4")
        let threads = Self.trimThreadCount
        let strategy: TrimStrategy

        if plan.isExactKeyframe {
            try checkCancelled()
            var args = [
                "-ss", Self.formatTimestamp(plan.keyframeTime), "-i", file.path,
                "-t", Self.formatTimestamp(plan.tailDuration),
                "-map", "0:v:0",
            ]
            if plan.hasAudio {
                args += ["-map", "0:a:0", "-c:a", "aac"]
            } else {
                args += ["-an"]
            }
            args += [
                "-c:v", "copy", "-map_metadata", "-1", "-map_chapters", "-1",
                "-movflags", "+faststart", candidate.path,
            ]
            try run(args, in: workDir, threads: threads)
            strategy = .smartCutStreamCopy
        } else {
            let head = workDir.appendingPathComponent("head.mp4")
            let tail = workDir.appendingPathComponent("tail.mp4")
            let list = workDir.appendingPathComponent("list.txt")

            // 1. Re-encode ONLY the short head segment [start, K) with matching H.264 parameters.
            try checkCancelled()
            var headArgs = [
                "-ss", Self.formatTimestamp(plan.effectiveStart), "-i", file.path,
                "-t", Self.formatTimestamp(plan.headDuration),
                "-an", "-map", "0:v:0",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "veryfast",
                "-threads", String(threads),
                "-profile:v", plan.profile,
            ]
            if let level = plan.level {
                headArgs += ["-level:v", level]
            }
            if !plan.hasBFrames {
                headArgs += ["-bf", "0"]
            }
            if let sar = plan.sar {
                headArgs += ["-vf", "setsar=\(sar)"]
            }
            headArgs += [
                "-r", plan.fpsRational,
                "-video_track_timescale", String(plan.timeScale),
                "-map_metadata", "-1", "-map_chapters", "-1",
                head.path,
            ]
            try run(headArgs, in: workDir, threads: threads)

            // 2. Stream-copy the long tail [K, end] starting strictly at keyframe K.
            try checkCancelled()
            let tailArgs = [
                "-ss", Self.formatTimestamp(plan.keyframeTime), "-i", file.path,
                "-t", Self.formatTimestamp(plan.tailDuration),
                "-an", "-map", "0:v:0",
                "-c:v", "copy",
                "-video_track_timescale", String(plan.timeScale),
                "-map_metadata", "-1", "-map_chapters", "-1",
                tail.path,
            ]
            try run(tailArgs, in: workDir, threads: threads)

            // Verify tail has zero pre-cut frames before splicing.
            try checkCancelled()
            guard await Self.verifyVideoTrackPrivacyAndTiming(
                at: tail, expectedDuration: plan.tailDuration, fps: plan.fps,
                requireAudio: false, spliceTime: nil
            ) else {
                return nil
            }

            // 3. Concatenate head + tail (default auto_convert=1 injects SPS/PPS cleanly across
            //    libx264 + VideoToolbox boundaries) and mux cleanly trimmed AAC audio.
            try checkCancelled()
            try "file 'head.mp4'\nfile 'tail.mp4'\n".write(to: list, atomically: true, encoding: .utf8)
            var concatArgs = ["-f", "concat", "-safe", "1", "-i", list.path]
            if plan.hasAudio {
                concatArgs += [
                    "-ss", Self.formatTimestamp(plan.effectiveStart),
                    "-t", Self.formatTimestamp(plan.expectedDuration),
                    "-i", file.path,
                    "-map", "0:v:0", "-map", "1:a:0",
                    "-c:v", "copy", "-c:a", "aac",
                ]
            } else {
                concatArgs += ["-map", "0:v:0", "-c:v", "copy", "-an"]
            }
            concatArgs += [
                "-map_metadata", "-1", "-map_chapters", "-1",
                "-movflags", "+faststart", candidate.path,
            ]
            try run(concatArgs, in: workDir, threads: threads)
            strategy = .smartCutSplice
        }

        // Strict post-splice privacy, timing, and decode verification.
        try checkCancelled()
        guard await Self.verifyVideoTrackPrivacyAndTiming(
            at: candidate,
            expectedDuration: plan.expectedDuration,
            fps: plan.fps,
            requireAudio: plan.hasAudio,
            spliceTime: plan.isExactKeyframe ? nil : plan.headDuration
        ) else {
            return nil
        }

        try FileManager.default.moveItem(at: candidate, to: output)
        return strategy
    }

    /// Privacy-safe trim: no frames from before the cut are ever copied.
    /// Uses Smart-Cut (re-encode only the partial head GOP + stream-copy from the first sync
    /// keyframe >= start) with strict post-splice verification and automatic full re-encode fallback.
    func trim(_ file: URL, start: Double, end: Double, to output: URL) async throws {
        _ = try await trimWithStrategy(file, start: start, end: end, to: output)
    }

    @discardableResult
    func trimWithStrategy(_ file: URL, start: Double, end: Double, to output: URL) async throws -> TrimStrategy {
        guard start >= 0, start.isFinite, end.isFinite, end > start else {
            throw RecordProblem("Choose an end time later than the start time.")
        }
        return try await Task.detached(priority: .userInitiated) { [self] in
            try checkCancelled()
            if let plan = await Self.planSmartCut(for: file, start: start, end: end) {
                do {
                    if let strategy = try await attemptSmartCut(file, plan: plan, to: output) {
                        return strategy
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Any Smart-Cut failure falls back transparently to unthrottled full re-encode.
                }
            }
            try checkCancelled()
            let threads = Self.trimThreadCount
            let arguments = ["-ss", String(start), "-i", file.path, "-t", String(end - start),
                             "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                             "-preset", "veryfast", "-threads", String(threads), "-c:a", "aac",
                             "-map_metadata", "-1", "-map_chapters", "-1", "-movflags", "+faststart",
                             output.path]
            try run(arguments, in: output.deletingLastPathComponent(), threads: threads)
            return .fullReencode
        }.value
    }
}
