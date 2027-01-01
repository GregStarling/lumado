import AppKit
import AVKit
import SwiftUI

@MainActor
final class RecordingController: NSObject, ObservableObject, NSWindowDelegate {
    enum Phase { case setup, preparing, recording, pausing, paused, exporting, recovery, trim }
    @Published var options = RecordOptions()
    @Published var style = MovieStyle()
    @Published var captions = false
    var onCaptions: () -> Void = {}
    private var tracks = [PointerTrack]()
    @Published var displayID: CGDirectDisplayID = CGMainDisplayID()
    @Published var regionMode = true
    @Published private(set) var phase: Phase = .setup
    @Published private(set) var showsSetup = false
    var onShowSetup: () -> Void = {}
    var onLeaveSetup: () -> Void = {}
    @Published private(set) var timerText = "00:00"
    @Published private(set) var status = ""
    @Published private(set) var errorText: String?
    @Published private(set) var recovering: [RecordSession] = []
    @Published private(set) var privacyPane: String?
    @Published var trimStart = 0.0
    @Published var trimEnd = 1.0
    @Published private(set) var duration = 1.0
    private(set) var player: AVPlayer?

    private let root: URL
    private let onSave: (URL) throws -> Void
    private var panel: NSPanel?
    private var selection: RecordSelectionWindow?
    private var session: RecordSession?
    private var segment: RecordSegment?
    private var camera: RecordCamera?
    private var encoder: RecordEncoder?
    private var job: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var deviceWatcher: Task<Void, Never>?
    private var area: CGRect = .zero
    private var originalFrame: CGRect = .zero
    private var originalScale: CGFloat = 1
    private var started: TimeInterval = 0
    private var elapsed: TimeInterval = 0
    private var source: URL?
    private var stopRequested = false
    private var warning: String?
    private var wasRecovering = false
    private var quitting = false

    init(directory: URL, onSave: @escaping (URL) throws -> Void) {
        root = directory.appendingPathComponent("in-progress", isDirectory: true)
        self.onSave = onSave
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(terminate),
            name: NSApplication.willTerminateNotification, object: nil)
    }

    var displays: [(id: CGDirectDisplayID, name: String)] {
        let screens = NSScreen.screens
        return screens.enumerated().compactMap { index, screen in
            guard let id = id(for: screen) else { return nil }
            let label = screens.count > 1 ? "\(screen.localizedName) (\(index + 1))" : screen.localizedName
            return (id, label)
        }
    }

    private func id(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private var display: NSScreen? { NSScreen.screens.first { id(for: $0) == displayID } }
    private var canClose: Bool { phase == .setup || phase == .recovery || phase == .trim }

    private func present(_ next: Phase) {
        let compact = [.preparing, .recording, .pausing, .paused, .exporting].contains(next)
        let previous = panel
        let previousFrame = previous?.frame
        let wasCompact = !canClose
        if next == .setup {
            previous?.orderOut(nil)
            panel = nil
            phase = .setup
            showsSetup = true
            onShowSetup()
            return
        }
        if showsSetup {
            showsSetup = false
            onLeaveSetup()
        }
        phase = next
        if previous != nil && compact && wasCompact {
            previous?.orderFrontRegardless()
            return
        }
        previous?.orderOut(nil)
        let style: NSWindow.StyleMask = compact ? [.nonactivatingPanel, .titled, .fullSizeContentView] : [.titled, .closable]
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 180),
                             styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.title = next == .trim ? "Trim recording" : next == .recovery ? "Recover recordings" : "Record with Lumado"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = compact ? .hidden : .visible
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
        window.delegate = self
        let host = NSHostingView(rootView: RecordPalette(model: self))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        panel = window
        if compact, let frame = display?.visibleFrame ?? NSScreen.main?.visibleFrame {
            window.setFrameOrigin(CGPoint(x: frame.midX - window.frame.width / 2, y: frame.minY + 25))
            window.orderFrontRegardless()
        } else {
            if let previousFrame, !wasCompact {
                window.setFrameTopLeftPoint(CGPoint(x: previousFrame.minX, y: previousFrame.maxY))
            } else {
                window.center()
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose }
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        player?.pause()
        player = nil
        source = nil
        panel = nil
        phase = .setup
        errorText = nil
        privacyPane = nil
    }

    func show() {
        if let selection { selection.makeKeyAndOrderFront(nil); return }
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        if display == nil { displayID = CGMainDisplayID() }
        recovering = RecordSession.pending(in: root)
        present(.setup)
    }

    func close() {
        if showsSetup {
            showsSetup = false
            errorText = nil
            privacyPane = nil
        } else if canClose { panel?.close() }
    }

    func offerRecovery() {
        guard canClose, phase != .trim else { return }
        recovering = RecordSession.pending(in: root)
        if !recovering.isEmpty { present(.recovery) }
    }

    func reveal(_ item: RecordSession) {
        NSWorkspace.shared.activateFileViewerSelecting([item.directory])
    }

    func discard(_ item: RecordSession) {
        let alert = NSAlert()
        alert.messageText = "Discard this unfinished recording?"
        alert.informativeText = "All saved parts of this unfinished recording will be permanently removed."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard recording").hasDestructiveAction = true
        guard alert.runLumadoModal() == .alertSecondButtonReturn else { return }
        do {
            try item.discard()
            recovering = RecordSession.pending(in: root)
            if recovering.isEmpty { close() }
        } catch { errorText = error.localizedDescription }
    }

    func recover(_ item: RecordSession) {
        guard phase == .recovery else { return }
        wasRecovering = true
        session = item
        export()
    }

    func requestStart() {
        guard showsSetup, selection == nil else { return }
        guard let display else {
            displayID = CGMainDisplayID()
            errorText = "The display disconnected. Check the new selection, then start again."
            return
        }
        errorText = nil
        privacyPane = nil
        guard RecordEncoder.availableHelper != nil else {
            errorText = "Reinstall the complete Lumado app. The FFmpeg helper is missing."
            return
        }
        let begin: (CGRect?) -> Void = { [weak self] selection in
            guard let self else { return }
            self.selection?.orderOut(nil)
            self.selection = nil
            guard let selection else { self.present(.setup); return }
            self.originalFrame = display.frame
            self.originalScale = display.backingScaleFactor
            self.area = selection
            self.tracks = []
            self.elapsed = 0
            self.timerText = "00:00"
            self.startSegment()
        }
        if regionMode {
            showsSetup = false
            onLeaveSetup()
            NSApp.activate(ignoringOtherApps: true)
            selection = RecordSelectionWindow(display: display, completion: begin)
            selection?.makeKeyAndOrderFront(nil)
        } else {
            begin(display.frame)
        }
    }

    private func permissions() async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            privacyPane = "ScreenCapture"
            throw RecordProblem("Allow Screen Recording for Lumado in System Settings, then reopen Lumado.")
        }
        if options.microphone && !options.gif {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                privacyPane = "Microphone"
                throw RecordProblem("Allow Microphone access or turn the microphone off.")
            }
            guard await Self.hasDefaultAudioDevice() else {
                throw RecordProblem("Connect a microphone or turn it off.")
            }
        }
        if options.camera {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                privacyPane = "Camera"
                throw RecordProblem("Allow Camera access or turn the camera bubble off.")
            }
        }
    }

    var onScreenSetup: (() -> Void)?
    func openSettings() {
        if privacyPane == "ScreenCapture", let onScreenSetup { onScreenSetup(); return }
        guard let pane = privacyPane,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    func startSegment() {
        guard phase == .paused || phase == .setup else { return }
        let resume = phase == .paused
        status = "Preparing…"
        stopRequested = false
        present(.preparing)
        job = Task {
            var newPart: URL?
            do {
                try await permissions()
                try Task.checkCancellation()
                if !resume && options.countdown {
                    for seconds in (1...3).reversed() {
                        status = "Starting in \(seconds)…"
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                status = "Starting…"
                guard display?.frame == originalFrame, display?.backingScaleFactor == originalScale else {
                    throw RecordProblem("Your display changed. Select the area again.")
                }
                var bubble: CGWindowID?
                if options.camera {
                    let preview = RecordCamera()
                    camera = preview
                    bubble = try await preview.show(in: area)
                }
                try Task.checkCancellation()
                if session == nil { session = try RecordSession.create(in: root, options: options) }
                guard let session else { throw RecordProblem("Couldn’t create a recording folder.") }
                let capture = RecordSegment()
                segment = capture
                capture.onFailure = { [weak self] error in
                    guard let self, self.phase == .recording else { return }
                    self.warning = error.localizedDescription
                    self.stop()
                }
                let rect = RecordOptions.sourceRect(selection: area, screen: originalFrame)
                let part = session.part(session.parts.count)
                newPart = part
                try await capture.start(id: displayID, area: rect, options: options, file: part, bubble: bubble)
                try Task.checkCancellation()
                started = ProcessInfo.processInfo.systemUptime
                if style.active && !options.gif { tracks.append(PointerTrack()) }
                phase = .recording
                startClock()
            } catch {
                let failed = segment
                segment = nil
                camera?.hide()
                camera = nil
                if let failed { await Task { try? await failed.end() }.value }
                // A cancellation during writer startup may already have emitted
                // frames. Never include those in recovery or the resumed movie.
                if error is CancellationError, let newPart { try? FileManager.default.removeItem(at: newPart) }
                if error is CancellationError, !resume {
                    if let session, session.parts.isEmpty { try? session.discard() }
                    session = nil
                    present(.setup)
                } else if error is CancellationError, resume {
                    phase = .paused
                } else {
                    failedRecording(error)
                }
            }
        }
    }

    /// Queries default capture device IDs off `@MainActor` to avoid blocking the UI thread
    /// on CoreMediaIO / CoreAudio IPC.
    static func defaultDeviceIDs(audio: Bool, video: Bool) async -> (audio: String?, video: String?) {
        await Task.detached(priority: .utility) {
            let audioID = audio ? AVCaptureDevice.default(for: .audio)?.uniqueID : nil
            let videoID = video ? AVCaptureDevice.default(for: .video)?.uniqueID : nil
            return (audioID, videoID)
        }.value
    }

    private static func hasDefaultAudioDevice() async -> Bool {
        await Task.detached(priority: .userInitiated) {
            AVCaptureDevice.default(for: .audio) != nil
        }.value
    }

    private func startClock() {
        ticker?.cancel()
        deviceWatcher?.cancel()
        deviceWatcher = nil
        let watchAudio = options.microphone && !options.gif
        let watchVideo = options.camera
        if watchAudio || watchVideo {
            deviceWatcher = Task.detached(priority: .utility) { [weak self] in
                let initialAudio = watchAudio ? AVCaptureDevice.default(for: .audio)?.uniqueID : nil
                let initialVideo = watchVideo ? AVCaptureDevice.default(for: .video)?.uniqueID : nil
                guard initialAudio != nil || initialVideo != nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { break }
                    let audioChanged = initialAudio != nil && AVCaptureDevice.default(for: .audio)?.uniqueID != initialAudio
                    let videoChanged = initialVideo != nil && AVCaptureDevice.default(for: .video)?.uniqueID != initialVideo
                    if audioChanged || videoChanged {
                        await MainActor.run { [weak self] in
                            guard let self, self.phase == .recording else { return }
                            self.warning = "Recording stopped because the display, microphone or camera changed."
                            self.stop()
                        }
                        break
                    }
                }
            }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, phase == .recording else { break }
                let relative = ProcessInfo.processInfo.systemUptime - started
                let seconds = elapsed + relative
                if style.active && !options.gif, !tracks.isEmpty {
                    tracks[tracks.count-1].sample(time: relative, point: NSEvent.mouseLocation,
                        pressed: NSEvent.pressedMouseButtons & 1 != 0, in: area, ignoring: panel?.frame)
                }
                let text = String(format: "%02d:%02d", Int(seconds)/60, Int(seconds)%60)
                if timerText != text {
                    timerText = text
                    if display?.frame != originalFrame || display?.backingScaleFactor != originalScale {
                        warning = "Recording stopped because the display, microphone or camera changed."
                        stop()
                        break
                    }
                }
                if options.gif && seconds >= RecordOptions.gifLimit { stop(); break }
                try? await Task.sleep(for: .milliseconds(style.active && !options.gif ? 20 : 150))
            }
        }
    }

    func pause() {
        guard phase == .recording, let current = segment else { return }
        phase = .pausing
        elapsed += ProcessInfo.processInfo.systemUptime - started
        ticker?.cancel()
        deviceWatcher?.cancel()
        deviceWatcher = nil
        status = stopRequested ? "Finishing…" : "Pausing…"
        job = Task {
            do {
                try await current.end()
                segment = nil
                camera?.hide()
                camera = nil
                if quitting {
                    // Launch recovery will find the finalized MP4 parts.
                    session = nil
                    panel?.close()
                } else if stopRequested { export() } else { phase = .paused }
            } catch { failedRecording(error) }
        }
    }

    func stop() {
        switch phase {
        case .recording: stopRequested = true; pause()
        case .pausing: stopRequested = true
        case .paused: export()
        case .preparing: job?.cancel()
        default: break
        }
    }

    private func failedRecording(_ error: Error) {
        ticker?.cancel()
        deviceWatcher?.cancel()
        deviceWatcher = nil
        segment = nil
        camera?.hide()
        camera = nil
        encoder = nil
        if let session, session.parts.isEmpty { try? session.discard() }
        tracks = []
        session = nil
        warning = nil
        wasRecovering = false
        recovering = RecordSession.pending(in: root)
        errorText = error is CancellationError ? "Export canceled. Your recording is still here." : error.localizedDescription
        present(recovering.isEmpty ? .setup : .recovery)
    }

    /// The library uses the incoming filename as its display title. Move the
    /// temporary output to a private, uniquely scoped name before handoff.
    private func importClip(_ file: URL, title: String) throws {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let transfer = root.appendingPathComponent("transfer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: transfer, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: transfer) }
        let named = transfer.appendingPathComponent(title + " " + date.string(from: Date()))
            .appendingPathExtension(file.pathExtension)
        try FileManager.default.moveItem(at: file, to: named)
        try onSave(named)
    }

    private func export() {
        guard let session else { return }
        status = session.options.gif ? "Creating GIF…" : "Finishing video…"
        present(.exporting)
        job = Task {
            do {
                let encoder = try RecordEncoder()
                self.encoder = encoder
                let parts = await session.readableParts()
                try Task.checkCancellation()
                let partial = parts.count != session.parts.count
                if partial && !wasRecovering {
                    throw RecordProblem("Some recording parts are incomplete. Recover the readable parts or open the folder.")
                }
                let file = try await encoder.finish(session, parts: parts)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                let shouldCaption = !wasRecovering && !session.options.gif && captions &&
                    (session.options.microphone || session.options.systemAudio)
                let styled = session.directory.appendingPathComponent(UUID().uuidString + ".mp4")
                defer { try? FileManager.default.removeItem(at: styled) }
                var styledReady = false
                if !wasRecovering && !session.options.gif && style.active && tracks.count == parts.count {
                    status = "Applying effects…"
                    do {
                        var durations = [Double]()
                        for part in parts { durations.append(try await AVURLAsset(url: part).load(.duration).seconds) }
                        let path = PointerTrack.joined(tracks, durations: durations)
                        try await MovieRenderer(track: path, style: style, cues: []).export(file, to: styled)
                        styledReady = true
                    } catch {
                        try Task.checkCancellation()
                        warning = "Saved the original. Effects failed. " + error.localizedDescription
                    }
                }
                try Task.checkCancellation()
                try importClip(file, title: session.options.gif ? "Animated GIF" : "Screen recording")
                if styledReady {
                    do { try importClip(styled, title: "Presentation") }
                    catch { warning = "Only the original was saved. " + error.localizedDescription }
                }
                tracks = []
                if shouldCaption { onCaptions() }
                if partial {
                    warning = "Saved the playable parts. The original folder is still available in Recover Recordings."
                } else {
                    try session.discard()
                }
                self.session = nil
                self.encoder = nil
                wasRecovering = false
                recovering = RecordSession.pending(in: root)
                errorText = warning
                warning = nil
                if !recovering.isEmpty || errorText != nil {
                    present(recovering.isEmpty ? .setup : .recovery)
                } else {
                    panel?.close()
                }
            } catch {
                failedRecording(error)
            }
        }
    }

    func cancelExport() {
        status = "Canceling…"
        job?.cancel()
        encoder?.cancel()
    }

    /// Ask AppKit to wait for the last take to close before leaving. Unexported
    /// segments are offered again on launch, even if conversion was canceled.
    func deferQuit() -> Bool {
        guard !canClose else { return false }
        if quitting { return true }
        quitting = true
        if phase == .preparing { stop() }
        Task {
            while !canClose {
                if phase == .recording || phase == .paused || phase == .pausing { stop() }
                if phase == .exporting { cancelExport() }
                try? await Task.sleep(for: .milliseconds(80))
            }
            quitting = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return true
    }

    @objc private func terminate() {
        job?.cancel()
        ticker?.cancel()
        deviceWatcher?.cancel()
        deviceWatcher = nil
        encoder?.cancel()
        camera?.hide()
    }

    func trim(_ file: URL) {
        guard canClose else { show(); return }
        player?.pause()
        player = nil
        errorText = nil
        privacyPane = nil
        status = "Opening video…"
        present(.exporting)
        job = Task {
            do {
                let seconds = try await AVURLAsset(url: file).load(.duration).seconds
                try Task.checkCancellation()
                guard seconds.isFinite, seconds > 0 else { throw RecordProblem("The recording is empty.") }
                duration = seconds
                trimStart = 0
                trimEnd = duration
                player = AVPlayer(url: file)
                source = file
                present(.trim)
            } catch {
                errorText = error.localizedDescription
                present(.setup)
            }
        }
    }

    func preview(_ seconds: Double) {
        player?.pause()
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func saveTrim() {
        guard phase == .trim, let source else { return }
        player?.pause()
        status = "Saving a copy…"
        present(.exporting)
        job = Task {
            do {
                let encoder = try RecordEncoder()
                self.encoder = encoder
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let output = root.appendingPathComponent(UUID().uuidString + ".mp4")
                defer { try? FileManager.default.removeItem(at: output) }
                try await encoder.trim(source, start: trimStart, end: trimEnd, to: output)
                try Task.checkCancellation()
                try importClip(output, title: "Trimmed recording")
                self.encoder = nil
                panel?.close()
            } catch {
                self.encoder = nil
                errorText = error is CancellationError ? nil : error.localizedDescription
                present(.trim)
            }
        }
    }
}
