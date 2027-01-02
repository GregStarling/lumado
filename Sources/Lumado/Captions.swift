import AVKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

enum LocalCaptions {
  static func generate(_ file: URL) async throws -> [Caption] {
    guard #available(macOS 26, *) else {
      throw Problem("Automatic captions need macOS 26. You can type captions below.")
    }
    let asset = AVURLAsset(url: file)
    guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
      throw Problem("No audio track. Type captions below or record with audio.")
    }
    guard SpeechTranscriber.isAvailable,
      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current),
      await SpeechTranscriber.installedLocales.contains(locale)
    else {
      throw Problem("No installed speech model for this language. You can type captions below.")
    }
    let module = SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [],
      attributeOptions: [.audioTimeRange])
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    let audio = temp.appendingPathComponent("audio.m4a")
    guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
    else {
      throw Problem("Unable to read movie audio.")
    }
    try await exporter.export(to: audio, as: .m4a)
    try Task.checkCancellation()
    let analyzer = SpeechAnalyzer(modules: [module])
    let recording = try AVAudioFile(forReading: audio)
    let duration = try await asset.load(.duration).seconds
    let collector = Task {
      var result = [Caption]()
      var words = ""
      var start = 0.0
      var end = 0.0
      func flush() {
        let phrase = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if !phrase.isEmpty && end > start {
          result.append(Caption(start: start, end: end, text: phrase))
        }
        words = ""
      }
      for try await segment in module.results {
        let text = segment.text
        for part in text.runs {
          let range = part.audioTimeRange ?? segment.range
          let word = String(text[part.range].characters).replacingOccurrences(of: "\n", with: " ")
          let a = max(0, range.start.seconds)
          let b = min(duration, range.end.seconds)
          if a >= end && (a - end > 0.55 || b - start > 3.6 || words.count + word.count > 56) {
            flush()
          }
          if words.isEmpty { start = max(result.last?.end ?? 0, a) }
          words += word
          end = max(end, b)
        }
      }
      flush()
      return result
    }
    do {
      try await withTaskCancellationHandler {
        if let end = try await analyzer.analyzeSequence(from: recording) {
          try await analyzer.finalizeAndFinish(through: end)
        } else {
          await analyzer.cancelAndFinishNow()
        }
      } onCancel: {
        Task { await analyzer.cancelAndFinishNow() }
      }
      try Task.checkCancellation()
      let cues = try await collector.value
      guard !cues.isEmpty else { throw Problem("No words detected. You can type captions below.") }
      return cues
    } catch {
      collector.cancel()
      await analyzer.cancelAndFinishNow()
      throw error
    }
  }
}

enum CaptionExporter {
  enum Mode: Equatable, Sendable {
    case softSubtitles
    case burnIn
  }

  enum Outcome: Equatable, Sendable {
    case softSubtitles
    case burnedIn
  }

  private final class ProcessGate: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func start(_ process: Process) throws {
      try lock.withLock {
        if cancelled { throw CancellationError() }
        try process.run()
        self.process = process
      }
    }

    func finish() throws {
      try lock.withLock {
        self.process = nil
        if cancelled { throw CancellationError() }
      }
    }

    func cancel() {
      lock.withLock {
        cancelled = true
        if let process, process.isRunning { process.terminate() }
      }
    }
  }

  /// Muxes timed SRT captions as a native MP4 `tx3g` (`mov_text`) subtitle track
  /// with lossless `-c:v copy -c:a copy`, avoiding full video decode + H.264 re-encode.
  /// Transparently falls back to `MovieRenderer.export` burn-in if FFmpeg is missing
  /// or if stream-copy muxing is unsupported for the source container/codec.
  @discardableResult
  static func export(
    _ file: URL,
    cues: [Caption],
    to output: URL,
    mode: Mode = .softSubtitles,
    ffmpeg: URL? = RecordEncoder.availableHelper
  ) async throws -> Outcome {
    guard !cues.isEmpty else { throw Problem("Add a caption first.") }
    guard !FileManager.default.fileExists(atPath: output.path) else {
      throw Problem("Destination file already exists.")
    }

    if mode == .softSubtitles, let helper = ffmpeg {
      do {
        if try await muxSoftSubtitles(file, cues: cues, to: output, ffmpeg: helper) {
          return .softSubtitles
        }
      } catch is CancellationError {
        try? FileManager.default.removeItem(at: output)
        throw CancellationError()
      } catch {
        // Any muxing error cleans up partial output and falls back cleanly to burn-in.
        try? FileManager.default.removeItem(at: output)
      }
    }

    try Task.checkCancellation()
    try await MovieRenderer(track: PointerTrack(), style: MovieStyle(), cues: cues).export(
      file, to: output)
    return .burnedIn
  }

  private static func muxSoftSubtitles(
    _ file: URL,
    cues: [Caption],
    to output: URL,
    ffmpeg: URL
  ) async throws -> Bool {
    try Task.checkCancellation()
    let workDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("lumado-sub-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: workDir) }

    let srtURL = workDir.appendingPathComponent("captions.srt")
    try Caption.subtitles(cues).write(to: srtURL, atomically: true, encoding: .utf8)

    let gate = ProcessGate()
    let exitCode: Int32 = try await withTaskCancellationHandler {
      try await Task.detached(priority: .userInitiated) {
        let task = Process()
        task.executableURL = ffmpeg
        task.currentDirectoryURL = workDir
        task.arguments = [
          "-nostdin", "-hide_banner", "-loglevel", "error", "-n",
          "-i", file.path,
          "-sub_charenc", "UTF-8", "-i", srtURL.path,
          "-map", "0:v:0", "-map", "0:a?", "-map", "1:0",
          "-c:v", "copy", "-c:a", "copy", "-c:s", "mov_text",
          "-metadata:s:s:0", "language=eng",
          "-disposition:s:0", "default",
          "-movflags", "+faststart",
          output.path,
        ]
        task.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        task.standardError = stderrPipe
        try gate.start(task)
        _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        try gate.finish()
        return task.terminationStatus
      }.value
    } onCancel: {
      gate.cancel()
    }

    try Task.checkCancellation()
    guard exitCode == 0 else {
      try? FileManager.default.removeItem(at: output)
      return false
    }

    guard await verifyMuxedOutput(at: output) else {
      try? FileManager.default.removeItem(at: output)
      return false
    }
    return true
  }

  private static func verifyMuxedOutput(at url: URL) async -> Bool {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int),
      size > 0
    else { return false }
    let asset = AVURLAsset(url: url)
    do {
      guard try await asset.load(.isPlayable) else { return false }
      let tracks = try await asset.load(.tracks)
      let hasVideo = tracks.contains { $0.mediaType == .video }
      let hasSubtitle = tracks.contains {
        $0.mediaType == .text || $0.mediaType == .subtitle || $0.mediaType == .closedCaption
      }
      return hasVideo && hasSubtitle
    } catch {
      return false
    }
  }
}

struct CaptionEditor: View {
  @ObservedObject var s: Studio
  let item: Capture
  @State private var text = ""
  @State private var burnIn = false
  @State private var errorText: String?
  @State private var task: Task<Void, Never>?
  @State private var status = ""
  @State private var duration = 0.0
  @State private var player: AVPlayer?
  private var file: URL { s.library.original(item) }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Captions").font(.system(size: 22, weight: .semibold, design: .rounded))
        Spacer()
        Text(String(format: "%.2f seconds", duration)).monospacedDigit().foregroundStyle(Color.secondaryInk)
      }
      VideoPlayer(player: player).frame(height: 220)
      HStack {
        Button("Transcribe on this Mac") { transcribe() }
          .actionStyle(primary: text.isEmpty)
          .disabled(task != nil || duration == 0 || !text.isEmpty)
        Button("Open SRT…") { loadSubtitles() }.buttonStyle(QuietAction()).disabled(
          task != nil || duration == 0 || !text.isEmpty)
      }
      Text("Enter one caption per line. Put the start and end times in seconds before the text.")
        .font(.callout).foregroundStyle(Color.secondaryInk)
      TextEditor(text: $text).font(.system(.body, design: .monospaced))
        .scrollContentBackground(.hidden).frame(height: 100).padding(7)
        .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .topLeading) {
          if text.isEmpty {
            Text("0.5 2.0 Open the record menu.")
              .font(.system(.body, design: .monospaced)).foregroundStyle(Color.secondaryInk)
              .padding(.vertical, 7).padding(.horizontal, 12)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }
        .accessibilityLabel("Timed captions").disabled(task != nil)
      if let errorText {
        Text(errorText).foregroundStyle(Color.reviewInk).fixedSize(horizontal: false, vertical: true)
      }
      Toggle("Burn captions into video", isOn: $burnIn)
        .font(.callout)
        .disabled(task != nil)
      HStack {
        Button(task == nil ? "Close" : "Cancel") {
          if let task { task.cancel() } else { s.captioning = nil }
        }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
        Spacer()
        if task != nil {
          ProgressView().controlSize(.small)
          Text(status)
        } else {
          Button("Save subtitles…") { saveSubtitles() }.buttonStyle(QuietAction()).disabled(text.isEmpty)
          Button("Save captioned copy") { render() }
            .actionStyle(primary: !text.isEmpty).disabled(text.isEmpty)
        }
      }
    }.padding(20).frame(width: 610).lumadoStage()
      .task {
        do {
          duration = try await AVURLAsset(url: file).load(.duration).seconds
          player = AVPlayer(url: file)
          if s.autoTranscribe {
            s.autoTranscribe = false
            transcribe()
          }
        } catch { errorText = error.localizedDescription }
      }.onDisappear {
        player?.pause()
        task?.cancel()
        s.autoTranscribe = false
      }
      .interactiveDismissDisabled(task != nil)
  }

  func transcribe() {
    player?.pause()
    errorText = nil
    status = "Listening locally…"
    task = Task {
      defer { task = nil }
      do {
        let cues = try await LocalCaptions.generate(file)
        try Task.checkCancellation()
        text = cues.map(\.line).joined(separator: "\n")
      } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
  }

  func loadSubtitles() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000
      else {
        throw Problem("Select a subtitle file under 2 MB.")
      }
      let source = try String(contentsOf: url, encoding: .utf8)
      text = try Caption.readSubtitles(source, duration: duration).map(\.line).joined(
        separator: "\n")
      errorText = nil
    } catch { errorText = error.localizedDescription }
  }

  func saveSubtitles() {
    do {
      let cues = try Caption.parse(text, duration: duration)
      let panel = NSSavePanel()
      panel.nameFieldStringValue = "Captions.srt"
      guard panel.runModal() == .OK, let url = panel.url else { return }
      try Caption.subtitles(cues).write(to: url, atomically: true, encoding: .utf8)
      errorText = nil
    } catch { errorText = error.localizedDescription }
  }

  func render() {
    player?.pause()
    errorText = nil
    status = "Adding captions…"
    task = Task {
      defer { task = nil }
      do {
        let cues = try Caption.parse(text, duration: duration)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
          at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let output = temp.appendingPathComponent("Captioned recording.mp4")
        try await CaptionExporter.export(
          file, cues: cues, to: output,
          mode: burnIn ? .burnIn : .softSubtitles)
        try Task.checkCancellation()
        let old = s.selected
        s.ingest(output)
        if old != s.selected {
          s.captioning = nil
        } else {
          errorText = s.failure ?? "Couldn’t save the copy."
        }
      } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
  }
}
