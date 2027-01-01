import AppKit
import SwiftUI
import UniformTypeIdentifiers

private actor TextIndexer {
  static let shared = TextIndexer()
  func read(_ image: CGImage) -> PrivacyScan? {
    guard !Task.isCancelled else { return nil }
    return autoreleasepool { try? PrivacyScan.read(image) }
  }
  func readFromDisk(url: URL, thumbURL: URL, art: Artwork) -> PrivacyScan? {
    guard !Task.isCancelled else { return nil }
    return autoreleasepool {
      guard let base = try? Raster.load(url), let frame = try? art.render(base) else { return nil }
      try? Library.writeThumbnail(image: frame, to: thumbURL)
      guard !Task.isCancelled else { return nil }
      return try? PrivacyScan.read(frame)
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
    _ image: CGImage, pngData: Data? = nil, title: String = "Screenshot", region: Region? = nil,
    prior: Capture? = nil, showPreview: Bool = true
  ) {
    do {
      let group = prior?.group ?? UUID().uuidString
      let version = max(items.first { $0.group == group }?.version ?? 0, prior?.version ?? 0) + 1
      let item = Capture(
        group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
      try library.store(item, data: pngData ?? Raster.encode(image))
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
  private func addDirectPNG(
    _ url: URL, title: String = "Screenshot", region: Region? = nil, prior: Capture? = nil,
    showPreview: Bool = true
  ) throws {
    let group = prior?.group ?? UUID().uuidString
    let version = max(items.first { $0.group == group }?.version ?? 0, prior?.version ?? 0) + 1
    let item = Capture(
      group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
    try library.store(item, source: url)
    do {
      let image = try Raster.load(library.original(item))
      items.insert(item, at: 0)
      query = ""
      select(item, source: image)
      index(item, image)
      if showPreview { onPreview(item) }
    } catch {
      try? library.remove(item)
      throw error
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
    importRevision(of: item, from: url)
  }
  func importRevision(of item: Capture, from url: URL) {
    do {
      if Raster.isDirectCopyablePNG(url) {
        try addDirectPNG(url, region: item.region, prior: item, showPreview: false)
      } else {
        add(try Raster.load(url), region: item.region, prior: item, showPreview: false)
      }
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
        if Raster.isDirectCopyablePNG(url) {
          try addDirectPNG(url, title: title, showPreview: false)
        } else {
          add(try Raster.load(url), title: title, showPreview: false)
        }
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

  private enum StagedImport: Sendable {
    case success(index: Int, capture: Capture, fileURL: URL)
    case failure(index: Int, message: String)
  }

  private nonisolated static func stageImport(_ url: URL, index: Int, into directory: URL)
    -> StagedImport
  {
    autoreleasepool {
      do {
        let title = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image), ext != "gif",
          ext != "svg"
        {
          let item = Capture(group: UUID().uuidString, version: 1, title: title, suffix: "png")
          let dest = directory.appendingPathComponent(item.filename)
          if Raster.isDirectCopyablePNG(url) {
            try FileManager.default.copyItem(at: url, to: dest)
          } else {
            let image = try Raster.load(url)
            let encoded = try Raster.encode(image)
            try encoded.write(to: dest, options: .atomic)
          }
          return .success(index: index, capture: item, fileURL: dest)
        } else {
          guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw Problem("Choose a file instead of a folder.")
          }
          let item = Capture(
            group: UUID().uuidString, version: 1, title: title, suffix: ext.isEmpty ? "bin" : ext)
          let dest = directory.appendingPathComponent(item.filename)
          try FileManager.default.copyItem(at: url, to: dest)
          return .success(index: index, capture: item, fileURL: dest)
        }
      } catch {
        return .failure(index: index, message: error.localizedDescription)
      }
    }
  }

  @discardableResult
  func ingest(_ urls: [URL]) -> Task<Void, Never> {
    let valid = urls.filter(\.isFileURL)
    guard !valid.isEmpty else { return Task {} }
    if valid.count == 1 {
      ingest(valid[0])
      return Task {}
    }
    let directory = library.directory
    return Task { [weak self] in
      let staged = await Task.detached(priority: .userInitiated) {
        () -> (
          successes: [(index: Int, capture: Capture, fileURL: URL)],
          failures: [(index: Int, message: String)],
          newestImage: CGImage?,
          newestThumbURL: URL?
        ) in
        let results = await withTaskGroup(of: StagedImport.self) { group in
          let maxConcurrent = 4
          var nextIndex = 0
          var collected = [StagedImport]()
          collected.reserveCapacity(valid.count)
          while nextIndex < min(maxConcurrent, valid.count) {
            let i = nextIndex
            let url = valid[i]
            group.addTask { Studio.stageImport(url, index: i, into: directory) }
            nextIndex += 1
          }
          while let result = await group.next() {
            collected.append(result)
            if !Task.isCancelled && nextIndex < valid.count {
              let i = nextIndex
              let url = valid[i]
              group.addTask { Studio.stageImport(url, index: i, into: directory) }
              nextIndex += 1
            }
          }
          return collected
        }

        var successes = [(index: Int, capture: Capture, fileURL: URL)]()
        var failures = [(index: Int, message: String)]()
        for r in results {
          switch r {
          case .success(let index, let capture, let fileURL):
            successes.append((index, capture, fileURL))
          case .failure(let index, let message):
            failures.append((index, message))
          }
        }
        successes.sort { $0.index < $1.index }
        failures.sort { $0.index < $1.index }

        // Pre-decode only the single newest image off MainActor so selecting it is instant
        // and any corrupt-IDAT PNG at the end is rejected before committing.
        var newestImage: CGImage?
        var newestThumbURL: URL?
        while !Task.isCancelled, let last = successes.last, last.capture.image {
          let loaded: Result<CGImage, Error> = autoreleasepool {
            do {
              return .success(try Raster.load(last.fileURL))
            } catch {
              return .failure(error)
            }
          }
          switch loaded {
          case .success(let image):
            let thumb = directory.appendingPathComponent(last.capture.id + "-thumb.png")
            autoreleasepool { try? Library.writeThumbnail(image: image, to: thumb) }
            newestImage = image
            newestThumbURL = thumb
          case .failure(let error):
            try? FileManager.default.removeItem(at: last.fileURL)
            successes.removeLast()
            failures.append((last.index, error.localizedDescription))
            continue
          }
          break
        }
        failures.sort { $0.index < $1.index }
        return (successes, failures, newestImage, newestThumbURL)
      }.value

      guard let self, !Task.isCancelled else {
        for s in staged.successes { try? FileManager.default.removeItem(at: s.fileURL) }
        if let thumb = staged.newestThumbURL { try? FileManager.default.removeItem(at: thumb) }
        return
      }

      let captures = staged.successes.map(\.capture)
      if !captures.isEmpty {
        do {
          try self.library.saveBatch(captures)
        } catch {
          for s in staged.successes { try? FileManager.default.removeItem(at: s.fileURL) }
          if let thumb = staged.newestThumbURL { try? FileManager.default.removeItem(at: thumb) }
          self.failure = error.localizedDescription
          self.onOpen()
          return
        }
        self.items.insert(contentsOf: captures.reversed(), at: 0)
        self.query = ""
        if let newest = captures.last {
          self.select(newest, source: staged.newestImage)
          if newest.image {
            self.index(newest, self.base, writeThumbnail: staged.newestThumbURL == nil)
          }
        }
        for item in captures.dropLast() where item.image {
          self.index(item, nil)
        }
      }

      if !staged.failures.isEmpty {
        let first = staged.failures[0].message
        self.failure =
          staged.failures.count == 1
          ? first : "Couldn’t import \(staged.failures.count) files. \(first)"
      }
      self.onOpen()
    }
  }

  func ingest(providers: [NSItemProvider]) {
    guard !providers.isEmpty else { return }
    let group = DispatchGroup()
    let lock = NSLock()
    var resolved = [URL?](repeating: nil, count: providers.count)
    for (index, provider) in providers.enumerated() {
      group.enter()
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        if let url, url.isFileURL {
          lock.lock()
          resolved[index] = url
          lock.unlock()
        }
        group.leave()
      }
    }
    group.notify(queue: .main) { [weak self] in
      let urls = resolved.compactMap { $0 }
      guard !urls.isEmpty else { return }
      self?.ingest(urls)
    }
  }

  func index(_ item: Capture, _ image: CGImage?, writeThumbnail: Bool = true) {
    scans[item.id] = nil
    indexingJobs[item.id]?.cancel()
    if let image, writeThumbnail { try? library.thumbnail(item, image: image) }
    indexing = true
    let originalURL = library.original(item)
    let thumbURL = library.thumb(item)
    let art = item.art
    indexingJobs[item.id] = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      let result: PrivacyScan?
      if let image {
        result = await TextIndexer.shared.read(image)
      } else if art.marks.isEmpty {
        result = await TextIndexer.shared.readFromDisk(
          url: originalURL, thumbURL: thumbURL, art: art)
      } else {
        guard let frame = try? self?.rendered(item) else {
          self?.indexingJobs[item.id] = nil
          self?.indexing = self?.indexingJobs.isEmpty == false
          return
        }
        try? self?.library.thumbnail(item, image: frame)
        result = await TextIndexer.shared.read(frame)
      }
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
    guard let i = items.firstIndex(where: { $0.id == selected }), let base, art != items[i].art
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
      let currentItem = items.first(where: { $0.id == export.item.id }),
      currentItem.art == export.item.art
    else {
      failure = "Your destination or edits changed. Reopen Share to review the export."
      return
    }
    guard export.image != nil else {
      share(export.item)
      return
    }
    // A composite is a separate published asset, never an update to either version's link.
    let isComposite = export.earlier != nil
    let target =
      isComposite
      ? Capture(group: UUID().uuidString, version: 1, title: "Before and After", suffix: "png")
      : currentItem
    let fileName = isComposite ? "Before-and-After.png" : "Lumado-v\(currentItem.version).png"
    do {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "Lumado-" + UUID().uuidString)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: folder) }
      let url = folder.appendingPathComponent(fileName)
      try export.encodedPNG().write(to: url, options: .atomic)
      onShare(url, target)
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
      ingest(files)
    } else if let pngData = pb.data(forType: .png), Raster.isDirectCopyablePNG(pngData),
      let image = try? Raster.load(pngData)
    {
      add(image, pngData: pngData, title: "Pasted image", showPreview: false)
      onOpen()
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
