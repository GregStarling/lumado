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

struct CaptionEditor: View {
  @ObservedObject var s: Studio
  let item: Capture
  @State private var text = ""
  @State private var errorText: String?
  @State private var task: Task<Void, Never>?
  @State private var status = ""
  @State private var duration = 0.0
  @State private var player: AVPlayer?
  private var file: URL { s.library.original(item) }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Captions").font(.title2.bold())
        Spacer()
        Text(String(format: "%.2f seconds", duration)).monospacedDigit()
      }
      VideoPlayer(player: player).frame(height: 220)
      HStack {
        Button("Transcribe on this Mac") { transcribe() }
          .disabled(task != nil || duration == 0 || !text.isEmpty)
        Button("Open SRT…") { loadSubtitles() }.disabled(
          task != nil || duration == 0 || !text.isEmpty)
        Text("Local speech requires macOS 26.").font(.caption).foregroundStyle(.secondary)
      }
      Text("One line per caption. Enter start and end in seconds, then the words.").font(.callout)
      TextEditor(text: $text).font(.system(.body, design: .monospaced))
        .frame(height: 100).padding(4).background(
          .background, in: RoundedRectangle(cornerRadius: 6)
        )
        .accessibilityLabel("Timed captions").disabled(task != nil)
      Text(
        "Example   0.5  2.0  Open the record menu.     ·     Save subtitles to edit again later."
      ).font(.caption).foregroundStyle(.secondary)
      if let errorText {
        Text(errorText).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button(task == nil ? "Close" : "Cancel") {
          if let task { task.cancel() } else { s.captioning = nil }
        }.keyboardShortcut(.cancelAction)
        Spacer()
        if task != nil {
          ProgressView().controlSize(.small)
          Text(status)
        } else {
          Button("Save subtitles…") { saveSubtitles() }.disabled(text.isEmpty)
          Button("Save captioned copy") { render() }.disabled(text.isEmpty).buttonStyle(
            PrimaryAction())
        }
      }
    }.padding(20).frame(width: 610).tint(.glintAccent)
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
        try await MovieRenderer(track: PointerTrack(), style: MovieStyle(), cues: cues).export(
          file, to: output)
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
