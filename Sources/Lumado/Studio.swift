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
  static let maxPixels = 100_000_000
  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let pngIEND: [UInt8] = [
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]
  private static let maxPreIDATChunks = 64

  private static let allowedDirectCopyExifKeys: Set<CFString> = [
    kCGImagePropertyExifColorSpace,
    kCGImagePropertyExifPixelXDimension,
    kCGImagePropertyExifPixelYDimension,
  ]

  private static let allowedDirectCopyTIFFKeys: Set<CFString> = [
    kCGImagePropertyTIFFOrientation,
    kCGImagePropertyTIFFResolutionUnit,
    kCGImagePropertyTIFFXResolution,
    kCGImagePropertyTIFFYResolution,
  ]

  private static let forbiddenDirectCopyPNGKeys: Set<CFString> = [
    kCGImagePropertyPNGAuthor,
    kCGImagePropertyPNGComment,
    kCGImagePropertyPNGCopyright,
    kCGImagePropertyPNGCreationTime,
    kCGImagePropertyPNGDescription,
    kCGImagePropertyPNGDisclaimer,
    kCGImagePropertyPNGSoftware,
    kCGImagePropertyPNGSource,
    kCGImagePropertyPNGTitle,
    kCGImagePropertyPNGWarning,
  ]

  private static func isValidChunkType(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Bool {
    func isLetter(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
    return isLetter(b0) && isLetter(b1) && isLetter(b2) && isLetter(b3)
  }

  private static func validatePNGStructure(
    totalSize: UInt64, readAt: (_ offset: UInt64, _ count: Int) -> [UInt8]?
  ) -> Bool {
    guard totalSize >= 45,
      let sig = readAt(0, 8), sig == pngSignature,
      let tail = readAt(totalSize - 12, 12), tail == pngIEND
    else { return false }
    var offset: UInt64 = 8
    var hasIHDR = false
    var chunks = 0
    while offset + 12 <= totalSize - 12 {
      chunks += 1
      if chunks > maxPreIDATChunks { return false }
      guard let header = readAt(offset, 8) else { return false }
      let len =
        (UInt64(header[0]) << 24) | (UInt64(header[1]) << 16) | (UInt64(header[2]) << 8)
        | UInt64(header[3])
      let t0 = header[4]
      let t1 = header[5]
      let t2 = header[6]
      let t3 = header[7]
      guard isValidChunkType(t0, t1, t2, t3), len <= (totalSize - 12) - offset - 12 else {
        return false
      }
      if offset == 8 {
        guard t0 == 0x49, t1 == 0x48, t2 == 0x44, t3 == 0x52, len == 13 else { return false }
        hasIHDR = true
      } else if t0 == 0x61, t1 == 0x63, t2 == 0x54, t3 == 0x4C {
        return false  // acTL (animated APNG)
      } else if t0 == 0x49, t1 == 0x44, t2 == 0x41, t3 == 0x54 {
        return hasIHDR && len > 0
      } else if t0 == 0x49, t1 == 0x45, t2 == 0x4E, t3 == 0x44 {
        return false  // IEND before IDAT
      }
      offset += 12 + len
    }
    return false
  }

  private static func validateDirectCopyablePNGSource(_ source: CGImageSource) -> Bool {
    guard CGImageSourceGetType(source) == UTType.png.identifier as CFString,
      CGImageSourceGetCount(source) == 1,
      CGImageSourceGetStatus(source) == .statusComplete,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maxPixels / height
    else { return false }
    if let orientation = props[kCGImagePropertyOrientation] as? Int, orientation != 1 {
      return false
    }
    // Reject PNGs carrying private/identifying metadata so ingest falls back to
    // Raster.load + Raster.encode, which strips GPS/EXIF/TIFF/IPTC/text metadata.
    if props[kCGImagePropertyGPSDictionary] != nil
      || props[kCGImagePropertyIPTCDictionary] != nil
      || props[kCGImagePropertyExifAuxDictionary] != nil
      || props[kCGImagePropertyMakerAppleDictionary] != nil
    {
      return false
    }
    if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
      exif.keys.contains(where: { !allowedDirectCopyExifKeys.contains($0) })
    {
      return false
    }
    if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
      if let orientation = tiff[kCGImagePropertyTIFFOrientation] as? Int, orientation != 1 {
        return false
      }
      if tiff.keys.contains(where: { !allowedDirectCopyTIFFKeys.contains($0) }) {
        return false
      }
    }
    if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
      png.keys.contains(where: { forbiddenDirectCopyPNGKeys.contains($0) })
    {
      return false
    }
    return true
  }

  /// Decode an in-memory image buffer (e.g. PNG pasteboard bytes) using the same 100 MP guard.
  static func loadImage(from data: Data, maxDimension: Int? = nil) throws -> CGImage {
    guard let file = CGImageSourceCreateWithData(data as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maxPixels / height,
      let result = CGImageSourceCreateThumbnailAtIndex(
        file, 0,
        [
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: maxDimension ?? max(width, height),
        ] as CFDictionary)
    else { throw Problem("Choose a readable image up to 100 megapixels.") }
    return result
  }

  /// Verify that an external PNG file is a regular, single-frame, upright, structurally intact PNG
  /// free of private metadata and within the pixel budget so it can be APFS-cloned without
  /// decoding and re-encoding.
  static func isDirectCopyablePNG(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let path = url.path
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 45 else {
      return false
    }
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    let validStructure = validatePNGStructure(totalSize: UInt64(st.st_size)) { offset, count in
      var buf = [UInt8](repeating: 0, count: count)
      let n = buf.withUnsafeMutableBytes { ptr -> ssize_t in
        pread(fd, ptr.baseAddress, count, off_t(offset))
      }
      return n == count ? buf : nil
    }
    guard validStructure, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return false
    }
    return validateDirectCopyablePNGSource(source)
  }

  /// Verify that in-memory PNG bytes (e.g. from the pasteboard) are a clean, single-frame,
  /// upright PNG free of private metadata so they can be stored without re-encoding.
  static func isDirectCopyablePNG(_ data: Data) -> Bool {
    let validStructure = data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
      return validatePNGStructure(totalSize: UInt64(raw.count)) { offset, count in
        let start = Int(offset)
        guard start + count <= raw.count else { return nil }
        return Array(UnsafeBufferPointer(start: base.advanced(by: start), count: count))
      }
    }
    guard validStructure, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      return false
    }
    return validateDirectCopyablePNGSource(source)
  }

  /// Fast O(1) structural check that a Lumado-managed original PNG file has a valid PNG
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

  private static func shouldFallbackReplace(_ error: Error) -> Bool {
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFeatureUnsupportedError {
      return true
    }
    if nsError.domain == NSPOSIXErrorDomain
      && [Int(ENOTSUP), Int(EOPNOTSUPP), Int(EXDEV), Int(EINVAL)].contains(nsError.code)
    {
      return true
    }
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
      return shouldFallbackReplace(underlying)
    }
    return false
  }

  private static func replaceFileAtomically(at dest: URL, with temp: URL, fileManager fm: FileManager)
    throws
  {
    do {
      _ = try fm.replaceItemAt(dest, withItemAt: temp)
    } catch {
      guard shouldFallbackReplace(error) else { throw error }
      try fm.removeItem(at: dest)
      try fm.moveItem(at: temp, to: dest)
    }
  }

  /// Atomically clones/copies `source` to `destination` using APFS copy-on-write
  /// (staging sibling + `moveItem`/`replaceItemAt`) with SMB/FUSE/exFAT/cross-volume fallback.
  static func atomicCopy(from source: URL, to destination: URL) throws {
    let fm = FileManager.default
    let srcPath = source.standardizedFileURL.resolvingSymlinksInPath()
    let dstPath = destination.standardizedFileURL.resolvingSymlinksInPath()
    if srcPath == dstPath { return }
    if fm.fileExists(atPath: dstPath.path) {
      let srcID = try? srcPath.resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier
      let dstID = try? dstPath.resourceValues(forKeys: [.fileResourceIdentifierKey])
        .fileResourceIdentifier
      if let srcID, let dstID, srcID.isEqual(dstID) { return }
    }
    let destDir = destination.deletingLastPathComponent()
    let staging = destDir.appendingPathComponent(
      ".\(destination.lastPathComponent).lumado-\(UUID().uuidString).tmp")
    defer { try? fm.removeItem(at: staging) }
    do {
      try fm.copyItem(at: source, to: staging)
      if fm.fileExists(atPath: destination.path) {
        try replaceFileAtomically(at: destination, with: staging, fileManager: fm)
      } else {
        do {
          try fm.moveItem(at: staging, to: destination)
        } catch CocoaError.fileWriteFileExists {
          try replaceFileAtomically(at: destination, with: staging, fileManager: fm)
        }
      }
    } catch {
      try? fm.removeItem(at: staging)
      try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }
  }
}

@MainActor final class Studio: ObservableObject {
  private struct IndexRequest {
    let id: String
    let art: Artwork?
    let hasArt: Bool
    let originalURL: URL
    let thumbURL: URL
    let forceThumbnail: Bool
    let debounce: Bool
    let token: UUID
    var image: CGImage?
  }

  private struct SearchCache {
    let query: String
    let revision: UInt64
    let results: [Capture]
  }

  private struct BaselineCache {
    let id: String
    let art: Artwork
    let image: CGImage
  }

  let library: Library
  @Published var items: [Capture] {
    didSet {
      itemsRevision &+= 1
      indexesValid = false
      recomputeFilteredItems()
    }
  }
  @Published private(set) var filteredItems: [Capture] = []
  @Published var selected: String?
  @Published var query = "" {
    didSet {
      if query != oldValue {
        recomputeFilteredItems()
      }
    }
  }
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
  @Published var comparing = false {
    didSet {
      if !comparing { comparedBaseline = nil }
    }
  }
  @Published var tool = Tool.arrow {
    willSet { if newValue != tool { flushPendingEdit(keepSelection: false) } }
  }
  @Published var color = Color(red: 1, green: 0.31, blue: 0.20)
  @Published var spotlightColor = Color(red: 1, green: 0.35, blue: 0.55)
  @Published var stroke: CGFloat = 4
  @Published var undoList = [Artwork]()
  @Published var redoList = [Artwork]()
  @Published var notice = ""
  @Published var failure: String?
  @Published var activeMark: Int? {
    willSet { if newValue != activeMark { flushPendingEdit(keepSelection: false) } }
  }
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
  private var indexQueue = [IndexRequest]()
  private var indexTokens = [String: UUID]()
  private var activeTokens = Set<UUID>()
  private var indexWaiters = [UUID: CheckedContinuation<Void, Never>]()
  private var indexWorker: Task<Void, Never>?
  private var activeIndexTask: Task<PrivacyScan?, Never>?
  private var activeIndexToken: UUID?
  private var thumbnailJobs = [String: Task<Void, Never>]()
  private var cleanupTask: Task<Void, Never>?

  private var itemsRevision: UInt64 = 0
  private var indexesValid = false
  private var indexByID = [String: Int]()
  private var groupIndices = [String: [Int]]()
  private var filteredSearchCache: SearchCache?
  private var quickQueryCache: SearchCache?
  private var comparedBaseline: BaselineCache?

  private var hydratedIDs = Set<String>()
  private var hasArtIDs = Set<String>()
  private var hasTextIDs = Set<String>()

  private var recentEncodedPNG: (id: String, data: Data)?
  private var selectionGeneration: UInt64 = 0
  private var selectionTask: Task<Void, Never>?
  var decodeImage: @Sendable (URL) throws -> CGImage = { try Raster.load($0) }

  // Pending-edit coordination between GPU DrawingView (arrow nudging) and ColorPicker drag restyle.
  var pendingMarkOverride: (captureID: String, index: Int, mark: Mark)?
  var onFlushPendingEdit: (() -> Void)?
  var onPendingMarkChanged: (() -> Void)?
  var restyleDebounceInterval: TimeInterval = 0.18
  private var pendingRestyle: (captureID: String, index: Int, mark: Mark)?
  nonisolated(unsafe) private var restyleWorkItem: DispatchWorkItem?
  var hasPendingRestyle: Bool { pendingRestyle != nil }

  // MARK: - Search & O(1) Lookup

  private func runSearch(_ searchQuery: String, previous: SearchCache?) -> SearchCache {
    if let previous, previous.revision == itemsRevision, previous.query == searchQuery {
      return previous
    }
    let results: [Capture]
    if let matchedIDs = try? library.searchIDs(matching: searchQuery) {
      if matchedIDs.isEmpty {
        results = []
      } else if matchedIDs.count * 4 < items.count {
        ensureIndexes()
        var matchedIndices = [Int]()
        matchedIndices.reserveCapacity(matchedIDs.count)
        for id in matchedIDs {
          if let idx = indexByID[id] {
            matchedIndices.append(idx)
          }
        }
        matchedIndices.sort()
        results = matchedIndices.map { items[$0] }
      } else {
        results = items.filter { matchedIDs.contains($0.id) }
      }
    } else {
      results = items.filter { $0.matches(searchQuery) }
    }
    return SearchCache(query: searchQuery, revision: itemsRevision, results: results)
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

  /// Hydrates a lightweight metadata row from SQLite (`details` blob) on demand,
  /// populating `art`, `text`, `suggestions`, and `scans[id]`.
  @discardableResult
  func ensureHydrated(id: String) -> Capture? {
    guard let idx = itemIndex(id: id) else { return nil }
    if hydratedIDs.contains(id) {
      let existing = items[idx]
      if scans[id] == nil, let saved = existing.suggestions {
        scans[id] = saved
      }
      return existing
    }
    if let full = try? library.loadFull(id: id) {
      hydratedIDs.insert(id)
      if full.art != Artwork() { hasArtIDs.insert(id) } else { hasArtIDs.remove(id) }
      if !full.text.isEmpty { hasTextIDs.insert(id) } else { hasTextIDs.remove(id) }
      if scans[id] == nil, let saved = full.suggestions {
        scans[id] = saved
      }
      if items[idx] != full {
        items[idx] = full
      }
      return full
    }
    return items[idx]
  }

  func hasRecognizedText(for item: Capture) -> Bool {
    !item.text.isEmpty || hasTextIDs.contains(item.id)
  }

  func copyRecognizedText(for snapshot: Capture) {
    guard let full = ensureHydrated(id: snapshot.id), !full.text.isEmpty else { return }
    copyString(full.text)
  }

  func hasArt(for item: Capture) -> Bool {
    if hydratedIDs.contains(item.id) {
      return item.art != Artwork()
    }
    return hasArtIDs.contains(item.id) || item.art != Artwork()
  }

  var current: Capture? {
    guard var live = selected.flatMap({ item(id: $0) }) else { return nil }
    if let pending = pendingMarkOverride, pending.captureID == live.id,
      live.art.marks.indices.contains(pending.index)
    {
      live.art.marks[pending.index] = pending.mark
    }
    return live
  }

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
    guard comparing, let live = ensureHydrated(id: previous.id) else {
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

  // MARK: - Styling & Debounced ColorPicker Restyle

  private func components(_ value: Color) -> [CGFloat] {
    let c = NSColor(value).usingColorSpace(.sRGB) ?? .systemRed
    return [c.redComponent, c.greenComponent, c.blueComponent]
  }

  var strokeColor: [CGFloat] { components(tool == .spotlight ? spotlightColor : color) }

  private var selectedMark: Mark? {
    guard tool == .select, let i = activeMark, let marks = current?.art.marks,
      marks.indices.contains(i)
    else { return nil }
    if let override = pendingMarkOverride, override.captureID == selected, override.index == i {
      return override.mark
    }
    return marks[i]
  }

  private func discardPendingRestyle() {
    restyleWorkItem?.cancel()
    restyleWorkItem = nil
    pendingRestyle = nil
  }

  private func scheduleRestyleFlush() {
    restyleWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.flushPendingRestyle(keepSelection: true)
      }
    }
    restyleWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + restyleDebounceInterval, execute: work)
  }

  func flushPendingRestyle(keepSelection: Bool = true) {
    restyleWorkItem?.cancel()
    restyleWorkItem = nil
    guard let pending = pendingRestyle else { return }
    pendingRestyle = nil
    if pendingMarkOverride?.captureID == pending.captureID
      && pendingMarkOverride?.index == pending.index
    {
      pendingMarkOverride = nil
    }
    guard selected == pending.captureID, var art = current?.art,
      art.marks.indices.contains(pending.index)
    else { return }
    if art.marks[pending.index] != pending.mark {
      art.marks[pending.index] = pending.mark
      edit(art)
    }
    if keepSelection && selected == pending.captureID {
      activeMark = pending.index
    }
  }

  func flushPendingEdit(keepSelection: Bool = true) {
    if pendingRestyle != nil {
      flushPendingRestyle(keepSelection: keepSelection)
    }
    if pendingMarkOverride != nil {
      onFlushPendingEdit?()
      if !keepSelection { activeMark = nil }
    }
  }

  func pinCurrent() {
    flushPendingEdit(keepSelection: true)
    if preview == nil { _ = ensureSelectedLoaded() }
    if let image = preview { onPin(image) }
  }

  private func restyle(_ change: (inout Mark) -> Void) {
    flushPendingEdit()
    guard let i = activeMark, var art = current?.art, art.marks.indices.contains(i) else { return }
    change(&art.marks[i])
    edit(art)
    activeMark = i
  }

  private func restyleColor(_ value: Color) {
    let rgb = components(value)
    guard let captureID = selected, let i = activeMark, let art = current?.art,
      art.marks.indices.contains(i)
    else { return }
    if art.marks[i].rgb == rgb && pendingRestyle == nil { return }
    if let pending = pendingRestyle, pending.captureID != captureID || pending.index != i {
      flushPendingRestyle(keepSelection: true)
    } else if pendingRestyle == nil {
      onFlushPendingEdit?()
    }
    guard selected == captureID, activeMark == i, let refreshed = current?.art,
      refreshed.marks.indices.contains(i)
    else { return }
    var updated = pendingRestyle?.mark ?? refreshed.marks[i]
    if updated.rgb == rgb { return }
    updated.rgb = rgb
    pendingRestyle = (captureID: captureID, index: i, mark: updated)
    pendingMarkOverride = (captureID: captureID, index: i, mark: updated)
    onPendingMarkChanged?()
    scheduleRestyleFlush()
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
        restyleColor(newValue)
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

  // MARK: - Init & Lifecycle

  init(at directory: URL, eagerSelect: Bool = true) throws {
    library = try Library(at: directory)
    let loaded = try library.loadMetadata()
    items = loaded.items
    filteredItems = loaded.items
    hasArtIDs = loaded.hasArtIDs
    hasTextIDs = loaded.hasTextIDs
    if eagerSelect, let first = items.first { select(first) }
    for item in items where item.image && item.indexed != true {
      index(item, nil, forceThumbnail: false, debounce: false, prioritize: false)
    }
  }

  deinit {
    restyleWorkItem?.cancel()
  }

  func ensureInitialSelection() {
    if selected == nil, let first = items.first {
      select(first)
    }
  }

  func flushPendingWrites() async {
    await library.flushPendingWrites()
  }

  func flushPendingWritesSync() {
    library.flushPendingWritesSync()
  }

  // MARK: - Selection (Sync & Generation-Cancelled Async)

  func select(_ snapshot: Capture, source: CGImage? = nil) {
    flushPendingEdit(keepSelection: false)
    guard let item = ensureHydrated(id: snapshot.id) else { return }
    selectionTask?.cancel()
    selectionTask = nil
    selectionGeneration &+= 1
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
      let image = try source ?? decodeImage(library.original(item))
      base = image
      preview = try item.art.render(image)
      if item.indexed == true {
        if let saved = item.suggestions {
          scans[item.id] = saved
        } else if scans[item.id] == nil && indexingJobs[item.id] == nil {
          index(item, preview, forceThumbnail: false, debounce: true, prioritize: true)
        }
      }
    } catch { failure = error.localizedDescription }
  }

  /// Interactive selection that updates `selected` immediately on `@MainActor`
  /// and decodes + renders the image off `@MainActor`. Rapid selections cancel
  /// prior in-flight decodes via a monotonic generation counter so stale
  /// completions can never clobber a newer selection.
  func selectAsync(_ snapshot: Capture) {
    flushPendingEdit(keepSelection: false)
    guard let item = ensureHydrated(id: snapshot.id) else { return }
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
    comparedBaseline = nil
    undoList = []
    redoList = []
    zoom = 1
    selected = item.id
    preview = nil
    base = nil
    notice = ""
    guard item.image else { return }
    let itemID = item.id
    let originalURL = library.originalURL(for: item)
    let art = item.art
    let decode = decodeImage
    let pendingWrites = library.pendingWrites
    selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
      guard !Task.isCancelled else { return }
      await pendingWrites.awaitWrite(for: originalURL)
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
            let latest = self.item(id: itemID)
          else { return }
          self.selectionTask = nil
          if self.base != nil && self.preview != nil { return }
          self.base = decoded
          if latest.art == art {
            self.preview = rendered
          } else {
            self.preview = try? latest.art.render(decoded)
          }
          if latest.indexed == true {
            if let saved = latest.suggestions {
              self.scans[latest.id] = saved
            } else if self.scans[latest.id] == nil && self.indexingJobs[latest.id] == nil {
              self.index(latest, self.preview, forceThumbnail: false, debounce: true, prioritize: true)
            }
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

  // MARK: - Unedited PNG Fast-Path Helpers

  func uneditedOriginalPNGURL(for snapshot: Capture) -> URL? {
    guard let item = item(id: snapshot.id),
      item.image, item.suffix.lowercased() == "png", !hasArt(for: item)
    else { return nil }
    let url = library.original(item)
    guard PNGFileFastPath.isValidPNGFile(at: url) else { return nil }
    return url
  }

  func uneditedOriginalPNGData(for snapshot: Capture) -> Data? {
    guard let item = item(id: snapshot.id),
      item.image, item.suffix.lowercased() == "png", !hasArt(for: item)
    else { return nil }
    if let pending = try? library.pendingWriteData(for: item) {
      recentEncodedPNG = (id: item.id, data: pending)
      return pending
    }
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

  // MARK: - Adding & Importing Captures

  private func nextVersion(for group: String, prior: Capture?) -> Int {
    ensureIndexes()
    let maxExisting =
      groupIndices[group]?.reduce(0) { max($0, items[$1].version) } ?? 0
    return max(maxExisting, prior?.version ?? 0) + 1
  }

  func add(
    _ image: CGImage, pngData: Data? = nil, title: String = "Screenshot", region: Region? = nil,
    prior: Capture? = nil, showPreview: Bool = true
  ) {
    do {
      let group = prior?.group ?? UUID().uuidString
      let version = nextVersion(for: group, prior: prior)
      let item = Capture(
        group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
      try library.save(item)
      hydratedIDs.insert(item.id)
      items.insert(item, at: 0)
      query = ""
      select(item, source: image)

      // Persist the original PNG off @MainActor behind a thread-safe pending-write barrier
      // so Studio.add returns in <0.5 ms while immediate copy/save/share/exit reuse the
      // single in-flight encode with zero double work and zero race conditions.
      let dest = library.originalURL(for: item)
      let itemID = item.id
      let preEncoded = pngData
      let handle = PendingCaptureWrite()
      let pendingWrites = library.pendingWrites
      let writeTask = Task.detached(priority: .userInitiated) { () throws -> Data in
        do {
          if handle.isCancelled {
            handle.complete(.failure(CancellationError()))
            pendingWrites.clear(url: dest, handle: handle)
            throw CancellationError()
          }
          let data: Data
          if let preEncoded {
            data = preEncoded
          } else {
            data = try autoreleasepool { try Raster.encode(image) }
          }
          if handle.isCancelled {
            handle.complete(.failure(CancellationError()))
            pendingWrites.clear(url: dest, handle: handle)
            throw CancellationError()
          }
          try data.write(to: dest, options: .atomic)
          if handle.isCancelled {
            try? FileManager.default.removeItem(at: dest)
            handle.complete(.failure(CancellationError()))
            pendingWrites.clear(url: dest, handle: handle)
            throw CancellationError()
          }
          handle.complete(.success(data))
          pendingWrites.clear(url: dest, handle: handle)
          return data
        } catch {
          handle.complete(.failure(error))
          pendingWrites.clear(url: dest, handle: handle)
          throw error
        }
      }
      pendingWrites.register(url: dest, task: writeTask, handle: handle)
      Task { @MainActor [weak self] in
        do {
          let data = try await writeTask.value
          guard let self, self.item(id: itemID) != nil else { return }
          self.recentEncodedPNG = (id: itemID, data: data)
        } catch is CancellationError {
          return
        } catch {
          guard let self, self.item(id: itemID) != nil else { return }
          self.failure = error.localizedDescription
        }
      }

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
    let version = nextVersion(for: group, prior: prior)
    let item = Capture(
      group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
    try library.store(item, source: url)
    do {
      let image = try Raster.load(library.originalURL(for: item))
      hydratedIDs.insert(item.id)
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
      if PNGFileFastPath.isDirectCopyablePNG(url) {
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
        if PNGFileFastPath.isDirectCopyablePNG(url) {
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
        hydratedIDs.insert(item.id)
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
          if PNGFileFastPath.isDirectCopyablePNG(url) {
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
        for cap in captures { self.hydratedIDs.insert(cap.id) }
        self.items.insert(contentsOf: captures.reversed(), at: 0)
        self.query = ""
        if let newest = captures.last {
          self.select(newest, source: staged.newestImage)
          if newest.image {
            self.index(
              newest, self.base, forceThumbnail: staged.newestThumbURL == nil, debounce: true,
              prioritize: true)
          }
        }
        for item in captures.dropLast() where item.image {
          self.index(item, nil, forceThumbnail: false, debounce: false, prioritize: false)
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

  // MARK: - Serial Off-Main Indexing Worker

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

        // Hydrate art only if this unindexed item has edits or is already hydrated.
        let resolvedArt: Artwork
        if let knownArt = request.art {
          guard let currentItem = self.item(id: request.id), currentItem.art == knownArt else {
            self.activeIndexToken = nil
            self.finishIndexToken(id: request.id, token: request.token)
            continue
          }
          resolvedArt = knownArt
        } else if request.hasArt {
          guard let hydrated = self.ensureHydrated(id: request.id) else {
            self.activeIndexToken = nil
            self.finishIndexToken(id: request.id, token: request.token)
            continue
          }
          resolvedArt = hydrated.art
        } else {
          guard self.item(id: request.id) != nil else {
            self.activeIndexToken = nil
            self.finishIndexToken(id: request.id, token: request.token)
            continue
          }
          resolvedArt = Artwork()
        }

        let localImage = request.image
        let originalURL = request.originalURL
        let thumbURL = request.thumbURL
        let forceThumbnail = request.forceThumbnail
        let itemID = request.id
        let pendingWrites = self.library.pendingWrites
        let thumbCache = self.library.thumbnailCache

        let work = Task.detached(priority: .utility) { () -> PrivacyScan? in
          guard !Task.isCancelled else { return nil }
          if localImage == nil {
            await pendingWrites.awaitWrite(for: originalURL)
          }
          guard !Task.isCancelled else { return nil }
          let frame: CGImage? = autoreleasepool {
            guard !Task.isCancelled else { return nil }
            let resolved: CGImage
            if let localImage {
              resolved = localImage
            } else {
              guard let loaded = try? Raster.load(originalURL),
                let rendered = try? resolvedArt.render(loaded)
              else { return nil }
              resolved = rendered
            }
            guard !Task.isCancelled else { return nil }
            if forceThumbnail || !FileManager.default.fileExists(atPath: thumbURL.path) {
              if let (thumbImg, cost) = try? Library.writeThumbnailReturningImage(
                image: resolved, to: thumbURL)
              {
                thumbCache.store(thumbImg, for: itemID, cost: cost)
              }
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
          let hydrated = self.ensureHydrated(id: request.id),
          hydrated.art == resolvedArt,
          let i = self.itemIndex(id: request.id)
        {
          self.scans[request.id] = result.suggestions
          var updated = hydrated
          updated.text = result.text
          updated.suggestions = result.suggestions
          updated.indexed = true
          if !updated.text.isEmpty {
            self.hasTextIDs.insert(updated.id)
          } else {
            self.hasTextIDs.remove(updated.id)
          }
          try? self.library.save(updated)
          self.items[i] = updated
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
    let thumbCache = library.thumbnailCache
    thumbnailJobs[id] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled, let self,
        let current = self.item(id: id),
        current.art == art
      else { return }
      await Task.detached(priority: .utility) {
        autoreleasepool {
          guard !Task.isCancelled else { return }
          if let (thumbImg, cost) = try? Library.writeThumbnailReturningImage(
            image: image, to: thumbURL)
          {
            thumbCache.store(thumbImg, for: id, cost: cost)
          }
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
    let isHydrated = hydratedIDs.contains(item.id)
    let request = IndexRequest(
      id: item.id,
      art: isHydrated ? item.art : nil,
      hasArt: hasArt(for: item),
      originalURL: library.originalURL(for: item),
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

  // MARK: - Editing, Renaming, Removal & Retention

  func edit(_ art: Artwork, record: Bool = true) {
    flushPendingEdit()
    guard let selected, let currentItem = ensureHydrated(id: selected),
      let i = itemIndex(id: selected), art != currentItem.art
    else { return }
    if base == nil { guard ensureSelectedLoaded() else { return } }
    guard let base else { return }
    do {
      dismissPreview()
      let previousArt = currentItem.art
      let rendered = try art.render(base)
      let needsRescan = Self.affectsTextOrPrivacy(previousArt, art)
      var item = currentItem
      item.art = art
      if item.art != Artwork() { hasArtIDs.insert(item.id) } else { hasArtIDs.remove(item.id) }
      if needsRescan {
        item.text = ""
        item.indexed = false
        item.suggestions = nil
        hasTextIDs.remove(item.id)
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
    flushPendingEdit()
    if let art = current?.art, let state = undoList.popLast() {
      redoList.append(art)
      edit(state, record: false)
    }
  }

  func redo() {
    flushPendingEdit()
    if let art = current?.art, let state = redoList.popLast() {
      undoList.append(art)
      edit(state, record: false)
    }
  }

  func deleteMark() {
    flushPendingEdit()
    guard var art = current?.art, let activeMark, art.marks.indices.contains(activeMark) else {
      return
    }
    art.marks.remove(at: activeMark)
    edit(art)
  }

  func rename(_ name: String) {
    guard let selected, let full = ensureHydrated(id: selected),
      let i = itemIndex(id: selected),
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    do {
      var item = full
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
      cancelIndexing(for: item.id)
      let wasSelected = selected == item.id
      scans[item.id] = nil
      hydratedIDs.remove(item.id)
      hasArtIDs.remove(item.id)
      hasTextIDs.remove(item.id)
      if recentEncodedPNG?.id == item.id { recentEncodedPNG = nil }
      if comparedBaseline?.id == item.id { comparedBaseline = nil }
      items.removeAll { $0.id == item.id }
      if wasSelected {
        selectionTask?.cancel()
        selectionTask = nil
        selectionGeneration &+= 1
        discardPendingRestyle()
        pendingMarkOverride = nil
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

  func inUseCaptureIDs(protectSelected: Bool = false) -> Set<String> {
    var protected = Set<String>()
    if let id = outgoing?.item.id { protected.insert(id) }
    if let id = outgoing?.earlier?.id { protected.insert(id) }
    if let id = captioning?.id { protected.insert(id) }
    if let id = pendingMarkOverride?.captureID { protected.insert(id) }
    if let id = pendingRestyle?.captureID { protected.insert(id) }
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
    for id in removedIDs {
      hydratedIDs.remove(id)
      hasArtIDs.remove(id)
      hasTextIDs.remove(id)
    }
    if let recentID = recentEncodedPNG?.id, removedIDs.contains(recentID) {
      recentEncodedPNG = nil
    }
    if let baselineID = comparedBaseline?.id, removedIDs.contains(baselineID) {
      comparedBaseline = nil
    }
    let wasSelected = selected.map { removedIDs.contains($0) } ?? false
    items.removeAll { removedIDs.contains($0.id) }
    if wasSelected {
      selectionTask?.cancel()
      selectionTask = nil
      selectionGeneration &+= 1
      discardPendingRestyle()
      pendingMarkOverride = nil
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

  // MARK: - Exporting, Dragging, Copying & Sharing

  func exported(_ snapshot: Capture) throws -> URL {
    if snapshot.id == selected { flushPendingEdit() }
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
    if !hasArt(for: item), let fastURL = uneditedOriginalPNGURL(for: item) {
      let dir = try MediaRetention.makeTemporaryExportDirectory()
      let url = dir.appendingPathComponent("Lumado-v\(item.version).png")
      do {
        try FileManager.default.copyItem(at: fastURL, to: url)
        return url
      } catch {
        try? FileManager.default.removeItem(at: dir)
        throw error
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

  /// Build a lazy NSItemProvider suitable for dragging a capture (rendered PNG with
  /// edits/redactions, or original MP4/GIF file) into chat windows, browsers, or Finder
  /// without doing any synchronous PNG encode or disk I/O at drag start.
  func dragProvider(for snapshot: Capture) -> NSItemProvider {
    let provider = NSItemProvider()
    guard let live = item(id: snapshot.id) else { return provider }
    provider.suggestedName = "\(live.title).\(live.image ? "png" : live.suffix)"
    let itemID = live.id
    let isImage = live.image
    let version = live.version
    let originalURL = library.originalURL(for: live)
    let isUneditedPNG = isImage && live.suffix.lowercased() == "png" && !hasArt(for: live)
    let pendingWrites = library.pendingWrites

    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
    ) { [weak self] completion in
      if !isImage {
        Task.detached(priority: .userInitiated) {
          await pendingWrites.awaitWrite(for: originalURL)
          let fm = FileManager.default
          if fm.isReadableFile(atPath: originalURL.path),
            (try? originalURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
          {
            completion(originalURL.dataRepresentation, nil)
          } else {
            completion(
              nil,
              Problem("Lumado can’t read the original file. Restore it or import it again."))
          }
        }
        return nil
      }

      if isUneditedPNG {
        Task.detached(priority: .userInitiated) {
          do {
            await pendingWrites.awaitWrite(for: originalURL)
            guard PNGFileFastPath.isValidPNGFile(at: originalURL) else {
              throw Problem("Reopen the image to try again.")
            }
            let dir = try MediaRetention.makeTemporaryExportDirectory()
            let url = dir.appendingPathComponent("Lumado-v\(version).png")
            do {
              try FileManager.default.copyItem(at: originalURL, to: url)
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

      Task { @MainActor [weak self] in
        guard let self, let currentItem = self.item(id: itemID) else {
          completion(nil, Problem("This version was deleted."))
          return
        }
        let imageToEncode: CGImage?
        do {
          imageToEncode = try self.rendered(currentItem)
        } catch {
          completion(nil, error)
          return
        }
        guard let imageToEncode else {
          completion(nil, Problem("Reopen the image to try again."))
          return
        }
        Task.detached(priority: .userInitiated) {
          do {
            let dir = try MediaRetention.makeTemporaryExportDirectory()
            let url = dir.appendingPathComponent("Lumado-v\(currentItem.version).png")
            do {
              try Raster.encode(imageToEncode).write(to: url, options: .atomic)
              completion(url.dataRepresentation, nil)
            } catch {
              try? FileManager.default.removeItem(at: dir)
              throw error
            }
          } catch {
            completion(nil, error)
          }
        }
      }
      return nil
    }

    if isImage {
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.png.identifier, visibility: .all
      ) { [weak self] completion in
        if isUneditedPNG {
          Task.detached(priority: .userInitiated) {
            do {
              await pendingWrites.awaitWrite(for: originalURL)
              if PNGFileFastPath.isValidPNGFile(at: originalURL),
                let data = try? Data(contentsOf: originalURL, options: .mappedIfSafe)
              {
                completion(data, nil)
              } else {
                let loaded = try Raster.load(originalURL)
                completion(try Raster.encode(loaded), nil)
              }
            } catch {
              completion(nil, error)
            }
          }
          return nil
        }

        Task { @MainActor [weak self] in
          guard let self, let currentItem = self.item(id: itemID) else {
            completion(nil, Problem("This version was deleted."))
            return
          }
          let imageToEncode: CGImage?
          do {
            imageToEncode = try self.rendered(currentItem)
          } catch {
            completion(nil, error)
            return
          }
          guard let imageToEncode else {
            completion(nil, Problem("Could not render image."))
            return
          }
          Task.detached(priority: .userInitiated) {
            do {
              completion(try Raster.encode(imageToEncode), nil)
            } catch {
              completion(nil, error)
            }
          }
        }
        return nil
      }
    }

    return provider
  }

  func rendered(_ snapshot: Capture) throws -> CGImage? {
    if snapshot.id == selected { flushPendingEdit() }
    guard let item = ensureHydrated(id: snapshot.id) else {
      throw Problem("This version was deleted.")
    }
    if item.id == selected, let preview { return preview }
    if item.id == selected, let base { return try item.art.render(base) }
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
        if copyIncludesBoth {
          exportPair(current, board: board)
        } else {
          copy(current, pasteboard: board)
        }
      }
    } catch { failure = error.localizedDescription }
  }

  func shareExport(_ export: Delivery) {
    flushPendingEdit()
    let baselineValid =
      export.earlier.map { version in
        ensureHydrated(id: version.id)?.art == version.art
      } ?? true
    guard baselineValid, export.destination == destination(), linkReady(),
      ensureHydrated(id: export.item.id)?.art == export.item.art
    else {
      failure = "Your destination or edits changed. Reopen Share to review the export."
      return
    }
    guard export.earlier != nil, export.image != nil else {
      share(export.item)
      return
    }
    let composite = Capture(
      group: UUID().uuidString, version: 1, title: "Before and After", suffix: "png")
    do {
      let folder = try MediaRetention.makeTemporaryExportDirectory()
      defer { try? FileManager.default.removeItem(at: folder) }
      let url = folder.appendingPathComponent("Before-and-After.png")
      try export.pngData().write(to: url, options: .atomic)
      onShare(url, composite)
    } catch { failure = error.localizedDescription }
  }

  func share(_ snapshot: Capture) {
    if snapshot.id == selected { flushPendingEdit() }
    guard let item = item(id: snapshot.id) else { return }
    do {
      if item.image && !hasArt(for: item), let fastURL = uneditedOriginalPNGURL(for: item) {
        onShare(fastURL, item)
        return
      }
      let file = try exported(item)
      onShare(file, item)
      if item.image { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }

  func shared(_ id: String, url: URL) {
    guard let full = ensureHydrated(id: id), let i = itemIndex(id: id) else { return }
    var updated = full
    updated.shared = url
    try? library.save(updated)
    items[i] = updated
    notify("Shared — link available in history")
  }

  func copy(_ snapshot: Capture, pasteboard: NSPasteboard = .general) {
    if notice == "Copied to clipboard" { notice = "" }
    if snapshot.id == selected { flushPendingEdit() }
    guard let item = item(id: snapshot.id) else { return }
    do {
      if item.image {
        let data: Data
        if let rawPNG = uneditedOriginalPNGData(for: item) {
          data = rawPNG
        } else {
          guard let img = try rendered(item) else {
            throw Problem("Reopen the image to try again.")
          }
          data = try Raster.encode(img)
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

  func writeFile(for snapshot: Capture, to dest: URL, jpegQuality: Double? = nil) throws {
    if snapshot.id == selected { flushPendingEdit() }
    guard let item = item(id: snapshot.id) else {
      throw Problem("This version was deleted.")
    }
    if item.image {
      if jpegQuality == nil, !hasArt(for: item), let fastURL = uneditedOriginalPNGURL(for: item) {
        try PNGFileFastPath.atomicCopy(from: fastURL, to: dest)
        return
      }
      guard let img = try rendered(item) else {
        throw Problem("Reopen the image to try again.")
      }
      try Raster.encode(img, jpeg: jpegQuality.map { CGFloat($0) }).write(
        to: dest, options: .atomic)
    } else {
      try PNGFileFastPath.atomicCopy(from: library.original(item), to: dest)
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
      ingest(files)
    } else if let pngData = pb.data(forType: .png), PNGFileFastPath.isDirectCopyablePNG(pngData),
      let cg = try? PNGFileFastPath.loadImage(from: pngData)
    {
      add(cg, pngData: pngData, title: "Pasted image", showPreview: false)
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
