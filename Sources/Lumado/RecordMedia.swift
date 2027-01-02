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

    func cancel() {
        lock.withLock {
            cancelled = true
            if let child, child.isRunning { child.terminate() }
        }
    }

    private func run(_ arguments: [String], in directory: URL) throws {
        let task = Process()
        task.executableURL = executable
        task.currentDirectoryURL = directory
        task.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-n",
                          "-filter_threads", "2", "-filter_complex_threads", "2", "-threads", "3"] + arguments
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
                // Fast-path: lossless AAC stream-copy for single-take 1-audio-track MP4s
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

    /// Re-encode from the selected start. No frames from before the cut are copied.
    func trim(_ file: URL, start: Double, end: Double, to output: URL) async throws {
        guard start >= 0, start.isFinite, end.isFinite, end > start else {
            throw RecordProblem("Choose an end time later than the start time.")
        }
        try await Task.detached(priority: .userInitiated) { [self] in
            let arguments = ["-ss", String(start), "-i", file.path, "-t", String(end - start),
                             "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                             "-preset", "veryfast", "-threads", "4", "-c:a", "aac", "-map_metadata", "-1",
                             "-map_chapters", "-1", "-movflags", "+faststart", output.path]
            try run(arguments, in: output.deletingLastPathComponent())
        }.value
    }
}
