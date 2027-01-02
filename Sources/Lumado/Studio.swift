import AppKit
import SwiftUI
import UniformTypeIdentifiers

private actor TextIndexer {
  static let shared = TextIndexer()
  func read(_ image: CGImage) -> PrivacyScan? {
    guard !Task.isCancelled else { return nil }
    return autoreleasepool {
      try? PrivacyScan.read(image)
    }
  }
}

@MainActor final class Studio: ObservableObject {
  let library: Library
  @Published var items: [Capture]
  @Published var selected: String?
  @Published var query = ""
  @Published var base: CGImage?
  @Published var preview: CGImage?
  @Published var captioning: Capture?
  var autoTranscribe = false
  @Published var outgoing: Delivery?
  @Published var reviewing = false
  @Published var scans = [String: [Suggestion]]()
  @Published var baselineID: String?
  @Published var stacked = false
  var destination: () -> ShareSettings = { ShareSettings() }
  func linkReady() -> Bool { destination().destination != .local }
  var onLinkSettings: () -> Void = {}
  @Published var comparing = false
  @Published var tool = Tool.arrow
  @Published var color = Color(red: 1, green: 0.31, blue: 0.20)
  @Published var spotlightColor = Color(red: 1, green: 0.35, blue: 0.55)
  @Published var stroke: CGFloat = 4
  @Published var undoList = [Artwork]()
  @Published var redoList = [Artwork]()
  @Published var notice = ""
  @Published var failure: String?
  @Published var activeMark: Int?
  @Published var zoom: CGFloat = 1
  @Published var indexing = false
  var onCapture: (Region?, Capture?) -> Void = { _, _ in }
  var onScroll: () -> Void = {}
  var onWindow: () -> Void = {}
  var onFull: () -> Void = {}
  var onRecord: () -> Void = {}
  var onTrim: (URL) -> Void = { _ in }
  var onShare: (URL, Capture) -> Void = { _, _ in }
  var onSettings: () -> Void = {}
  var onQueue: () -> Void = {}
  var dismissPreview: () -> Void = {}
  var onPreview: (Capture) -> Void = { _ in }
  var onOpen: () -> Void = {}
  var onPin: (CGImage) -> Void = { _ in }
  var onImport: () -> Void = {}
  private struct IndexRequest {
    let id: String
    let art: Artwork
    let originalURL: URL
    let thumbURL: URL
    let forceThumbnail: Bool
    let debounce: Bool
    let token: UUID
    var image: CGImage?
  }

  var indexingJobs = [String: Task<Void, Never>]()
  private var indexQueue = [IndexRequest]()
  private var indexTokens = [String: UUID]()
  private var activeTokens = Set<UUID>()
  private var indexWaiters = [UUID: CheckedContinuation<Void, Never>]()
  private var indexWorker: Task<Void, Never>?
  private var activeIndexToken: UUID?
  private var activeIndexTask: Task<PrivacyScan?, Never>?
  private var thumbnailJobs = [String: Task<Void, Never>]()
  var cleanupTask: Task<Void, Never>?

  deinit {
    indexWorker?.cancel()
    activeIndexTask?.cancel()
    for task in thumbnailJobs.values { task.cancel() }
    for continuation in indexWaiters.values { continuation.resume() }
  }
  var current: Capture? { items.first { $0.id == selected } }
  var earlierVersions: [Capture] {
    guard let item = current, item.image else { return [] }
    return items.filter { $0.image && $0.group == item.group && $0.version < item.version }
      .sorted { $0.version > $1.version }
  }
  var previous: Capture? {
    let options = earlierVersions
    return options.first { $0.id == baselineID } ?? options.first
  }
  private func components(_ value: Color) -> [CGFloat] {
    let c = NSColor(value).usingColorSpace(.sRGB) ?? .systemRed
    return [c.redComponent, c.greenComponent, c.blueComponent]
  }
  var strokeColor: [CGFloat] { components(tool == .spotlight ? spotlightColor : color) }
  private var selectedMark: Mark? {
    guard tool == .select, let i = activeMark, let marks = current?.art.marks,
      marks.indices.contains(i)
    else { return nil }
    return marks[i]
  }
  private func restyle(_ change: (inout Mark) -> Void) {
    guard let i = activeMark, var art = current?.art, art.marks.indices.contains(i) else { return }
    change(&art.marks[i])
    edit(art)
    activeMark = i
  }
  var canSetColor: Bool {
    ![Tool.blur, .pixelate, .redact, .crop].contains(selectedMark?.kind ?? tool)
  }
  var canSetWidth: Bool {
    ![Tool.highlight, .redact, .crop].contains(selectedMark?.kind ?? tool)
  }
  var toolbarColor: Color {
    get {
      guard let rgb = selectedMark?.rgb else { return tool == .spotlight ? spotlightColor : color }
      return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
    }
    set {
      guard canSetColor else { return }
      if selectedMark != nil {
        restyle { $0.rgb = components(newValue) }
      } else if tool == .spotlight {
        spotlightColor = newValue
      } else {
        color = newValue
      }
    }
  }
  var toolbarWidth: CGFloat {
    get { selectedMark?.width ?? stroke }
    set {
      guard canSetWidth else { return }
      if selectedMark != nil { restyle { $0.width = newValue } } else { stroke = newValue }
    }
  }
  init(at directory: URL) throws {
    library = try Library(at: directory)
    items = try library.load()
    if let first = items.first { select(first) }
    var firstBacklog = true
    for item in items where item.image && item.indexed != true {
      index(item, nil, forceThumbnail: false, debounce: firstBacklog, prioritize: false)
      firstBacklog = false
    }
  }
  func select(_ snapshot: Capture, source: CGImage? = nil) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    dismissPreview()
    outgoing = nil
    reviewing = false
    baselineID = nil
    activeMark = nil
    comparing = false
    undoList = []
    redoList = []
    zoom = 1
    selected = item.id
    preview = nil
    base = nil
    notice = ""
    guard item.image else { return }
    do {
      let image = try source ?? Raster.load(library.original(item))
      base = image
      preview = try item.art.render(image)
      if item.indexed == true {
        if let saved = item.suggestions {
          scans[item.id] = saved
        } else if scans[item.id] == nil, indexingJobs[item.id] == nil {
          // Lazily migrate legacy indexed rows that predate persisted suggestions.
          index(item, preview, forceThumbnail: false)
        }
      } else if let queuedIdx = indexQueue.firstIndex(where: { $0.id == item.id }), queuedIdx > 0 {
        let promoted = indexQueue.remove(at: queuedIdx)
        indexQueue.insert(promoted, at: 0)
      }
    } catch { failure = error.localizedDescription }
  }
  func notify(_ message: String) {
    notice = message
    Task {
      try? await Task.sleep(for: .seconds(3))
      if notice == message { notice = "" }
    }
  }
  func add(
    _ image: CGImage, title: String = "Screenshot", region: Region? = nil, prior: Capture? = nil,
    showPreview: Bool = true
  ) {
    do {
      let group = prior?.group ?? UUID().uuidString
      let version = max(items.first { $0.group == group }?.version ?? 0, prior?.version ?? 0) + 1
      let item = Capture(
        group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
      try library.store(item, data: Raster.encode(image))
      items.insert(item, at: 0)
      query = ""
      select(item, source: image)
      index(item, image)
      if showPreview { onPreview(item) }
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func addSample() {
    let title = "Sample Studio"
    add(Fixture.card(palette: 1), title: title, showPreview: false)
    guard let before = current, before.title == title else { return }
    add(Fixture.card(), prior: before, showPreview: false)
    guard current?.id != before.id else { return }
    edit(
      Artwork(marks: [
        Mark(
          kind: .rectangle, points: [CGPoint(x: 0.363, y: 0.25), CGPoint(x: 0.637, y: 0.367)],
          width: 8)
      ]))
    notify("Sample added — use Compare to see what changed")
  }
  func importRevision(of item: Capture) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
    panel.title = "Add a new local version"
    panel.prompt = "Add revision"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      add(try Raster.load(url), region: item.region, prior: item, showPreview: false)
      if current?.group == item.group { comparing = true }
    } catch { failure = error.localizedDescription }
  }
  func ingest(_ url: URL) {
    do {
      let title = url.deletingPathExtension().lastPathComponent
      let ext = url.pathExtension.lowercased()
      if let type = UTType(filenameExtension: ext), type.conforms(to: .image), ext != "gif",
        ext != "svg"
      {
        add(try Raster.load(url), title: title, showPreview: false)
      } else {
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
          throw Problem("Choose a file instead of a folder.")
        }
        let item = Capture(
          group: UUID().uuidString, version: 1, title: title, suffix: ext.isEmpty ? "bin" : ext)
        try library.store(item, source: url)
        items.insert(item, at: 0)
        query = ""
        select(item)
      }
    } catch { failure = error.localizedDescription }
    onOpen()
  }
  private static func affectsTextOrPrivacy(_ old: Artwork, _ new: Artwork) -> Bool {
    if old.crop != new.crop { return true }
    let relevant: (Mark) -> Bool = { $0.kind.hides || $0.kind == .text }
    return old.marks.filter(relevant) != new.marks.filter(relevant)
  }

  private func setIndexing(_ active: Bool) {
    if indexing != active { indexing = active }
  }

  private func cancelIndexing(for id: String) {
    thumbnailJobs[id]?.cancel()
    thumbnailJobs[id] = nil
    if let token = indexTokens.removeValue(forKey: id) {
      cancelIndexToken(id: id, token: token)
    } else if let job = indexingJobs.removeValue(forKey: id) {
      job.cancel()
    }
    setIndexing(!indexingJobs.isEmpty)
  }

  private func cancelIndexingBatch(for ids: Set<String>) {
    var removedTokens = Set<UUID>()
    for id in ids {
      if let thumbJob = thumbnailJobs.removeValue(forKey: id) {
        thumbJob.cancel()
      }
      if let token = indexTokens.removeValue(forKey: id) {
        removedTokens.insert(token)
        activeTokens.remove(token)
        if activeIndexToken == token {
          activeIndexTask?.cancel()
        }
        if let waiter = indexWaiters.removeValue(forKey: token) {
          waiter.resume()
        }
      }
      if let job = indexingJobs.removeValue(forKey: id) {
        job.cancel()
      }
      scans[id] = nil
    }
    if !removedTokens.isEmpty {
      indexQueue.removeAll { removedTokens.contains($0.token) }
    }
    setIndexing(!indexingJobs.isEmpty)
  }

  private func cancelIndexToken(id: String, token: UUID) {
    activeTokens.remove(token)
    indexQueue.removeAll { $0.token == token }
    if activeIndexToken == token {
      activeIndexTask?.cancel()
    }
    if indexTokens[id] == token {
      indexTokens[id] = nil
    }
    if let waiter = indexWaiters.removeValue(forKey: token) {
      waiter.resume()
    }
    if indexTokens[id] == nil, let job = indexingJobs.removeValue(forKey: id) {
      job.cancel()
    }
    setIndexing(!indexingJobs.isEmpty)
  }

  private func finishIndexToken(id: String, token: UUID) {
    activeTokens.remove(token)
    if indexTokens[id] == token {
      indexTokens[id] = nil
      indexingJobs[id] = nil
    }
    if let waiter = indexWaiters.removeValue(forKey: token) {
      waiter.resume()
    }
    setIndexing(!indexingJobs.isEmpty)
  }

  private func startIndexWorkerIfNeeded() {
    guard indexWorker == nil else { return }
    indexWorker = Task { @MainActor [weak self] in
      while let self, !Task.isCancelled, !self.indexQueue.isEmpty {
        let request = self.indexQueue.removeFirst()
        guard self.activeTokens.contains(request.token) else {
          self.finishIndexToken(id: request.id, token: request.token)
          continue
        }
        self.activeIndexToken = request.token

        if request.debounce {
          let sleepTask = Task<PrivacyScan?, Never> {
            try? await Task.sleep(for: .milliseconds(350))
            return nil
          }
          self.activeIndexTask = sleepTask
          _ = await sleepTask.value
          self.activeIndexTask = nil
          guard !Task.isCancelled, self.activeTokens.contains(request.token) else {
            self.activeIndexToken = nil
            self.finishIndexToken(id: request.id, token: request.token)
            continue
          }
        }

        guard let currentItem = self.items.first(where: { $0.id == request.id }),
          currentItem.art == request.art
        else {
          self.activeIndexToken = nil
          self.finishIndexToken(id: request.id, token: request.token)
          continue
        }

        let localImage = request.image
        let originalURL = request.originalURL
        let thumbURL = request.thumbURL
        let art = request.art
        let forceThumbnail = request.forceThumbnail

        let work = Task.detached(priority: .utility) { () -> PrivacyScan? in
          guard !Task.isCancelled else { return nil }
          let frame: CGImage? = autoreleasepool {
            guard !Task.isCancelled else { return nil }
            let resolved: CGImage
            if let localImage {
              resolved = localImage
            } else {
              guard let loaded = try? Raster.load(originalURL),
                let rendered = try? art.render(loaded)
              else { return nil }
              resolved = rendered
            }
            guard !Task.isCancelled else { return nil }
            if forceThumbnail || !FileManager.default.fileExists(atPath: thumbURL.path) {
              try? Library.writeThumbnail(image: resolved, to: thumbURL)
            }
            return resolved
          }
          guard let frame, !Task.isCancelled else { return nil }
          return await TextIndexer.shared.read(frame)
        }
        self.activeIndexTask = work
        let result = await work.value
        self.activeIndexTask = nil
        self.activeIndexToken = nil

        if !Task.isCancelled, self.activeTokens.contains(request.token), let result,
          let i = self.items.firstIndex(where: { $0.id == request.id }),
          self.items[i].art == request.art
        {
          self.scans[request.id] = result.suggestions
          var updated = self.items[i]
          updated.text = result.text
          updated.suggestions = result.suggestions
          updated.indexed = true
          self.items[i] = updated
          try? self.library.save(updated)
        }
        self.finishIndexToken(id: request.id, token: request.token)
      }
      self?.indexWorker = nil
      self?.setIndexing(self?.indexingJobs.isEmpty == false)
    }
  }

  private func scheduleThumbnailUpdate(for item: Capture, image: CGImage) {
    thumbnailJobs[item.id]?.cancel()
    let id = item.id
    let art = item.art
    let thumbURL = library.thumb(item)
    thumbnailJobs[id] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled, let self,
        let current = self.items.first(where: { $0.id == id }),
        current.art == art
      else { return }
      await Task.detached(priority: .utility) {
        autoreleasepool {
          guard !Task.isCancelled else { return }
          try? Library.writeThumbnail(image: image, to: thumbURL)
        }
      }.value
      if self.thumbnailJobs[id]?.isCancelled == false {
        self.thumbnailJobs[id] = nil
      }
    }
  }

  func index(
    _ item: Capture, _ image: CGImage?,
    forceThumbnail: Bool = true, debounce: Bool = true, prioritize: Bool = true
  ) {
    scans[item.id] = nil
    cancelIndexing(for: item.id)

    // Never retain more than one CGImage across queued indexing requests.
    if image != nil {
      for idx in indexQueue.indices {
        indexQueue[idx].image = nil
      }
    }

    let token = UUID()
    let request = IndexRequest(
      id: item.id,
      art: item.art,
      originalURL: library.original(item),
      thumbURL: library.thumb(item),
      forceThumbnail: forceThumbnail,
      debounce: debounce,
      token: token,
      image: image
    )
    if prioritize {
      indexQueue.insert(request, at: 0)
    } else {
      indexQueue.append(request)
    }
    indexTokens[item.id] = token
    activeTokens.insert(token)
    setIndexing(true)

    let itemID = item.id
    let cancel: @Sendable () -> Void = { [weak self] in
      Task { @MainActor in
        self?.cancelIndexToken(id: itemID, token: token)
      }
    }
    indexingJobs[itemID] = Task { @MainActor [weak self] in
      await withTaskCancellationHandler {
        guard let self, self.activeTokens.contains(token), !Task.isCancelled else {
          cancel()
          return
        }
        await withCheckedContinuation { continuation in
          if !self.activeTokens.contains(token) || Task.isCancelled {
            self.cancelIndexToken(id: itemID, token: token)
            continuation.resume()
          } else {
            self.indexWaiters[token] = continuation
          }
        }
      } onCancel: {
        cancel()
      }
    }

    startIndexWorkerIfNeeded()
  }
  func edit(_ art: Artwork, record: Bool = true) {
    guard let i = items.firstIndex(where: { $0.id == selected }), let base, art != items[i].art
    else { return }
    do {
      dismissPreview()
      let previousArt = items[i].art
      let rendered = try art.render(base)
      let needsRescan = Self.affectsTextOrPrivacy(previousArt, art)
      var item = items[i]
      item.art = art
      if needsRescan {
        item.text = ""
        item.indexed = false
        item.suggestions = nil
      }
      try library.save(item)
      if record {
        undoList = Array(undoList.suffix(79)) + [previousArt]
        redoList = []
      }
      outgoing = nil
      preview = rendered
      items[i] = item
      activeMark = nil
      comparing = false
      if needsRescan || item.indexed != true || (item.suggestions == nil && scans[item.id] == nil) {
        index(item, rendered)
      } else {
        scheduleThumbnailUpdate(for: item, image: rendered)
      }
    } catch { failure = error.localizedDescription }
  }
  func undo() {
    if let art = current?.art, let state = undoList.popLast() {
      redoList.append(art)
      edit(state, record: false)
    }
  }
  func redo() {
    if let art = current?.art, let state = redoList.popLast() {
      undoList.append(art)
      edit(state, record: false)
    }
  }
  func deleteMark() {
    guard var art = current?.art, let activeMark, art.marks.indices.contains(activeMark) else {
      return
    }
    art.marks.remove(at: activeMark)
    edit(art)
  }
  func rename(_ name: String) {
    guard let i = items.firstIndex(where: { $0.id == selected }),
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    do {
      var item = items[i]
      item.title = name
      try library.save(item)
      items[i] = item
    } catch { failure = error.localizedDescription }
  }
  func remove() {
    guard let item = current else { return }
    remove(item)
  }
  func remove(_ snapshot: Capture) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    do {
      dismissPreview()
      try library.remove(item)
      cancelIndexing(for: item.id)
      let wasSelected = selected == item.id
      scans[item.id] = nil
      items.removeAll { $0.id == item.id }
      if wasSelected {
        outgoing = nil
        reviewing = false
        selected = nil
        base = nil
        preview = nil
        undoList = []
        redoList = []
        if let first = items.first { select(first) }
      }
    } catch { failure = error.localizedDescription }
  }

  /// Captures currently active in an editor, review, share, or caption flow must not
  /// be removed out from under the user by background retention cleanup.
  func inUseCaptureIDs(protectSelected: Bool = false) -> Set<String> {
    var protected = Set<String>()
    if let id = outgoing?.item.id { protected.insert(id) }
    if let id = outgoing?.earlier?.id { protected.insert(id) }
    if let id = captioning?.id { protected.insert(id) }
    if let selected,
      protectSelected || reviewing || !undoList.isEmpty || !redoList.isEmpty
    {
      protected.insert(selected)
    }
    return protected
  }

  func expiredCaptures(
    for policy: MediaRetention, now: Date = Date(),
    protectedIDs: Set<String> = [], protectSelected: Bool = false
  ) -> [Capture] {
    guard policy != .never else { return [] }
    let protected = protectedIDs.union(inUseCaptureIDs(protectSelected: protectSelected))
    return items.filter { policy.isExpired($0, now: now) && !protected.contains($0.id) }
  }

  @discardableResult
  func pruneExpiredCaptures(
    for policy: MediaRetention, now: Date = Date(),
    protectedIDs: Set<String> = [], protectSelected: Bool = false,
    cleanTempExports: Bool = false
  ) -> Int {
    let expired = expiredCaptures(
      for: policy, now: now, protectedIDs: protectedIDs, protectSelected: protectSelected)
    guard !expired.isEmpty else {
      if cleanTempExports {
        let previous = cleanupTask
        cleanupTask = Task.detached(priority: .utility) {
          await previous?.value
          _ = MediaRetention.cleanTemporaryExports(now: now)
        }
      }
      return 0
    }
    var removedIDs = Set<String>()
    var filesToDelete = [URL]()
    do {
      filesToDelete = try library.removeBatch(expired)
      removedIDs = Set(expired.map(\.id))
      cancelIndexingBatch(for: removedIDs)
    } catch {
      for item in expired {
        do {
          try library.remove(item)
          removedIDs.insert(item.id)
        } catch {
          // Skip items that could not be removed and continue cleaning remaining ones.
        }
      }
      if !removedIDs.isEmpty {
        cancelIndexingBatch(for: removedIDs)
      }
    }
    guard !removedIDs.isEmpty else { return 0 }
    let wasSelected = selected.map { removedIDs.contains($0) } ?? false
    items.removeAll { removedIDs.contains($0.id) }
    if wasSelected {
      dismissPreview()
      outgoing = nil
      reviewing = false
      selected = nil
      base = nil
      preview = nil
      undoList = []
      redoList = []
      if let first = items.first { select(first) }
    }
    if !filesToDelete.isEmpty || cleanTempExports {
      if expired.count <= 8 && !cleanTempExports {
        let fm = FileManager.default
        for url in filesToDelete where fm.fileExists(atPath: url.path) {
          try? fm.removeItem(at: url)
        }
      } else {
        let previous = cleanupTask
        let shouldCleanExports = cleanTempExports
        cleanupTask = Task.detached(priority: .utility) {
          await previous?.value
          let fm = FileManager.default
          for url in filesToDelete where fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
          }
          if shouldCleanExports {
            _ = MediaRetention.cleanTemporaryExports(now: now)
          }
        }
      }
    }
    return removedIDs.count
  }
  func exported(_ item: Capture) throws -> URL {
    if !item.image {
      let file = library.original(item)
      guard FileManager.default.isReadableFile(atPath: file.path),
        (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { throw Problem("Lumado can’t read the original file. Restore it or import it again.") }
      return file
    }
    guard let img = try rendered(item) else { throw Problem("Reopen the image to try again.") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Lumado-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("Lumado-v\(item.version).png")
    try Raster.encode(img).write(to: url, options: .atomic)
    return url
  }

  /// Build an NSItemProvider suitable for dragging a capture (rendered PNG with
  /// edits/redactions, or original MP4/GIF file) into chat windows, browsers, or Finder.
  func dragProvider(for item: Capture) -> NSItemProvider {
    let provider: NSItemProvider
    if let url = try? exported(item) {
      provider = NSItemProvider(object: url as NSURL)
    } else {
      provider = NSItemProvider()
    }
    provider.suggestedName = "\(item.title).\(item.image ? "png" : item.suffix)"
    if item.image {
      let renderedImage = try? rendered(item)
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.png.identifier, visibility: .all
      ) { completion in
        do {
          if let renderedImage {
            completion(try Raster.encode(renderedImage), nil)
          } else {
            completion(nil, Problem("Could not render image."))
          }
        } catch {
          completion(nil, error)
        }
        return nil
      }
    }
    return provider
  }
  func rendered(_ snapshot: Capture) throws -> CGImage? {
    guard let item = items.first(where: { $0.id == snapshot.id }) else {
      throw Problem("This version was deleted.")
    }
    if item.id == selected, let preview { return preview }
    return try item.art.render(Raster.load(library.original(item)))
  }
  var copyIncludesBoth: Bool {
    if let outgoing { return outgoing.earlier != nil }
    return comparing
  }
  func copyCurrent(to board: NSPasteboard = .general) {
    do {
      if let outgoing {
        try outgoing.copy(to: board)
      } else if let current {
        if copyIncludesBoth { exportPair(current, board: board) } else { copy(current, pasteboard: board) }
      }
    } catch { failure = error.localizedDescription }
  }
  func shareExport(_ export: Delivery) {
    let baselineValid =
      export.earlier.map { version in
        items.first { $0.id == version.id }?.art == version.art
      } ?? true
    guard baselineValid, export.destination == destination(), linkReady(),
      items.first(where: { $0.id == export.item.id })?.art == export.item.art
    else {
      failure = "Your destination or edits changed. Reopen Share to review the export."
      return
    }
    // A composite is a separate published asset, never an update to either version's link.
    guard export.earlier != nil, let image = export.image else {
      share(export.item)
      return
    }
    let composite = Capture(
      group: UUID().uuidString, version: 1, title: "Before and After", suffix: "png")
    do {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: folder) }
      let url = folder.appendingPathComponent("Before-and-After.png")
      try Raster.encode(image).write(to: url)
      onShare(url, composite)
    } catch { failure = error.localizedDescription }
  }
  func share(_ snapshot: Capture) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    do {
      let file = try exported(item)
      onShare(file, item)
      if item.image { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func shared(_ id: String, url: URL) {
    for i in items.indices where items[i].id == id {
      items[i].shared = url
      try? library.save(items[i])
    }
    notify("Shared — link available in history")
  }
  func copy(_ snapshot: Capture, pasteboard: NSPasteboard = .general) {
    if notice == "Copied to clipboard" { notice = "" }
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    do {
      if item.image, let img = try rendered(item) {
        let data = try Raster.encode(img)
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else {
          throw Problem("Couldn’t copy the image to the clipboard.")
        }
      } else {
        let file = try exported(item)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL]) else {
          throw Problem("Couldn’t copy the file to the clipboard.")
        }
      }
      notify("Copied to clipboard")
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func copyString(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    notify("Copied to clipboard")
  }
  func save(_ snapshot: Capture, jpeg: Bool = false) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    let panel = NSSavePanel()
    let ext = jpeg ? "jpg" : item.suffix
    panel.nameFieldStringValue = item.title.replacingOccurrences(of: "/", with: "-") + "." + ext
    panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
    let quality = NSSlider(value: 0.9, minValue: 0.1, maxValue: 1, target: nil, action: nil)
    if jpeg {
      panel.accessoryView = NSStackView(views: [
        NSTextField(labelWithString: "JPEG quality"), quality,
      ])
    }
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    do {
      if item.image, let img = try rendered(item) {
        try Raster.encode(img, jpeg: jpeg ? quality.doubleValue : nil).write(
          to: dest, options: .atomic)
      } else {
        try Data(contentsOf: library.original(item), options: .mappedIfSafe).write(
          to: dest, options: .atomic)
      }
      notify("Saved " + dest.lastPathComponent)
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func paste(_ pb: NSPasteboard = .general) {
    if let files = pb.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty
    {
      files.forEach(ingest)
    } else if let image = NSImage(pasteboard: pb),
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    {
      add(cg, title: "Pasted image", showPreview: false)
      onOpen()
    } else {
      failure = "Copy an image or file first."
      onOpen()
    }
  }
}
