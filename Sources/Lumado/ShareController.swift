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
    static let maxFastLaneUploads = 3
    static let maxLargeLaneUploads = 1
    static let maxReadinessTasks = 16

    private enum Lane {
        case fast
        case large
        case readiness
    }

    private struct GroupKey: Hashable {
        let groupID: String
        let account: String
    }

    @Published private(set) var settings = ShareSettings()
    @Published private(set) var jobs = [ShareJob]()
    @Published private(set) var activeID: UUID?
    @Published private(set) var activeIDs: Set<UUID> = []
    @Published private(set) var message: String?
    @Published private(set) var issue: String?
    private var queue: ShareQueue?
    private var fastUploadTasks: [UUID: Task<Void, Never>] = [:]
    private var largeUploadTasks: [UUID: Task<Void, Never>] = [:]
    private var readinessTasks: [UUID: Task<Void, Never>] = [:]
    private var stagedFileSizes: [UUID: Int] = [:]
    private var wakeup: Task<Void, Never>?
    private var intent: ShareClipboardIntent?
    private var settingsWindow: NSWindow?
    private var queueWindow: NSWindow?
    private let settingsFile: URL
    private let onShared: (String, URL) -> Void
    private let credentialReader: (String) throws -> ShareCredentials
    private let sessionConfiguration: (() -> URLSessionConfiguration)?

    func isActive(_ id: UUID) -> Bool {
        activeIDs.contains(id)
    }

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

    private func syncActiveID() {
        if activeIDs.isEmpty {
            activeID = nil
        } else if let current = activeID, activeIDs.contains(current) {
            return
        } else {
            activeID = jobs.first(where: { activeIDs.contains($0.id) })?.id ?? activeIDs.first
        }
    }

    private func pause() {
        wakeup?.cancel()
        wakeup = nil
        for task in fastUploadTasks.values { task.cancel() }
        for task in largeUploadTasks.values { task.cancel() }
        for task in readinessTasks.values { task.cancel() }
        fastUploadTasks.removeAll()
        largeUploadTasks.removeAll()
        readinessTasks.removeAll()
        activeIDs.removeAll()
        activeID = nil
        intent = nil
    }

    private func cancelActive(_ id: UUID) {
        fastUploadTasks.removeValue(forKey: id)?.cancel()
        largeUploadTasks.removeValue(forKey: id)?.cancel()
        readinessTasks.removeValue(forKey: id)?.cancel()
        stagedFileSizes.removeValue(forKey: id)
        activeIDs.remove(id)
        if intent?.job == id { intent = nil }
        syncActiveID()
    }

    func cancel(_ job: ShareJob) {
        guard let queue else { return }
        if activeIDs.contains(job.id) {
            cancelActive(job.id)
        } else {
            stagedFileSizes.removeValue(forKey: job.id)
            if intent?.job == job.id { intent = nil }
        }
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
        guard !activeIDs.contains(job.id), job.link == nil, canRun(job) else { return }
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

    private func stagedSize(for job: ShareJob, in queue: ShareQueue) -> Int? {
        if let cached = stagedFileSizes[job.id] { return cached }
        let url = queue.file(job)
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        stagedFileSizes[job.id] = size
        return size
    }

    private func lane(for job: ShareJob, in queue: ShareQueue) -> Lane {
        if job.settings.destination == .server,
           job.itemID != nil, job.processingVersion != nil, job.processingURL != nil {
            return .readiness
        }
        if let size = stagedSize(for: job, in: queue), size >= ShareTransfer.threshold {
            return .large
        }
        return .fast
    }

    private func releaseSlot(_ jobID: UUID, lane: Lane) {
        switch lane {
        case .fast: fastUploadTasks.removeValue(forKey: jobID)
        case .large: largeUploadTasks.removeValue(forKey: jobID)
        case .readiness: readinessTasks.removeValue(forKey: jobID)
        }
    }

    private func finishActive(_ jobID: UUID) {
        activeIDs.remove(jobID)
        if intent?.job == jobID { intent = nil }
        syncActiveID()
    }

    private func makeTransfer(for job: ShareJob, queue: ShareQueue) throws -> ShareTransfer {
        let credentials = try credentialReader(job.settings.account)
        return ShareTransfer(
            job: job,
            file: queue.file(job),
            credentials: credentials,
            configuration: sessionConfiguration?()
        ) { [weak self] current in
            try Task.checkCancellation()
            guard let self, self.activeIDs.contains(current.id) else { throw CancellationError() }
            try self.saveJob(current)
        }
    }

    private func completeJob(_ result: ShareJob, link: URL, queue: ShareQueue) {
        let shouldCopy = intent?.shouldCopy(result, changeCount: NSPasteboard.general.changeCount, now: .now) == true
        stagedFileSizes.removeValue(forKey: result.id)
        finishActive(result.id)
        try? FileManager.default.removeItem(at: queue.file(result))
        onShared(result.captureID, link)
        if shouldCopy {
            copyLink(link)
        } else {
            message = "Upload finished. Select Copy Link when you’re ready."
        }
    }

    private func handleFailure(_ error: Error, for jobID: UUID, lane: Lane) {
        guard !Task.isCancelled, activeIDs.contains(jobID),
              var latest = jobs.first(where: { $0.id == jobID }) else { return }
        releaseSlot(jobID, lane: lane)
        finishActive(jobID)
        latest.failed(error)
        do {
            try saveJob(latest)
        } catch {
            issue = error.localizedDescription
            pause()
            return
        }
        schedule()
    }

    private func startUpload(_ job: ShareJob, lane: Lane, queue: ShareQueue) {
        activeIDs.insert(job.id)
        syncActiveID()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let transfer = try self.makeTransfer(for: job, queue: queue)
                let uploaded = try await transfer.upload()
                try Task.checkCancellation()
                guard self.activeIDs.contains(job.id) else { return }

                // Release the upload lane slot immediately once bytes are on the server.
                self.releaseSlot(job.id, lane: lane)

                if let link = uploaded.link {
                    self.completeJob(uploaded, link: link, queue: queue)
                } else if uploaded.processingVersion != nil {
                    self.startReadiness(uploaded, transfer: transfer, queue: queue)
                    self.schedule()
                    return
                } else {
                    self.finishActive(job.id)
                }
            } catch {
                self.handleFailure(error, for: job.id, lane: lane)
                return
            }
            self.schedule()
        }
        switch lane {
        case .fast: fastUploadTasks[job.id] = task
        case .large: largeUploadTasks[job.id] = task
        case .readiness: readinessTasks[job.id] = task
        }
    }

    private func startReadiness(_ job: ShareJob, transfer existingTransfer: ShareTransfer?, queue: ShareQueue) {
        activeIDs.insert(job.id)
        syncActiveID()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let transfer = try existingTransfer ?? self.makeTransfer(for: job, queue: queue)
                let result = try await transfer.pollReady()
                try Task.checkCancellation()
                guard self.activeIDs.contains(job.id) else { return }
                self.readinessTasks.removeValue(forKey: job.id)
                if let link = result.link {
                    self.completeJob(result, link: link, queue: queue)
                } else {
                    self.finishActive(job.id)
                }
            } catch {
                self.handleFailure(error, for: job.id, lane: .readiness)
                return
            }
            self.schedule()
        }
        readinessTasks[job.id] = task
    }

    private func schedule() {
        wakeup?.cancel()
        wakeup = nil
        guard settings.destination != .local, let queue else {
            syncActiveID()
            return
        }

        // Never run two active transfers concurrently for the same groupID.
        var activeGroups = Set(jobs.filter { activeIDs.contains($0.id) }.map(\.groupID))

        // Only the earliest unfinished job per (groupID, account) may run so revisions stay ordered.
        var groupHeads = [GroupKey: (job: ShareJob, index: Int)]()
        for (index, job) in jobs.enumerated() where job.link == nil {
            let key = GroupKey(groupID: job.groupID, account: job.settings.account)
            if let existing = groupHeads[key] {
                if job.created < existing.job.created ||
                    (job.created == existing.job.created && index > existing.index) {
                    groupHeads[key] = (job, index)
                }
            } else {
                groupHeads[key] = (job, index)
            }
        }

        let candidates = groupHeads.values
            .filter { entry in
                let job = entry.job
                return !activeIDs.contains(job.id)
                    && !activeGroups.contains(job.groupID)
                    && job.nextAttempt != nil
                    && canRun(job)
            }
            .sorted { a, b in
                let da = a.job.nextAttempt!
                let db = b.job.nextAttempt!
                if da != db { return da < db }
                if a.job.created != b.job.created { return a.job.created < b.job.created }
                return a.index > b.index
            }
            .map(\.job)

        let now = Date()
        var nextWakeup: Date?

        for job in candidates {
            guard !activeGroups.contains(job.groupID), let due = job.nextAttempt else { continue }
            let targetLane = lane(for: job, in: queue)
            let hasCapacity: Bool
            switch targetLane {
            case .fast: hasCapacity = fastUploadTasks.count < Self.maxFastLaneUploads
            case .large: hasCapacity = largeUploadTasks.count < Self.maxLargeLaneUploads
            case .readiness: hasCapacity = readinessTasks.count < Self.maxReadinessTasks
            }
            guard hasCapacity else { continue }

            if due > now {
                if nextWakeup == nil || due < nextWakeup! {
                    nextWakeup = due
                }
                continue
            }

            activeGroups.insert(job.groupID)
            switch targetLane {
            case .fast: startUpload(job, lane: .fast, queue: queue)
            case .large: startUpload(job, lane: .large, queue: queue)
            case .readiness: startReadiness(job, transfer: nil, queue: queue)
            }
        }

        if let nextWakeup {
            let delay = max(0, nextWakeup.timeIntervalSinceNow)
            wakeup = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(min(delay, 3600))) } catch { return }
                self?.schedule()
            }
        }
        syncActiveID()
    }
}
