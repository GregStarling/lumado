import AppKit
@preconcurrency import AVFoundation
import ScreenCaptureKit

/// One SCRecordingOutput per take. Pausing finalizes the MP4 before releasing
/// the display, mic and camera. Resuming starts a new take with the same region.
@MainActor
final class RecordSegment: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var started = false
    private var finished = false
    private var ending = false
    private var failure: Error?
    var onFailure: ((Error) -> Void)?

    func start(id: CGDirectDisplayID, area: CGRect, options: RecordOptions, file: URL,
               bubble: CGWindowID?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw RecordProblem("The selected display disconnected. Choose a connected display and try again.")
        }
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let included = content.windows.filter { $0.windowID == bubble }
        if bubble != nil && included.isEmpty {
            throw RecordProblem("Camera preview is unavailable. Disable the camera or select a larger area.")
        }

        // Leave the live camera layer in the compositor, but never capture the control palette.
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: included)
        try await start(filter: filter, area: area, options: options, file: file)
    }

    func start(filter: SCContentFilter, area: CGRect, options: RecordOptions, file: URL) async throws {
        let config = SCStreamConfiguration()
        config.sourceRect = area
        let size = RecordOptions.pixels(area: area, scale: CGFloat(filter.pointPixelScale))
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = options.cursor
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showMouseClicks = options.clicks
        config.capturesAudio = !options.gif && options.systemAudio
        config.captureMicrophone = !options.gif && options.microphone
        config.excludesCurrentProcessAudio = true
        config.streamName = "Glint recording"
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = file
        settings.outputFileType = .mp4
        settings.videoCodecType = .h264
        let writer = SCRecordingOutput(configuration: settings, delegate: self)
        self.stream = capture
        self.output = writer
        try capture.addRecordingOutput(writer)
        try Task.checkCancellation()
        try await capture.startCapture()
        try await waitForWriter(starting: true)
    }

    func end() async throws {
        guard let stream, !ending else { return }
        ending = true
        defer { self.stream = nil; self.output = nil }
        if !finished {
            try await stream.stopCapture()
            try await waitForWriter(starting: false)
        }
        if let failure { throw failure }
    }

    private func waitForWriter(starting: Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !(starting ? started : finished) {
            if let failure { throw failure }
            if ContinuousClock.now > deadline {
                throw RecordProblem("The Mac recorder didn’t respond. Check Screen Recording permissions and free disk space.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        if let failure { throw failure }
    }

    private func interrupted(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        if started && !ending { onFailure?(error) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in self?.interrupted(error) }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in self?.started = true }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.finished = true
            if !self.ending { self.interrupted(RecordProblem("Recording ended unexpectedly. Recover the saved parts.")) }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.interrupted(error) }
    }
}

@MainActor
final class RecordCamera {
    private let session = AVCaptureSession()
    private var panel: NSPanel?
    private let queue = DispatchQueue(label: "app.glint.camera")

    func show(in area: CGRect) async throws -> CGWindowID {
        guard let camera = AVCaptureDevice.default(for: .video) else {
            throw RecordProblem("Connect a camera or turn off the camera bubble.")
        }
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { throw RecordProblem("The camera is busy. Try again without the camera.") }
        session.sessionPreset = .medium
        session.addInput(input)
        let side = min(168, min(area.width, area.height) * 0.25)
        let padding = min(20, side * 0.12)
        let rect = CGRect(x: area.maxX - side - padding, y: area.minY + padding, width: side, height: side)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.cornerRadius = side / 2
        preview.masksToBounds = true
        preview.borderWidth = max(side / 64, 1)
        preview.borderColor = NSColor.white.withAlphaComponent(0.82).cgColor
        window.contentView?.wantsLayer = true
        window.contentView?.layer = preview
        self.panel = window
        window.orderFrontRegardless()
        let session = self.session
        await withCheckedContinuation { continuation in
            queue.async {
                session.startRunning()
                continuation.resume()
            }
        }
        guard session.isRunning else { throw RecordProblem("The camera didn’t start. Check Camera access in System Settings.") }
        return CGWindowID(window.windowNumber)
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        let session = self.session
        queue.async { session.stopRunning() }
    }
}

@MainActor
final class RecordSelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    init(display: NSScreen, completion: @escaping (CGRect?) -> Void) {
        super.init(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = RegionView(frame: CGRect(origin: .zero, size: display.frame.size))
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel("Recording area")
        view.setAccessibilityHelp(Keyboard.selectionHelp)
        view.completion = completion
        contentView = view
        makeFirstResponder(view)
    }

    private final class RegionView: NSView {
        var completion: ((CGRect?) -> Void)?
        var origin: CGPoint?
        var region = CGRect.zero
        override var acceptsFirstResponder: Bool { true }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 53: completion?(nil)
            case 36, 76: confirm()
            default:
                guard let rect = Keyboard.selection(event, current: region, bounds: bounds, minimum: 48) else {
                    super.keyDown(with: event)
                    return
                }
                region = rect
                Keyboard.describe(rect, in: self)
                needsDisplay = true
            }
        }
        override func mouseDown(with event: NSEvent) {
            origin = event.locationInWindow
            region = .zero
            needsDisplay = true
        }
        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let p = event.locationInWindow
            region = CGRect(x: origin.x, y: origin.y, width: p.x - origin.x, height: p.y - origin.y)
                .standardized.integral.intersection(bounds)
            needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            confirm()
        }
        private func confirm() {
            guard region.width >= 48, region.height >= 48, let window else {
                region = .zero
                needsDisplay = true
                return
            }
            completion?(window.convertToScreen(region))
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.46).setFill()
            bounds.fill()
            var label = "Drag to select a recording area  ·  48 × 48 minimum  ·  Esc to cancel"
            if !region.isEmpty {
                NSColor.clear.setFill()
                region.fill(using: .copy)
                NSColor.white.setStroke()
                NSBezierPath(rect: region).stroke()
                label = "\(Int(region.width)) × \(Int(region.height))"
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = label.size(withAttributes: attributes)
            let point = CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 80)
            NSColor.black.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: CGRect(origin: point, size: size).insetBy(dx: -14, dy: -9),
                         xRadius: 12, yRadius: 12).fill()
            label.draw(at: point, withAttributes: attributes)
        }
    }
}
