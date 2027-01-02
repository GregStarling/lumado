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

enum PNGFileFastPath {
  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let pngIEND: [UInt8] = [
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]

  /// Fast O(1) structural check that `url` is a readable regular file with a valid PNG
  /// signature and IEND trailer, without decoding pixels or reading the full file.
  static func isValidPNGFile(at url: URL) -> Bool {
    let fm = FileManager.default
    guard fm.isReadableFile(atPath: url.path),
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true,
      let size = values.fileSize, size >= 33
    else { return false }
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    guard let head = try? handle.read(upToCount: 8), head.count == 8,
      head.elementsEqual(pngSignature)
    else { return false }
    guard (try? handle.seek(toOffset: UInt64(size - 12))) != nil,
      let tail = try? handle.read(upToCount: 12), tail.count == 12,
      tail.elementsEqual(pngIEND)
    else { return false }
    return true
  }

  /// Atomically clones/copies `source` to `destination` using APFS copy-on-write
  /// (staging sibling + `moveItem`/`replaceItemAt`) with an atomic fallback for
  /// cross-volume or non-APFS destinations.
  static func atomicCopy(from source: URL, to destination: URL) throws {
    let fm = FileManager.default
    let destDir = destination.deletingLastPathComponent()
    let staging = destDir.appendingPathComponent(".lumado-copy-\(UUID().uuidString).tmp")
    do {
      try fm.copyItem(at: source, to: staging)
      if fm.fileExists(atPath: destination.path) {
        _ = try fm.replaceItemAt(destination, withItemAt: staging)
      } else {
        do {
          try fm.moveItem(at: staging, to: destination)
        } catch {
          _ = try fm.replaceItemAt(destination, withItemAt: staging)
        }
      }
    } catch {
      try? fm.removeItem(at: staging)
      try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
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
  var indexingJobs = [String: Task<Void, Never>]()
  private var recentEncodedPNG: (id: String, data: Data)?
  private var selectionGeneration: UInt64 = 0
  private var selectionTask: Task<Void, Never>?
  var decodeImage: @Sendable (URL) throws -> CGImage = { try Raster.load($0) }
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
    for item in items where item.image && item.indexed != true {
      index(item, nil)
    }
  }
  func select(_ snapshot: Capture, source: CGImage? = nil) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    selectionTask?.cancel()
    selectionTask = nil
    selectionGeneration &+= 1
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
      let image = try source ?? decodeImage(library.original(item))
      base = image
      preview = try item.art.render(image)
      if item.indexed == true, scans[item.id] == nil, indexingJobs[item.id] == nil {
        index(item, preview)
      }
    } catch { failure = error.localizedDescription }
  }

  /// Interactive selection that updates `selected` immediately on `@MainActor`
  /// and decodes + renders the image off `@MainActor`. Rapid selections cancel
  /// prior in-flight decodes via a monotonic generation counter so stale
  /// completions can never clobber a newer selection.
  func selectAsync(_ snapshot: Capture) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    selectionTask?.cancel()
    selectionTask = nil
    selectionGeneration &+= 1
    let generation = selectionGeneration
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
    let itemID = item.id
    let originalURL = library.original(item)
    let art = item.art
    let decode = decodeImage
    selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
      guard !Task.isCancelled else { return }
      do {
        let decoded = try decode(originalURL)
        guard !Task.isCancelled else { return }
        let rendered = try art.render(decoded)
        guard !Task.isCancelled else { return }
        await MainActor.run { [weak self] in
          guard let self,
            self.selectionGeneration == generation,
            self.selected == itemID,
            let latest = self.items.first(where: { $0.id == itemID })
          else { return }
          self.selectionTask = nil
          if self.base != nil && self.preview != nil { return }
          self.base = decoded
          if latest.art == art {
            self.preview = rendered
          } else {
            self.preview = try? latest.art.render(decoded)
          }
          if latest.indexed == true, self.scans[latest.id] == nil,
            self.indexingJobs[latest.id] == nil
          {
            self.index(latest, self.preview)
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        await MainActor.run { [weak self] in
          guard let self, self.selectionGeneration == generation, self.selected == itemID else {
            return
          }
          self.selectionTask = nil
          self.failure = error.localizedDescription
        }
      }
    }
  }

  /// Awaits any in-flight `selectAsync` load (used in tests and benchmarks).
  func waitForSelectionLoad() async {
    while let task = selectionTask {
      await task.value
      if selectionTask == nil { break }
    }
  }

  /// Synchronously materializes `base` and `preview` for the selected image if an
  /// async selection load is still in flight so user/test actions never fail or drop edits.
  @discardableResult
  func ensureSelectedLoaded() -> Bool {
    guard let item = current, item.image else { return false }
    if base != nil && preview != nil { return true }
    selectionTask?.cancel()
    selectionTask = nil
    selectionGeneration &+= 1
    do {
      let decoded = try base ?? decodeImage(library.original(item))
      base = decoded
      preview = try item.art.render(decoded)
      return true
    } catch {
      failure = error.localizedDescription
      return false
    }
  }

  /// Returns the readable original PNG file URL when `item` is an unedited PNG capture.
  func uneditedOriginalPNGURL(for item: Capture) -> URL? {
    guard item.image, item.suffix.lowercased() == "png", item.art == Artwork() else { return nil }
    let url = library.original(item)
    guard PNGFileFastPath.isValidPNGFile(at: url) else { return nil }
    return url
  }

  /// Returns raw PNG bytes directly (without re-encoding) when `item` is an unedited PNG capture.
  func uneditedOriginalPNGData(for item: Capture) -> Data? {
    guard item.image, item.suffix.lowercased() == "png", item.art == Artwork() else { return nil }
    if let cached = recentEncodedPNG, cached.id == item.id {
      return cached.data
    }
    guard let url = uneditedOriginalPNGURL(for: item) else { return nil }
    return try? Data(contentsOf: url, options: .mappedIfSafe)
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
      let encoded = try Raster.encode(image)
      try library.store(item, data: encoded)
      items.insert(item, at: 0)
      query = ""
      select(item, source: image)
      index(item, image)
      if showPreview {
        recentEncodedPNG = (item.id, encoded)
        defer { recentEncodedPNG = nil }
        onPreview(item)
      }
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
      if let i = self.items.firstIndex(where: { $0.id == item.id }), let result {
        self.scans[item.id] = result.suggestions
        self.items[i].text = result.text
        self.items[i].indexed = true
        try? self.library.save(self.items[i])
      }
    }
  }
  func edit(_ art: Artwork, record: Bool = true) {
    guard let i = items.firstIndex(where: { $0.id == selected }), art != items[i].art
    else { return }
    if base == nil { guard ensureSelectedLoaded() else { return } }
    guard let base else { return }
    do {
      recentEncodedPNG = nil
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
      indexingJobs[item.id]?.cancel()
      indexingJobs[item.id] = nil
      indexing = !indexingJobs.isEmpty
      let wasSelected = selected == item.id
      if recentEncodedPNG?.id == item.id { recentEncodedPNG = nil }
      scans[item.id] = nil
      items.removeAll { $0.id == item.id }
      if wasSelected {
        selectionTask?.cancel()
        selectionTask = nil
        selectionGeneration &+= 1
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
    let wasSelected = selected.map { removedIDs.contains($0) } ?? false
    if let cached = recentEncodedPNG, removedIDs.contains(cached.id) { recentEncodedPNG = nil }
    items.removeAll { removedIDs.contains($0.id) }
    if wasSelected {
      selectionTask?.cancel()
      selectionTask = nil
      selectionGeneration &+= 1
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
    guard let item = items.first(where: { $0.id == snapshot.id }) else {
      throw Problem("This version was deleted.")
    }
    if !item.image {
      let file = library.original(item)
      guard FileManager.default.isReadableFile(atPath: file.path),
        (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { throw Problem("Lumado can’t read the original file. Restore it or import it again.") }
      return file
    }
    if let rawURL = uneditedOriginalPNGURL(for: item) {
      let dir = try MediaRetention.makeTemporaryExportDirectory()
      let url = dir.appendingPathComponent("Lumado-v\(item.version).png")
      do {
        try FileManager.default.copyItem(at: rawURL, to: url)
        return url
      } catch {
        try? FileManager.default.removeItem(at: dir)
      }
    }
    guard let img = try rendered(item) else { throw Problem("Reopen the image to try again.") }
    let dir = try MediaRetention.makeTemporaryExportDirectory()
    let url = dir.appendingPathComponent("Lumado-v\(item.version).png")
    do {
      try Raster.encode(img).write(to: url, options: .atomic)
      return url
    } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }

  /// Build an NSItemProvider suitable for dragging a capture (rendered PNG with
  /// edits/redactions, or original MP4/GIF file) into chat windows, browsers, or Finder.
  /// File cloning, rendering, and PNG encoding are deferred off `@MainActor` until drop.
  func dragProvider(for snapshot: Capture) -> NSItemProvider {
    let item = items.first(where: { $0.id == snapshot.id }) ?? snapshot
    let provider = NSItemProvider()
    provider.suggestedName = "\(item.title).\(item.image ? "png" : item.suffix)"
    let originalURL = library.original(item)
    if !item.image {
      let isReadable = FileManager.default.isReadableFile(atPath: originalURL.path)
        && ((try? originalURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true)
      if isReadable {
        provider.registerDataRepresentation(
          forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
        ) { completion in
          completion(originalURL.dataRepresentation, nil)
          return nil
        }
      }
      return provider
    }
    let fastPNG = uneditedOriginalPNGURL(for: item)
    let cachedPreview = (item.id == selected) ? preview : nil
    let art = item.art
    let version = item.version
    let decode = decodeImage
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
    ) { completion in
      Task.detached(priority: .userInitiated) {
        do {
          if let fastPNG, PNGFileFastPath.isValidPNGFile(at: fastPNG) {
            let dir = try MediaRetention.makeTemporaryExportDirectory()
            let url = dir.appendingPathComponent("Lumado-v\(version).png")
            do {
              try FileManager.default.copyItem(at: fastPNG, to: url)
              completion(url.dataRepresentation, nil)
              return
            } catch {
              try? FileManager.default.removeItem(at: dir)
            }
          }
          let img = try cachedPreview ?? art.render(decode(originalURL))
          let dir = try MediaRetention.makeTemporaryExportDirectory()
          let url = dir.appendingPathComponent("Lumado-v\(version).png")
          do {
            try Raster.encode(img).write(to: url, options: .atomic)
            completion(url.dataRepresentation, nil)
          } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
          }
        } catch {
          completion(nil, error)
        }
      }
      return nil
    }
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.png.identifier, visibility: .all
    ) { completion in
      Task.detached(priority: .userInitiated) {
        do {
          if let fastPNG, PNGFileFastPath.isValidPNGFile(at: fastPNG),
            let data = try? Data(contentsOf: fastPNG, options: .mappedIfSafe)
          {
            completion(data, nil)
            return
          }
          let img = try cachedPreview ?? art.render(decode(originalURL))
          completion(try Raster.encode(img), nil)
        } catch {
          completion(nil, error)
        }
      }
      return nil
    }
    return provider
  }
  func rendered(_ snapshot: Capture) throws -> CGImage? {
    guard let item = items.first(where: { $0.id == snapshot.id }) else {
      throw Problem("This version was deleted.")
    }
    if item.id == selected, let preview { return preview }
    return try item.art.render(decodeImage(library.original(item)))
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
      let folder = try MediaRetention.makeTemporaryExportDirectory()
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
      if item.image {
        let data: Data
        if let fast = uneditedOriginalPNGData(for: item) {
          data = fast
        } else if let img = try rendered(item) {
          data = try Raster.encode(img)
        } else {
          throw Problem("Reopen the image to try again.")
        }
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
  func writeExport(of snapshot: Capture, to dest: URL, jpegQuality: CGFloat? = nil) throws {
    guard let item = items.first(where: { $0.id == snapshot.id }) else {
      throw Problem("This version was deleted.")
    }
    if item.image {
      if jpegQuality == nil, let rawURL = uneditedOriginalPNGURL(for: item) {
        try PNGFileFastPath.atomicCopy(from: rawURL, to: dest)
        return
      }
      guard let img = try rendered(item) else {
        throw Problem("Reopen the image to try again.")
      }
      try Raster.encode(img, jpeg: jpegQuality).write(to: dest, options: .atomic)
    } else {
      try PNGFileFastPath.atomicCopy(from: library.original(item), to: dest)
    }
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
      try writeExport(of: item, to: dest, jpegQuality: jpeg ? quality.doubleValue : nil)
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
