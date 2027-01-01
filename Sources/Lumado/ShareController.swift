import AppKit
import SwiftUI

struct ShareClipboardIntent {
    let job: UUID
    let changeCount: Int
    let requested: Date
    func shouldCopy(_ result: ShareJob, changeCount current: Int, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(requested)
        return job == result.id && result.attempts == 0 && elapsed >= 0 && elapsed < 15 && current == changeCount
    }
}

@MainActor final class SharingController: ObservableObject {
    @Published private(set) var settings = ShareSettings()
    @Published private(set) var jobs = [ShareJob]()
    @Published private(set) var activeID: UUID?
    @Published private(set) var message: String?
    @Published private(set) var issue: String?
    private var queue: ShareQueue?
    private var worker: Task<Void, Never>?
    private var wakeup: Task<Void, Never>?
    private var intent: ShareClipboardIntent?
    private var settingsWindow: NSWindow?
    private var queueWindow: NSWindow?
    private let settingsFile: URL
    private let onShared: (String, URL) -> Void
    private let credentialReader: (String) throws -> ShareCredentials
    private let sessionConfiguration: (() -> URLSessionConfiguration)?

    init(directory: URL,
         credentialReader: @escaping (String) throws -> ShareCredentials = ShareCredentials.read,
         sessionConfiguration: (() -> URLSessionConfiguration)? = nil,
         onShared: @escaping (String, URL) -> Void) {
        self.credentialReader = credentialReader
        self.sessionConfiguration = sessionConfiguration
        self.onShared = onShared
        settingsFile = directory.appendingPathComponent("sharing.json")
        do {
            let store = try ShareQueue(directory: directory)
            jobs = try store.all()
            queue = store
            if FileManager.default.fileExists(atPath: settingsFile.path) {
                settings = try JSONDecoder().decode(ShareSettings.self, from: Data(contentsOf: settingsFile))
                try settings.validate()
            }
            // Completed records and staged files may coexist if the app quit just after server success.
            // Scan the outbox once instead of running N unlink syscalls for historical completed jobs.
            if let stagedFiles = try? FileManager.default.contentsOfDirectory(atPath: store.directory.path),
               !stagedFiles.isEmpty {
                let completedNames = Set(jobs.lazy.filter { $0.link != nil }.map(\.stagedName))
                for name in stagedFiles where completedNames.contains(name) {
                    try? FileManager.default.removeItem(at: store.directory.appendingPathComponent(name))
                }
            }
            schedule()
        } catch {
            settings = ShareSettings()
            issue = error.localizedDescription
        }
    }

    private func window<Content: View>(_ title: String, content: Content, size: CGSize) -> NSWindow {
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let result = NSWindow(contentRect: .zero, styleMask: mask, backing: .buffered, defer: false)
        result.appearance = NSAppearance(named: .aqua)
        result.contentViewController = NSHostingController(rootView: content)
        result.setContentSize(size)
        result.title = title
        result.isReleasedWhenClosed = false
        result.center()
        return result
    }

    func showSettings() {
        if settingsWindow == nil {
            settingsWindow = window("Sharing", content: SharePreferences(controller: self, draft: settings), size: CGSize(width: 560, height: 650))
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func closeSettings() { settingsWindow?.close() }

    func showQueue() {
        if queueWindow == nil {
            queueWindow = window("Uploads", content: ShareList(controller: self), size: CGSize(width: 560, height: 380))
        }
        queueWindow?.makeKeyAndOrderFront(nil)
    }

    func save(_ newSettings: ShareSettings, identifier: String, secret: String) throws {
        try newSettings.validate()
        if newSettings.destination != .local {
            if !identifier.isEmpty || !secret.isEmpty {
                guard !secret.isEmpty, newSettings.destination != .s3 || !identifier.isEmpty else {
                    throw ShareProblem("Enter both storage keys to replace them.")
                }
                try ShareCredentials(identifier: identifier, secret: secret).store(newSettings.account)
            } else {
                _ = try credentialReader(newSettings.account)
            }
        }
        try JSONEncoder().encode(newSettings).write(to: settingsFile, options: .atomic)
        pause()
        settings = newSettings
        settingsWindow?.close()
        schedule()
    }

    func forget(_ draft: ShareSettings) throws {
        try ShareCredentials.forget(draft.account)
        if settings.account == draft.account && settings.destination != .local {
            var local = settings
            local.destination = .local
            try save(local, identifier: "", secret: "")
        }
    }

    func share(file: URL, captureID: String, title: String, groupID: String? = nil) {
        guard let queue else { showQueue(); return }
        guard settings.destination != .local else { showSettings(); return }
        let group = groupID ?? captureID
        if jobs.contains(where: { $0.link == nil && $0.groupID == group && $0.settings.account == settings.account }) {
            message = "This capture is already queued. Finish or cancel its upload before sharing another version."
            showQueue()
            return
        }

        var previousID: String?
        if settings.destination == .server,
           let previous = jobs.first(where: { $0.groupID == group && $0.settings.account == settings.account && $0.link != nil }),
           let url = previous.link {
            let alert = NSAlert()
            alert.messageText = "Update your existing link?"
            alert.informativeText = "Anyone with access to the existing link will see the new version. Its sharing permissions will stay the same.\n\n" + url.absoluteString
            alert.addButton(withTitle: "Update Link")
            alert.addButton(withTitle: "Create New Link")
            alert.addButton(withTitle: "Cancel")
            switch alert.runLumadoModal() {
            case .alertFirstButtonReturn: previousID = previous.itemID
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        let job = ShareJob(captureID: captureID, file: file, title: title, settings: settings,
                           itemID: previousID, groupID: group)
        do {
            try queue.stage(job, source: file)
            jobs.insert(job, at: 0)
            intent = ShareClipboardIntent(job: job.id, changeCount: NSPasteboard.general.changeCount, requested: .now)
            message = nil
            issue = nil
            schedule()
        } catch { issue = error.localizedDescription }
        showQueue()
    }

    func canRun(_ job: ShareJob) -> Bool {
        guard settings.destination != .local && settings.destination == job.settings.destination &&
                settings.account == job.settings.account else { return false }
        switch settings.destination {
        case .s3:
            return settings.publicBase == job.settings.publicBase && settings.region == job.settings.region &&
                   settings.publicACL == job.settings.publicACL
        case .server: return settings.isPrivate == job.settings.isPrivate || job.itemID != nil
        case .local: return false
        }
    }

    private func pause() {
        wakeup?.cancel()
        worker?.cancel()
        worker = nil
        activeID = nil
        intent = nil
    }

    func cancel(_ job: ShareJob) {
        guard let queue else { return }
        if activeID == job.id { pause() }
        if intent?.job == job.id { intent = nil }
        do {
            try queue.remove(job)
            jobs.removeAll { $0.id == job.id }
            if job.uploadID != nil, job.settings.destination == .s3, canRun(job) {
                Task {
                    if let credentials = try? credentialReader(job.settings.account) {
                        let transfer = ShareTransfer(
                            job: job, file: queue.file(job), credentials: credentials,
                            configuration: self.sessionConfiguration?())
                        try? await transfer.abortObject()
                    }
                }
            }
            message = job.link == nil ? "Canceled locally. Files already published are unchanged." : "Removed from this list. The remote link is unchanged."
            schedule()
        } catch { issue = error.localizedDescription }
    }

    func retry(_ job: ShareJob) {
        guard activeID != job.id, job.link == nil, canRun(job) else { return }
        var updated = job
        updated.lastError = nil
        updated.nextAttempt = .now
        do {
            try saveJob(updated)
            schedule()
        } catch { issue = error.localizedDescription }
    }

    func copyLink(_ url: URL) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(url.absoluteString, forType: .string) {
            message = "Link copied."
        } else {
            issue = "Could not copy the link. Open it and copy the URL from your browser."
        }
    }

    private func saveJob(_ job: ShareJob) throws {
        guard let queue, let index = jobs.firstIndex(where: { $0.id == job.id }) else { throw CancellationError() }
        try queue.save(job)
        jobs[index] = job
    }

    private func schedule() {
        wakeup?.cancel()
        guard activeID == nil, settings.destination != .local, let queue else { return }
        let pending = jobs.filter { $0.link == nil && $0.nextAttempt != nil && canRun($0) }
        guard let job = pending.min(by: { $0.nextAttempt! < $1.nextAttempt! }), let due = job.nextAttempt else { return }
        let delay = due.timeIntervalSinceNow
        if delay > 0 {
            wakeup = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(min(delay, 3600))) } catch { return }
                self?.schedule()
            }
            return
        }
        activeID = job.id
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let credentials = try self.credentialReader(job.settings.account)
                let transfer = ShareTransfer(
                    job: job, file: queue.file(job), credentials: credentials,
                    configuration: self.sessionConfiguration?()
                ) { [weak self] current in
                    try Task.checkCancellation()
                    guard let self, self.activeID == current.id else { throw CancellationError() }
                    try self.saveJob(current)
                }
                let result = try await transfer.run()
                try Task.checkCancellation()
                if let link = result.link {
                    try? FileManager.default.removeItem(at: queue.file(result))
                    self.onShared(result.captureID, link)
                    if self.intent?.shouldCopy(result, changeCount: NSPasteboard.general.changeCount, now: .now) == true {
                        self.copyLink(link)
                    } else {
                        self.message = "Upload finished. Select Copy Link when you’re ready."
                    }
                }
            } catch {
                guard !Task.isCancelled, var latest = self.jobs.first(where: { $0.id == job.id }) else { return }
                latest.failed(error)
                do { try self.saveJob(latest) }
                catch {
                    self.issue = error.localizedDescription
                    self.pause()
                    return
                }
            }
            if self.intent?.job == job.id { self.intent = nil }
            self.worker = nil
            self.activeID = nil
            self.schedule()
        }
    }
}
