import AppKit
import SwiftUI
import UniformTypeIdentifiers

private actor TextIndexer {
  static let shared = TextIndexer()
  func read(_ image: CGImage) -> PrivacyScan? {
    guard !Task.isCancelled else { return nil }
    return try? PrivacyScan.read(image)
  }
}

@MainActor final class Studio: ObservableObject {
  private struct BaselineCache {
    let id: String
    let art: Artwork
    let image: CGImage
  }
  private struct SearchCache {
    let query: String
    let revision: UInt64
    let canBeNarrowed: Bool
    let matchedIndices: [Int]
    let unmatchedSpecialIndices: [Int]
    let results: [Capture]
  }
  let library: Library
  @Published var items: [Capture] {
    didSet {
      itemsRevision &+= 1
      indexesValid = false
      filteredSearchCache = nil
      quickQueryCache = nil
      recomputeFilteredItems()
      if items.isEmpty { comparedBaseline = nil }
    }
  }
  @Published var selected: String?
  @Published var query = "" {
    didSet {
      guard query != oldValue else { return }
      recomputeFilteredItems()
    }
  }
  private(set) var filteredItems: [Capture]
  private var itemsRevision: UInt64 = 0
  private var filteredSearchCache: SearchCache?
  private var quickQueryCache: SearchCache?
  private var indexesValid = false
  private var indexByID = [String: Int]()
  private var groupIndices = [String: [Int]]()
  private var comparedBaseline: BaselineCache?
  var hasCachedBaseline: Bool { comparedBaseline != nil }
  var cachedBaselineID: String? { comparedBaseline?.id }
  @Published var base: CGImage?
  @Published var preview: CGImage?
  @Published var captioning: Capture?
  var autoTranscribe = false
  @Published var outgoing: Delivery?
  @Published var reviewing = false
  @Published var scans = [String: [Suggestion]]()
  @Published var baselineID: String? {
    didSet {
      if baselineID != oldValue, let cached = comparedBaseline, cached.id != baselineID {
        comparedBaseline = nil
      }
    }
  }
  @Published var stacked = false
  var destination: () -> ShareSettings = { ShareSettings() }
  func linkReady() -> Bool { destination().destination != .local }
  var onLinkSettings: () -> Void = {}
  @Published var comparing = false {
    didSet {
      if !comparing { comparedBaseline = nil }
    }
  }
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
  var exportTempDirectory: URL = FileManager.default.temporaryDirectory
  var indexingJobs = [String: Task<Void, Never>]()
  private func runSearch(_ searchQuery: String, previous: SearchCache?) -> SearchCache {
    if let prev = previous, prev.revision == itemsRevision, prev.query == searchQuery {
      return prev
    }
    let compiled = Capture.SearchQuery(searchQuery)
    var matchedIndices = [Int]()
    var unmatchedSpecialIndices = [Int]()
    var results = [Capture]()

    if let prev = previous, prev.revision == itemsRevision, prev.canBeNarrowed,
      compiled.canNarrow(from: prev.query)
    {
      matchedIndices.reserveCapacity(prev.matchedIndices.count)
      results.reserveCapacity(prev.matchedIndices.count)
      unmatchedSpecialIndices.reserveCapacity(prev.unmatchedSpecialIndices.count)
      // Two-pointer merge preserves exact `items` ordering while re-checking both
      // prior matches and any unmatched captures containing special non-ASCII bytes
      // (e.g. `"baß"` entering results when extending `"s"` -> `"ss"` or `"bas"` -> `"bass"`).
      let m = prev.matchedIndices
      let s = prev.unmatchedSpecialIndices
      var mi = 0
      var si = 0
      while mi < m.count || si < s.count {
        let idx: Int
        if si >= s.count || (mi < m.count && m[mi] < s[si]) {
          idx = m[mi]
          mi &+= 1
        } else {
          idx = s[si]
          si &+= 1
        }
        let item = items[idx]
        let outcome = compiled.evaluate(item)
        if outcome.matched {
          matchedIndices.append(idx)
          results.append(item)
        } else if outcome.hasSpecialNonASCII {
          unmatchedSpecialIndices.append(idx)
        }
      }
    } else {
      for idx in items.indices {
        let item = items[idx]
        let outcome = compiled.evaluate(item)
        if outcome.matched {
          matchedIndices.append(idx)
          results.append(item)
        } else if outcome.hasSpecialNonASCII {
          unmatchedSpecialIndices.append(idx)
        }
      }
    }

    return SearchCache(
      query: searchQuery,
      revision: itemsRevision,
      canBeNarrowed: compiled.usesASCIIFastPath,
      matchedIndices: matchedIndices,
      unmatchedSpecialIndices: unmatchedSpecialIndices,
      results: results
    )
  }
  private func recomputeFilteredItems() {
    if query.isEmpty {
      filteredSearchCache = nil
      filteredItems = items
      return
    }
    let cache = runSearch(query, previous: filteredSearchCache)
    filteredSearchCache = cache
    filteredItems = cache.results
  }
  func matching(_ searchQuery: String) -> [Capture] {
    if searchQuery.isEmpty { return items }
    if searchQuery == query { return filteredItems }
    let cache = runSearch(searchQuery, previous: quickQueryCache)
    quickQueryCache = cache
    return cache.results
  }
  private func ensureIndexes() {
    guard !indexesValid else { return }
    var byID = [String: Int](minimumCapacity: items.count)
    var byGroup = [String: [Int]]()
    byGroup.reserveCapacity(items.count)
    for (i, item) in items.enumerated() {
      byID[item.id] = i
      byGroup[item.group, default: []].append(i)
    }
    indexByID = byID
    groupIndices = byGroup
    indexesValid = true
  }
  func item(id: String) -> Capture? {
    ensureIndexes()
    guard let idx = indexByID[id], idx < items.count else { return nil }
    return items[idx]
  }
  func itemIndex(id: String) -> Int? {
    ensureIndexes()
    guard let idx = indexByID[id], idx < items.count else { return nil }
    return idx
  }
  var current: Capture? { selected.flatMap { item(id: $0) } }
  var earlierVersions: [Capture] {
    guard let item = current, item.image else { return [] }
    ensureIndexes()
    guard let indices = groupIndices[item.group] else { return [] }
    return indices.compactMap { idx -> Capture? in
      let candidate = items[idx]
      return candidate.image && candidate.version < item.version ? candidate : nil
    }.sorted { $0.version > $1.version }
  }
  var previous: Capture? {
    let options = earlierVersions
    return options.first { $0.id == baselineID } ?? options.first
  }
  func baselineImage(for previous: Capture) -> CGImage? {
    guard comparing, let live = item(id: previous.id) else {
      comparedBaseline = nil
      return nil
    }
    if let cached = comparedBaseline, cached.id == live.id, cached.art == live.art {
      return cached.image
    }
    guard let image = try? rendered(live) else {
      comparedBaseline = nil
      return nil
    }
    comparedBaseline = BaselineCache(id: live.id, art: live.art, image: image)
    return image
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
    let loaded = try library.load()
    items = loaded
    filteredItems = loaded
    if let first = items.first { select(first) }
    for item in items where item.image && item.indexed != true {
      index(item, nil)
    }
  }
  func select(_ snapshot: Capture, source: CGImage? = nil) {
    guard let item = item(id: snapshot.id) else { return }
    dismissPreview()
    outgoing = nil
    reviewing = false
    baselineID = nil
    activeMark = nil
    comparing = false
    comparedBaseline = nil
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
      if item.indexed == true, scans[item.id] == nil, indexingJobs[item.id] == nil {
        index(item, preview)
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
  func index(_ item: Capture, _ image: CGImage?) {
    scans[item.id] = nil
    indexingJobs[item.id]?.cancel()
    if let image { try? library.thumbnail(item, image: image) }
    indexing = true
    indexingJobs[item.id] = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      guard let frame = image ?? (try? self?.rendered(item)) else {
        self?.indexingJobs[item.id] = nil
        self?.indexing = self?.indexingJobs.isEmpty == false
        return
      }
      if image == nil { try? self?.library.thumbnail(item, image: frame) }
      let result = await TextIndexer.shared.read(frame)
      guard !Task.isCancelled, let self else { return }
      self.indexingJobs[item.id] = nil
      self.indexing = !self.indexingJobs.isEmpty
      if let i = self.itemIndex(id: item.id), let result {
        self.scans[item.id] = result.suggestions
        self.items[i].text = result.text
        self.items[i].indexed = true
        try? self.library.save(self.items[i])
      }
    }
  }
  func edit(_ art: Artwork, record: Bool = true) {
    guard let selected, let i = itemIndex(id: selected), let base, art != items[i].art
    else { return }
    do {
      dismissPreview()
      let rendered = try art.render(base)
      var item = items[i]
      item.art = art
      item.text = ""
      item.indexed = false
      try library.save(item)
      if record {
        undoList = Array(undoList.suffix(79)) + [items[i].art]
        redoList = []
      }
      outgoing = nil
      preview = rendered
      items[i] = item
      activeMark = nil
      comparing = false
      index(item, rendered)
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
    guard let selected, let i = itemIndex(id: selected),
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
    guard let item = item(id: snapshot.id) else { return }
    do {
      dismissPreview()
      try library.remove(item)
      indexingJobs[item.id]?.cancel()
      indexingJobs[item.id] = nil
      indexing = !indexingJobs.isEmpty
      let wasSelected = selected == item.id
      if comparedBaseline?.id == item.id { comparedBaseline = nil }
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
    protectedIDs: Set<String> = [], protectSelected: Bool = false
  ) -> Int {
    let expired = expiredCaptures(
      for: policy, now: now, protectedIDs: protectedIDs, protectSelected: protectSelected)
    guard !expired.isEmpty else { return 0 }
    var removedIDs = Set<String>()
    for item in expired {
      do {
        try library.remove(item)
        indexingJobs[item.id]?.cancel()
        indexingJobs[item.id] = nil
        scans[item.id] = nil
        removedIDs.insert(item.id)
      } catch {
        // Skip items that could not be removed and continue cleaning remaining ones.
      }
    }
    guard !removedIDs.isEmpty else { return 0 }
    indexing = !indexingJobs.isEmpty
    if let cachedID = comparedBaseline?.id, removedIDs.contains(cachedID) {
      comparedBaseline = nil
    }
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
    return removedIDs.count
  }
  func exported(_ snapshot: Capture) throws -> URL {
    guard let item = item(id: snapshot.id) else {
      throw Problem("This version was deleted.")
    }
    if !item.image {
      let file = library.original(item)
      guard FileManager.default.isReadableFile(atPath: file.path),
        (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { throw Problem("Lumado can’t read the original file. Restore it or import it again.") }
      return file
    }
    let dir = exportTempDirectory.appendingPathComponent(
      "Lumado-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("Lumado-v\(item.version).png")
    do {
      if item.art == Artwork() {
        let original = library.original(item)
        if FileManager.default.isReadableFile(atPath: original.path),
          (try? original.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        {
          try FileManager.default.copyItem(at: original, to: url)
          return url
        }
      }
      guard let img = try rendered(item) else { throw Problem("Reopen the image to try again.") }
      try Raster.encode(img).write(to: url, options: .atomic)
      return url
    } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }

  private nonisolated static func validateReadableRegularFile(_ file: URL) throws {
    guard FileManager.default.isReadableFile(atPath: file.path),
      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    else {
      throw Problem("Lumado can’t read the original file. Restore it or import it again.")
    }
  }

  private nonisolated static func renderDragPNGData(
    originalURL: URL, art: Artwork, cachedPreview: CGImage?
  ) throws -> Data {
    if art == Artwork() {
      if FileManager.default.isReadableFile(atPath: originalURL.path),
        (try? originalURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      {
        return try Data(contentsOf: originalURL)
      }
    }
    let img: CGImage
    if let cachedPreview {
      img = cachedPreview
    } else {
      img = try art.render(Raster.load(originalURL))
    }
    return try Raster.encode(img)
  }

  private nonisolated static func exportDragURL(
    originalURL: URL, isImage: Bool, art: Artwork, version: Int, cachedPreview: CGImage?,
    tempDirectory: URL
  ) throws -> URL {
    if !isImage {
      try validateReadableRegularFile(originalURL)
      return originalURL
    }
    let dir = tempDirectory.appendingPathComponent(
      "Lumado-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("Lumado-v\(version).png")
    do {
      if art == Artwork(),
        FileManager.default.isReadableFile(atPath: originalURL.path),
        (try? originalURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      {
        try FileManager.default.copyItem(at: originalURL, to: url)
        return url
      }
      let data = try renderDragPNGData(
        originalURL: originalURL, art: art, cachedPreview: cachedPreview)
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }

  /// Build an NSItemProvider suitable for dragging a capture (rendered PNG with
  /// edits/redactions, or original MP4/GIF file) into chat windows, browsers, or Finder.
  /// Work is deferred off the main actor until a drop actually requests data/file output.
  func dragProvider(for snapshot: Capture) -> NSItemProvider {
    let live = item(id: snapshot.id)
    let displayItem = live ?? snapshot
    let provider = NSItemProvider()
    provider.suggestedName = "\(displayItem.title).\(displayItem.image ? "png" : displayItem.suffix)"

    guard let live else {
      let deleted = Problem("This version was deleted.")
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
      ) { completion in
        completion(nil, deleted)
        return nil
      }
      if snapshot.image {
        provider.registerDataRepresentation(
          forTypeIdentifier: UTType.png.identifier, visibility: .all
        ) { completion in
          completion(nil, deleted)
          return nil
        }
      }
      return provider
    }

    let originalURL = library.original(live)
    let isImage = live.image
    let art = live.art
    let version = live.version
    let suffix = live.suffix
    let cachedPreview: CGImage? = (live.id == selected) ? preview : nil
    let tempDirectory = exportTempDirectory

    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
    ) { completion in
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let url = try Self.exportDragURL(
            originalURL: originalURL, isImage: isImage, art: art, version: version,
            cachedPreview: cachedPreview, tempDirectory: tempDirectory)
          completion(url.dataRepresentation, nil)
        } catch {
          completion(nil, error)
        }
      }
      return nil
    }

    if isImage {
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.png.identifier, visibility: .all
      ) { completion in
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let data = try Self.renderDragPNGData(
              originalURL: originalURL, art: art, cachedPreview: cachedPreview)
            completion(data, nil)
          } catch {
            completion(nil, error)
          }
        }
        return nil
      }
    } else {
      let mediaType = UTType(filenameExtension: suffix) ?? .data
      provider.registerFileRepresentation(
        forTypeIdentifier: mediaType.identifier, fileOptions: [], visibility: .all
      ) { completion in
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let url = try Self.exportDragURL(
              originalURL: originalURL, isImage: false, art: art, version: version,
              cachedPreview: nil, tempDirectory: tempDirectory)
            completion(url, false, nil)
          } catch {
            completion(nil, false, error)
          }
        }
        return nil
      }
    }
    return provider
  }
  func rendered(_ snapshot: Capture) throws -> CGImage? {
    guard let item = item(id: snapshot.id) else {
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
        item(id: version.id)?.art == version.art
      } ?? true
    guard baselineValid, export.destination == destination(), linkReady(),
      item(id: export.item.id)?.art == export.item.art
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
    guard let item = item(id: snapshot.id) else { return }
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
    if let i = itemIndex(id: id) {
      items[i].shared = url
      try? library.save(items[i])
    }
    notify("Shared — link available in history")
  }
  func copy(_ snapshot: Capture, pasteboard: NSPasteboard = .general) {
    if notice == "Copied to clipboard" { notice = "" }
    guard let item = item(id: snapshot.id) else { return }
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
  nonisolated static func isReplaceUnsupportedError(_ error: Error) -> Bool {
    var current: NSError? = error as NSError
    var depth = 0
    while let nsError = current, depth < 4 {
      if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFeatureUnsupportedError {
        return true
      }
      if nsError.domain == NSPOSIXErrorDomain
        && (nsError.code == Int(POSIXErrorCode.ENOTSUP.rawValue)
          || nsError.code == Int(POSIXErrorCode.EOPNOTSUPP.rawValue)
          || nsError.code == Int(POSIXErrorCode.EXDEV.rawValue))
      {
        return true
      }
      current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
      depth += 1
    }
    return false
  }
  nonisolated static func replaceFileAtomically(
    at dest: URL,
    with temp: URL,
    fileManager fm: FileManager = .default,
    replace: (URL, URL) throws -> Void = { dest, temp in
      _ = try FileManager.default.replaceItemAt(
        dest, withItemAt: temp, backupItemName: nil, options: [])
    }
  ) throws {
    do {
      try replace(dest, temp)
    } catch where isReplaceUnsupportedError(error) {
      guard fm.isReadableFile(atPath: temp.path) else { throw error }
      if fm.fileExists(atPath: dest.path) {
        try fm.removeItem(at: dest)
      }
      try fm.moveItem(at: temp, to: dest)
    }
  }
  nonisolated static func copyFileAtomically(from source: URL, to dest: URL) throws {
    let fm = FileManager.default
    guard fm.isReadableFile(atPath: source.path),
      (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    else {
      throw Problem("Lumado can’t read the original file. Restore it or import it again.")
    }
    if fm.fileExists(atPath: dest.path) {
      let srcID = try? source.resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier
      let dstID = try? dest.resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier
      if let srcID, let dstID, srcID.isEqual(dstID) {
        return
      }
    }
    let temp = dest.deletingLastPathComponent().appendingPathComponent(
      ".\(dest.lastPathComponent).lumado-\(UUID().uuidString).tmp")
    defer { try? fm.removeItem(at: temp) }
    try fm.copyItem(at: source, to: temp)
    if fm.fileExists(atPath: dest.path) {
      try replaceFileAtomically(at: dest, with: temp, fileManager: fm)
    } else {
      do {
        try fm.moveItem(at: temp, to: dest)
      } catch CocoaError.fileWriteFileExists {
        try replaceFileAtomically(at: dest, with: temp, fileManager: fm)
      }
    }
  }
  func writeFile(for snapshot: Capture, to dest: URL, jpegQuality: Double? = nil) throws {
    guard let item = item(id: snapshot.id) else {
      throw Problem("This version was deleted.")
    }
    if item.image {
      if jpegQuality == nil, item.art == Artwork() {
        let original = library.original(item)
        if FileManager.default.isReadableFile(atPath: original.path),
          (try? original.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        {
          try Self.copyFileAtomically(from: original, to: dest)
          return
        }
      }
      guard let img = try rendered(item) else {
        throw Problem("Reopen the image to try again.")
      }
      try Raster.encode(img, jpeg: jpegQuality.map { CGFloat($0) }).write(
        to: dest, options: .atomic)
    } else {
      try Self.copyFileAtomically(from: library.original(item), to: dest)
    }
  }
  func save(_ snapshot: Capture, jpeg: Bool = false) {
    guard let item = item(id: snapshot.id) else { return }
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
      try writeFile(for: item, to: dest, jpegQuality: jpeg ? quality.doubleValue : nil)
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
