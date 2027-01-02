import AppKit
import SQLite3
import UniformTypeIdentifiers

struct Region: Codable, Equatable {
  let display: CGDirectDisplayID
  let rect: CGRect  // normalized, bottom-left
}

struct Suggestion: Identifiable, Codable, Equatable {
  let id: UUID
  let category: String
  // Relative to the visible, already cropped raster, bottom-left.
  let rect: CGRect
  init(id: UUID = UUID(), category: String, rect: CGRect) {
    self.id = id
    self.category = category
    self.rect = rect
  }
  func mark(crop: CGRect, base: CGImage) -> Mark {
    let pixels = crop.imagePixels(in: base)
    let viewport = CGRect(
      x: pixels.minX / CGFloat(base.width), y: 1 - pixels.maxY / CGFloat(base.height),
      width: pixels.width / CGFloat(base.width), height: pixels.height / CGFloat(base.height))
    return Mark(
      kind: .redact,
      points: [viewport.point(rect.origin), viewport.point(CGPoint(x: rect.maxX, y: rect.maxY))])
  }
}

struct Capture: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var group: String
  var version: Int
  var created = Date()
  var title: String
  var suffix: String
  var region: Region?
  var art = Artwork()
  var text = ""
  var indexed: Bool?
  var shared: URL?
  var suggestions: [Suggestion]?
  var image: Bool { suffix == "png" }
  var movie: Bool { ["mp4", "mov", "m4v"].contains(suffix) }
  var filename: String { id + "." + suffix }
  var display: String { title + " (v" + String(version) + ")" }
  func matches(_ query: String) -> Bool {
    query.isEmpty || title.localizedCaseInsensitiveContains(query)
      || text.localizedCaseInsensitiveContains(query)
  }
}

/// Thread-safe barrier for background capture persistence (`Studio.add`).
/// Detached writers never hop to `@MainActor` before signaling, so synchronous
/// callers (`library.original`, `copy`, `deinit`, app termination) can wait
/// without risking deadlock.
final class PendingCaptureWrite: @unchecked Sendable {
  private let condition = NSCondition()
  private var finished = false
  private var result: Result<Data, Error>?
  private var cancelled = false

  func cancel() {
    condition.lock()
    cancelled = true
    condition.unlock()
  }

  var isCancelled: Bool {
    condition.lock()
    defer { condition.unlock() }
    return cancelled
  }

  func complete(_ value: Result<Data, Error>) {
    condition.lock()
    result = value
    finished = true
    condition.broadcast()
    condition.unlock()
  }

  func waitSync() throws -> Data {
    condition.lock()
    while !finished {
      condition.wait()
    }
    let res = result!
    condition.unlock()
    return try res.get()
  }
}

/// Process-wide, path-keyed registry of in-flight background PNG writes so even
/// a newly opened `Library` on the same directory observes pending writes and
/// detached tasks never capture the SQLite-owning `Library` instance.
final class PendingWriteCoordinator: @unchecked Sendable {
  static let shared = PendingWriteCoordinator()

  private let lock = NSLock()
  private var entries = [String: (task: Task<Data, Error>, handle: PendingCaptureWrite)]()

  private static func key(for url: URL) -> String {
    url.standardizedFileURL.path
  }

  func register(url: URL, task: Task<Data, Error>, handle: PendingCaptureWrite) {
    let path = Self.key(for: url)
    let previous: (task: Task<Data, Error>, handle: PendingCaptureWrite)? = lock.withLock {
      let old = entries[path]
      entries[path] = (task, handle)
      return old
    }
    previous?.handle.cancel()
    previous?.task.cancel()
  }

  func clear(url: URL, handle: PendingCaptureWrite) {
    let path = Self.key(for: url)
    lock.withLock {
      if entries[path]?.handle === handle {
        entries.removeValue(forKey: path)
      }
    }
  }

  func cancel(url: URL) {
    let path = Self.key(for: url)
    let entry: (task: Task<Data, Error>, handle: PendingCaptureWrite)? = lock.withLock {
      entries.removeValue(forKey: path)
    }
    entry?.handle.cancel()
    entry?.task.cancel()
  }

  func hasPending(url: URL) -> Bool {
    let path = Self.key(for: url)
    return lock.withLock { entries[path] != nil }
  }

  func waitDataSync(for url: URL) throws -> Data? {
    let path = Self.key(for: url)
    let handle: PendingCaptureWrite? = lock.withLock { entries[path]?.handle }
    guard let handle else { return nil }
    return try handle.waitSync()
  }

  func awaitWrite(for url: URL) async {
    let path = Self.key(for: url)
    let task: Task<Data, Error>? = lock.withLock { entries[path]?.task }
    if let task {
      _ = try? await task.value
    }
  }

  func waitIfPending(url: URL) {
    let path = Self.key(for: url)
    let handle: PendingCaptureWrite? = lock.withLock { entries[path]?.handle }
    if let handle {
      _ = try? handle.waitSync()
    }
  }

  func flushSync(in directory: URL) {
    let prefix = directory.standardizedFileURL.path + "/"
    let handles: [PendingCaptureWrite] = lock.withLock {
      entries.compactMap { $0.key.hasPrefix(prefix) ? $0.value.handle : nil }
    }
    for handle in handles {
      _ = try? handle.waitSync()
    }
  }

  func flush(in directory: URL) async {
    let prefix = directory.standardizedFileURL.path + "/"
    let tasks: [Task<Data, Error>] = lock.withLock {
      entries.compactMap { $0.key.hasPrefix(prefix) ? $0.value.task : nil }
    }
    for task in tasks {
      _ = try? await task.value
    }
  }
}

/// Thread-safe bounded `NSCache` wrapper for sidebar/QuickCapture thumbnails.
final class ThumbnailCache: @unchecked Sendable {
  private let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 200
    cache.totalCostLimit = 32 * 1024 * 1024
    return cache
  }()
  private let lock = NSLock()
  private var revisions = [String: UInt64]()
  private var keys = [String: NSString]()

  func image(for id: String, fileURL: URL) -> NSImage? {
    let key: NSString = lock.withLock {
      if let existing = keys[id] { return existing }
      let rev = revisions[id] ?? 0
      let created = "\(id)#\(rev)" as NSString
      keys[id] = created
      return created
    }
    if let cached = cache.object(forKey: key) {
      return cached
    }
    guard let loaded = NSImage(contentsOf: fileURL) else { return nil }
    let cost: Int
    if let rep = loaded.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
      cost = rep.pixelsWide * rep.pixelsHigh * 4
    } else {
      cost = max(1, Int(loaded.size.width * loaded.size.height) * 4)
    }
    lock.withLock {
      if keys[id] == key {
        cache.setObject(loaded, forKey: key, cost: cost)
      }
    }
    return loaded
  }

  func invalidate(for id: String) {
    lock.withLock {
      if let oldKey = keys.removeValue(forKey: id) {
        cache.removeObject(forKey: oldKey)
      }
      revisions[id, default: 0] &+= 1
    }
  }

  func store(_ image: NSImage, for id: String, cost: Int) {
    lock.withLock {
      if let oldKey = keys.removeValue(forKey: id) {
        cache.removeObject(forKey: oldKey)
      }
      let nextRev = (revisions[id] ?? 0) &+ 1
      revisions[id] = nextRev
      let newKey = "\(id)#\(nextRev)" as NSString
      keys[id] = newKey
      cache.setObject(image, forKey: newKey, cost: cost)
    }
  }
}

struct LibraryMetadataLoad {
  let items: [Capture]
  let hasArtIDs: Set<String>
  let hasTextIDs: Set<String>
}

final class Library {
  private static let schemaVersion: Int32 = 2
  let directory: URL
  private var db: OpaquePointer?
  private let fm = FileManager.default
  let thumbnailCache = ThumbnailCache()
  let pendingWrites = PendingWriteCoordinator.shared

  init(at url: URL) throws {
    directory = url
    try fm.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard sqlite3_open(url.appendingPathComponent("lumado.sqlite").path, &db) == SQLITE_OK else {
      throw Problem("Cannot open Lumado history. Check your storage permissions.")
    }
    try execute("PRAGMA journal_mode=WAL")
    try execute("PRAGMA busy_timeout=5000")
    // Keep `captures(id, details)` 100% schema-compatible with Lumado 1.0.x.
    // Compact relational metadata lives in `capture_meta` (zero BLOB pages on startup!)
    // and full-text trigram search lives in `captures_fts`.
    try execute("CREATE TABLE IF NOT EXISTS captures(id TEXT PRIMARY KEY, details BLOB NOT NULL)")
    let currentVersion = try queryInt("PRAGMA user_version")
    if currentVersion < Self.schemaVersion {
      try migrateToRelationalAndFTS5()
    } else {
      // Detect any out-of-band/raw-SQL inserts into `captures` (e.g. legacy WAL recovery)
      // in O(1) via SQLite count comparison and reconcile automatically.
      let rawCount = try queryInt64("SELECT COUNT(*) FROM captures")
      let metaCount = try queryInt64("SELECT COUNT(*) FROM capture_meta")
      if rawCount != metaCount {
        try migrateToRelationalAndFTS5()
      }
    }
  }

  deinit {
    flushPendingWritesSync()
    sqlite3_close(db)
  }

  private var failure: Problem { Problem("History error. " + String(cString: sqlite3_errmsg(db))) }

  private func execute(_ sql: String) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
    defer { sqlite3_finalize(statement) }
    var status = sqlite3_step(statement)
    while status == SQLITE_ROW { status = sqlite3_step(statement) }
    if status != SQLITE_DONE { throw failure }
  }

  private func queryInt(_ sql: String) throws -> Int32 {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw failure }
    return sqlite3_column_int(statement, 0)
  }

  private func queryInt64(_ sql: String) throws -> Int64 {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw failure }
    return sqlite3_column_int64(statement, 0)
  }

  private func migrateToRelationalAndFTS5() throws {
    try execute("BEGIN IMMEDIATE")
    do {
      try execute(
        """
        CREATE TABLE IF NOT EXISTS capture_meta(
          rowid INTEGER PRIMARY KEY,
          id TEXT UNIQUE NOT NULL,
          grp TEXT NOT NULL,
          version INTEGER NOT NULL,
          created REAL NOT NULL,
          title TEXT NOT NULL,
          suffix TEXT NOT NULL,
          indexed INTEGER,
          shared TEXT,
          has_art INTEGER NOT NULL,
          has_text INTEGER NOT NULL,
          region_display INTEGER,
          region_x REAL,
          region_y REAL,
          region_w REAL,
          region_h REAL
        )
        """)
      try execute("CREATE INDEX IF NOT EXISTS capture_meta_grp_idx ON capture_meta(grp)")
      try execute(
        """
        CREATE VIRTUAL TABLE IF NOT EXISTS captures_fts USING fts5(
          id UNINDEXED,
          title,
          body,
          tokenize='trigram'
        )
        """)
      try execute("DELETE FROM capture_meta")
      try execute("DELETE FROM captures_fts")

      var selectStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "SELECT rowid, details FROM captures", -1, &selectStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(selectStmt) }

      var metaStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db,
          """
          INSERT INTO capture_meta(
            rowid, id, grp, version, created, title, suffix, indexed, shared,
            has_art, has_text, region_display, region_x, region_y, region_w, region_h
          ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
          """, -1, &metaStmt, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(metaStmt) }

      var ftsStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "INSERT INTO captures_fts(rowid, id, title, body) VALUES (?,?,?,?)", -1, &ftsStmt,
          nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsStmt) }

      let decoder = JSONDecoder()
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

      while true {
        let step = sqlite3_step(selectStmt)
        if step == SQLITE_DONE { break }
        guard step == SQLITE_ROW, let ptr = sqlite3_column_blob(selectStmt, 1) else {
          throw failure
        }
        let rowid = sqlite3_column_int64(selectStmt, 0)
        let data = Data(bytes: ptr, count: Int(sqlite3_column_bytes(selectStmt, 1)))
        let item = try decoder.decode(Capture.self, from: data)

        sqlite3_reset(metaStmt)
        sqlite3_clear_bindings(metaStmt)
        sqlite3_bind_int64(metaStmt, 1, rowid)
        sqlite3_bind_text(metaStmt, 2, item.id, -1, copy)
        bindMetadataColumns(item, to: metaStmt, startIndex: 3, copy: copy)
        guard sqlite3_step(metaStmt) == SQLITE_DONE else { throw failure }

        sqlite3_reset(ftsStmt)
        sqlite3_clear_bindings(ftsStmt)
        sqlite3_bind_int64(ftsStmt, 1, rowid)
        sqlite3_bind_text(ftsStmt, 2, item.id, -1, copy)
        sqlite3_bind_text(ftsStmt, 3, item.title.precomposedStringWithCanonicalMapping, -1, copy)
        sqlite3_bind_text(ftsStmt, 4, item.text.precomposedStringWithCanonicalMapping, -1, copy)
        guard sqlite3_step(ftsStmt) == SQLITE_DONE else { throw failure }
      }

      try execute("PRAGMA user_version = \(Self.schemaVersion)")
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func bindMetadataColumns(
    _ item: Capture, to statement: OpaquePointer?, startIndex: Int32,
    copy: sqlite3_destructor_type
  ) {
    sqlite3_bind_text(statement, startIndex, item.group, -1, copy)
    sqlite3_bind_int64(statement, startIndex + 1, Int64(item.version))
    sqlite3_bind_double(statement, startIndex + 2, item.created.timeIntervalSinceReferenceDate)
    sqlite3_bind_text(statement, startIndex + 3, item.title, -1, copy)
    sqlite3_bind_text(statement, startIndex + 4, item.suffix, -1, copy)
    if let indexed = item.indexed {
      sqlite3_bind_int(statement, startIndex + 5, indexed ? 1 : 0)
    } else {
      sqlite3_bind_null(statement, startIndex + 5)
    }
    if let shared = item.shared {
      sqlite3_bind_text(statement, startIndex + 6, shared.absoluteString, -1, copy)
    } else {
      sqlite3_bind_null(statement, startIndex + 6)
    }
    sqlite3_bind_int(statement, startIndex + 7, item.art != Artwork() ? 1 : 0)
    sqlite3_bind_int(statement, startIndex + 8, !item.text.isEmpty ? 1 : 0)
    if let region = item.region {
      sqlite3_bind_int64(statement, startIndex + 9, Int64(region.display))
      sqlite3_bind_double(statement, startIndex + 10, Double(region.rect.origin.x))
      sqlite3_bind_double(statement, startIndex + 11, Double(region.rect.origin.y))
      sqlite3_bind_double(statement, startIndex + 12, Double(region.rect.size.width))
      sqlite3_bind_double(statement, startIndex + 13, Double(region.rect.size.height))
    } else {
      sqlite3_bind_null(statement, startIndex + 9)
      sqlite3_bind_null(statement, startIndex + 10)
      sqlite3_bind_null(statement, startIndex + 11)
      sqlite3_bind_null(statement, startIndex + 12)
      sqlite3_bind_null(statement, startIndex + 13)
    }
  }

  /// Fast startup read: scans only the compact `capture_meta` B-tree (zero `details`
  /// JSON decoding and zero OCR `text` strings retained in RAM).
  func loadMetadata() throws -> LibraryMetadataLoad {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        db,
        """
        SELECT id, grp, version, created, title, suffix, indexed, shared,
               has_art, has_text, region_display, region_x, region_y, region_w, region_h
        FROM capture_meta ORDER BY rowid DESC
        """, -1, &statement, nil) == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(statement) }

    var result = [Capture]()
    var hasArtIDs = Set<String>()
    var hasTextIDs = Set<String>()

    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE {
        return LibraryMetadataLoad(items: result, hasArtIDs: hasArtIDs, hasTextIDs: hasTextIDs)
      }
      guard status == SQLITE_ROW,
        let idPtr = sqlite3_column_text(statement, 0),
        let grpPtr = sqlite3_column_text(statement, 1),
        let titlePtr = sqlite3_column_text(statement, 4),
        let suffixPtr = sqlite3_column_text(statement, 5)
      else { throw failure }

      let id = String(cString: idPtr)
      let group = String(cString: grpPtr)
      let version = Int(sqlite3_column_int64(statement, 2))
      let created = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3))
      let title = String(cString: titlePtr)
      let suffix = String(cString: suffixPtr)
      let indexed: Bool? =
        sqlite3_column_type(statement, 6) == SQLITE_NULL
        ? nil : (sqlite3_column_int(statement, 6) != 0)
      let shared: URL? =
        sqlite3_column_type(statement, 7) == SQLITE_NULL
        ? nil : sqlite3_column_text(statement, 7).flatMap { URL(string: String(cString: $0)) }
      if sqlite3_column_int(statement, 8) != 0 { hasArtIDs.insert(id) }
      if sqlite3_column_int(statement, 9) != 0 { hasTextIDs.insert(id) }
      let region: Region?
      if sqlite3_column_type(statement, 10) != SQLITE_NULL {
        let display = CGDirectDisplayID(
          UInt32(truncatingIfNeeded: sqlite3_column_int64(statement, 10)))
        let rect = CGRect(
          x: sqlite3_column_double(statement, 11),
          y: sqlite3_column_double(statement, 12),
          width: sqlite3_column_double(statement, 13),
          height: sqlite3_column_double(statement, 14))
        region = Region(display: display, rect: rect)
      } else {
        region = nil
      }

      result.append(
        Capture(
          id: id, group: group, version: version, created: created, title: title, suffix: suffix,
          region: region, art: Artwork(), text: "", indexed: indexed, shared: shared,
          suggestions: nil))
    }
  }

  /// Hydrates the full `Capture` record (including `art`, `text`, and `suggestions`)
  /// by primary key.
  func loadFull(id: String) throws -> Capture? {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(db, "SELECT details FROM captures WHERE id=?", -1, &statement, nil)
        == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(statement) }
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(statement, 1, id, -1, copy)
    let status = sqlite3_step(statement)
    if status == SQLITE_DONE { return nil }
    guard status == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else {
      throw failure
    }
    let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
    return try JSONDecoder().decode(Capture.self, from: data)
  }

  /// Full load returning every `Capture` with complete `art`, `text`, and `suggestions`.
  /// Used by `LibraryMigration` and direct callers expecting full persisted structs.
  func load() throws -> [Capture] {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        db, "SELECT details FROM captures ORDER BY rowid DESC", -1, &statement, nil) == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(statement) }
    let decoder = JSONDecoder()
    var result = [Capture]()
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return result }
      guard status == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else {
        throw failure
      }
      let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
      result.append(try decoder.decode(Capture.self, from: data))
    }
  }

  /// Sub-millisecond case-insensitive substring search over `title` and OCR `text`
  /// backed by FTS5 `tokenize='trigram'`. Handles `< 3`-scalar queries and locale-sensitive
  /// edge cases cleanly so results match `Capture.matches(_:)`.
  func searchIDs(matching query: String) throws -> Set<String> {
    guard !query.isEmpty else { return [] }
    let normalized = query.precomposedStringWithCanonicalMapping
    let scalarCount = normalized.unicodeScalars.count
    let isASCII = normalized.utf8.allSatisfy { $0 < 0x80 }
    let lang = Locale.current.language.languageCode?.identifier
    let isTurkic = lang == "tr" || lang == "az" || lang == "trv"

    if isTurkic && normalized.utf8.contains(where: { $0 == 0x49 || $0 == 0x69 }) {
      return try scanFTSTableFallback(matching: query)
    }

    if scalarCount >= 3 {
      let escaped = normalized.replacingOccurrences(of: "\"", with: "\"\"")
      let matchExpr = "\"\(escaped)\""
      var statement: OpaquePointer?
      if sqlite3_prepare_v2(
        db, "SELECT id FROM captures_fts WHERE captures_fts MATCH ?", -1, &statement, nil)
        == SQLITE_OK
      {
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, matchExpr, -1, copy)
        var ids = Set<String>()
        var succeeded = true
        while true {
          let status = sqlite3_step(statement)
          if status == SQLITE_DONE { break }
          if status == SQLITE_ROW, let ptr = sqlite3_column_text(statement, 0) {
            ids.insert(String(cString: ptr))
          } else {
            succeeded = false
            break
          }
        }
        if succeeded { return ids }
      }
      return try scanFTSTableFallback(matching: query)
    }

    // 1-2 scalar queries (below trigram minimum length):
    if isASCII {
      let likeEscaped =
        normalized
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "%", with: "\\%")
        .replacingOccurrences(of: "_", with: "\\_")
      let pattern = "%\(likeEscaped)%"
      var statement: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db,
          "SELECT id FROM captures_fts WHERE title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\'",
          -1, &statement, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(statement) }
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      sqlite3_bind_text(statement, 1, pattern, -1, copy)
      sqlite3_bind_text(statement, 2, pattern, -1, copy)
      var ids = Set<String>()
      while true {
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return ids }
        guard status == SQLITE_ROW, let ptr = sqlite3_column_text(statement, 0) else {
          throw failure
        }
        ids.insert(String(cString: ptr))
      }
    }

    return try scanFTSTableFallback(matching: query)
  }

  private func scanFTSTableFallback(matching query: String) throws -> Set<String> {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(db, "SELECT id, title, body FROM captures_fts", -1, &statement, nil)
        == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(statement) }
    var ids = Set<String>()
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return ids }
      guard status == SQLITE_ROW, let idPtr = sqlite3_column_text(statement, 0) else {
        throw failure
      }
      let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
      let body = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
      if title.localizedCaseInsensitiveContains(query)
        || body.localizedCaseInsensitiveContains(query)
      {
        ids.insert(String(cString: idPtr))
      }
    }
  }

  // MARK: - Pending Background Write Barrier

  func pendingWriteData(for item: Capture) throws -> Data? {
    try pendingWrites.waitDataSync(for: originalURL(for: item))
  }

  func hasPendingWrite(for item: Capture) -> Bool {
    pendingWrites.hasPending(url: originalURL(for: item))
  }

  func flushPendingWritesSync() {
    pendingWrites.flushSync(in: directory)
  }

  func flushPendingWrites() async {
    await pendingWrites.flush(in: directory)
  }

  /// Pure URL path to a capture's original file (never blocks on pending writes).
  func originalURL(for item: Capture) -> URL {
    directory.appendingPathComponent(item.filename)
  }

  /// Barrier-safe URL to a capture's original file: ensures any in-flight background
  /// write for `item` has atomically landed on disk before returning.
  func original(_ item: Capture) -> URL {
    let url = originalURL(for: item)
    pendingWrites.waitIfPending(url: url)
    return url
  }

  func thumb(_ item: Capture) -> URL { directory.appendingPathComponent(item.id + "-thumb.png") }

  // MARK: - Bounded NSCache Thumbnails

  func thumbnailImage(for item: Capture) -> NSImage? {
    thumbnailCache.image(for: item.id, fileURL: thumb(item))
  }

  func invalidateThumbnail(for id: String) {
    thumbnailCache.invalidate(for: id)
  }

  func cacheThumbnailImage(_ image: NSImage, for id: String, cost: Int) {
    thumbnailCache.store(image, for: id, cost: cost)
  }

  // MARK: - Writes (captures + capture_meta + captures_fts)

  func save(_ item: Capture) throws {
    try saveBatch([item])
  }

  func saveBatch(_ captures: [Capture]) throws {
    guard !captures.isEmpty else { return }
    let encoder = JSONEncoder()
    let encoded = try captures.map { ($0, try encoder.encode($0)) }
    try execute("BEGIN IMMEDIATE")
    do {
      var lookupStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "SELECT rowid FROM captures WHERE id=?", -1, &lookupStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(lookupStmt) }

      var capUpdateStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "UPDATE captures SET details=? WHERE rowid=?", -1, &capUpdateStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(capUpdateStmt) }

      var capInsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "INSERT INTO captures(id, details) VALUES (?,?)", -1, &capInsertStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(capInsertStmt) }

      var metaUpsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db,
          """
          INSERT INTO capture_meta(
            rowid, id, grp, version, created, title, suffix, indexed, shared,
            has_art, has_text, region_display, region_x, region_y, region_w, region_h
          ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
          ON CONFLICT(rowid) DO UPDATE SET
            id=excluded.id, grp=excluded.grp, version=excluded.version, created=excluded.created,
            title=excluded.title, suffix=excluded.suffix, indexed=excluded.indexed,
            shared=excluded.shared, has_art=excluded.has_art, has_text=excluded.has_text,
            region_display=excluded.region_display, region_x=excluded.region_x,
            region_y=excluded.region_y, region_w=excluded.region_w, region_h=excluded.region_h
          """, -1, &metaUpsertStmt, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(metaUpsertStmt) }

      var ftsDeleteStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "DELETE FROM captures_fts WHERE rowid=?", -1, &ftsDeleteStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsDeleteStmt) }

      var ftsInsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "INSERT INTO captures_fts(rowid, id, title, body) VALUES (?,?,?,?)", -1,
          &ftsInsertStmt, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsInsertStmt) }

      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

      for (item, details) in encoded {
        sqlite3_reset(lookupStmt)
        sqlite3_clear_bindings(lookupStmt)
        sqlite3_bind_text(lookupStmt, 1, item.id, -1, copy)
        let lookupStep = sqlite3_step(lookupStmt)

        let rowid: Int64
        if lookupStep == SQLITE_ROW {
          rowid = sqlite3_column_int64(lookupStmt, 0)
          sqlite3_reset(capUpdateStmt)
          sqlite3_clear_bindings(capUpdateStmt)
          _ = details.withUnsafeBytes {
            sqlite3_bind_blob(capUpdateStmt, 1, $0.baseAddress, Int32($0.count), copy)
          }
          sqlite3_bind_int64(capUpdateStmt, 2, rowid)
          guard sqlite3_step(capUpdateStmt) == SQLITE_DONE else { throw failure }

          sqlite3_reset(ftsDeleteStmt)
          sqlite3_clear_bindings(ftsDeleteStmt)
          sqlite3_bind_int64(ftsDeleteStmt, 1, rowid)
          guard sqlite3_step(ftsDeleteStmt) == SQLITE_DONE else { throw failure }
        } else if lookupStep == SQLITE_DONE {
          sqlite3_reset(capInsertStmt)
          sqlite3_clear_bindings(capInsertStmt)
          sqlite3_bind_text(capInsertStmt, 1, item.id, -1, copy)
          _ = details.withUnsafeBytes {
            sqlite3_bind_blob(capInsertStmt, 2, $0.baseAddress, Int32($0.count), copy)
          }
          guard sqlite3_step(capInsertStmt) == SQLITE_DONE else { throw failure }
          rowid = sqlite3_last_insert_rowid(db)
        } else {
          throw failure
        }

        sqlite3_reset(metaUpsertStmt)
        sqlite3_clear_bindings(metaUpsertStmt)
        sqlite3_bind_int64(metaUpsertStmt, 1, rowid)
        sqlite3_bind_text(metaUpsertStmt, 2, item.id, -1, copy)
        bindMetadataColumns(item, to: metaUpsertStmt, startIndex: 3, copy: copy)
        guard sqlite3_step(metaUpsertStmt) == SQLITE_DONE else { throw failure }

        sqlite3_reset(ftsInsertStmt)
        sqlite3_clear_bindings(ftsInsertStmt)
        sqlite3_bind_int64(ftsInsertStmt, 1, rowid)
        sqlite3_bind_text(ftsInsertStmt, 2, item.id, -1, copy)
        sqlite3_bind_text(
          ftsInsertStmt, 3, item.title.precomposedStringWithCanonicalMapping, -1, copy)
        sqlite3_bind_text(
          ftsInsertStmt, 4, item.text.precomposedStringWithCanonicalMapping, -1, copy)
        guard sqlite3_step(ftsInsertStmt) == SQLITE_DONE else { throw failure }
      }

      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  // The library is shown in descending rowid order. Keep existing Lumado captures
  // first, then insert the older library in its original newest-first order.
  func insertEarlier(_ item: Capture) throws {
    try insertEarlierBatch([item])
  }

  func insertEarlierBatch(_ items: [Capture]) throws {
    guard !items.isEmpty else { return }
    let encoder = JSONEncoder()
    let encoded = try items.map { ($0, try encoder.encode($0)) }
    try execute("BEGIN IMMEDIATE")
    do {
      var minStatement: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "SELECT COALESCE(MIN(rowid), 1) FROM captures", -1, &minStatement, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(minStatement) }
      guard sqlite3_step(minStatement) == SQLITE_ROW else { throw failure }
      var nextRowID = sqlite3_column_int64(minStatement, 0) - 1

      var capInsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "INSERT INTO captures(rowid, id, details) VALUES (?,?,?)", -1, &capInsertStmt, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(capInsertStmt) }

      var metaInsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db,
          """
          INSERT INTO capture_meta(
            rowid, id, grp, version, created, title, suffix, indexed, shared,
            has_art, has_text, region_display, region_x, region_y, region_w, region_h
          ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
          """, -1, &metaInsertStmt, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(metaInsertStmt) }

      var ftsInsertStmt: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "INSERT INTO captures_fts(rowid, id, title, body) VALUES (?,?,?,?)", -1,
          &ftsInsertStmt, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsInsertStmt) }

      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for (item, details) in encoded {
        let rowid = nextRowID
        nextRowID -= 1

        sqlite3_reset(capInsertStmt)
        sqlite3_clear_bindings(capInsertStmt)
        sqlite3_bind_int64(capInsertStmt, 1, rowid)
        sqlite3_bind_text(capInsertStmt, 2, item.id, -1, copy)
        _ = details.withUnsafeBytes {
          sqlite3_bind_blob(capInsertStmt, 3, $0.baseAddress, Int32($0.count), copy)
        }
        guard sqlite3_step(capInsertStmt) == SQLITE_DONE else { throw failure }

        sqlite3_reset(metaInsertStmt)
        sqlite3_clear_bindings(metaInsertStmt)
        sqlite3_bind_int64(metaInsertStmt, 1, rowid)
        sqlite3_bind_text(metaInsertStmt, 2, item.id, -1, copy)
        bindMetadataColumns(item, to: metaInsertStmt, startIndex: 3, copy: copy)
        guard sqlite3_step(metaInsertStmt) == SQLITE_DONE else { throw failure }

        sqlite3_reset(ftsInsertStmt)
        sqlite3_clear_bindings(ftsInsertStmt)
        sqlite3_bind_int64(ftsInsertStmt, 1, rowid)
        sqlite3_bind_text(ftsInsertStmt, 2, item.id, -1, copy)
        sqlite3_bind_text(
          ftsInsertStmt, 3, item.title.precomposedStringWithCanonicalMapping, -1, copy)
        sqlite3_bind_text(
          ftsInsertStmt, 4, item.text.precomposedStringWithCanonicalMapping, -1, copy)
        guard sqlite3_step(ftsInsertStmt) == SQLITE_DONE else { throw failure }
      }
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  func store(_ item: Capture, data: Data? = nil, source: URL? = nil) throws {
    let dest = originalURL(for: item)
    if let data {
      try data.write(to: dest, options: .atomic)
    } else if let source {
      try fm.copyItem(at: source, to: dest)
    } else {
      throw Problem("Empty capture.")
    }
    do { try save(item) } catch {
      try? fm.removeItem(at: dest)
      throw error
    }
  }

  func thumbnail(_ item: Capture, image: CGImage) throws {
    if let (rendered, cost) = try Self.writeThumbnailReturningImage(image: image, to: thumb(item)) {
      cacheThumbnailImage(rendered, for: item.id, cost: cost)
    }
  }

  static func writeThumbnail(image: CGImage, to url: URL) throws {
    _ = try writeThumbnailReturningImage(image: image, to: url)
  }

  @discardableResult
  static func writeThumbnailReturningImage(image: CGImage, to url: URL) throws -> (NSImage, Int)? {
    let f = min(1, 160 / CGFloat(max(image.width, image.height)))
    let w = max(1, Int(CGFloat(image.width) * f))
    let h = max(1, Int(CGFloat(image.height) * f))
    guard
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let result = ctx.makeImage() else { return nil }
    try Raster.encode(result).write(to: url, options: .atomic)
    let rendered = NSImage(cgImage: result, size: NSSize(width: w, height: h))
    return (rendered, w * h * 4)
  }

  func remove(_ item: Capture) throws {
    pendingWrites.cancel(url: originalURL(for: item))
    invalidateThumbnail(for: item.id)
    for file in [originalURL(for: item), thumb(item)] where fm.fileExists(atPath: file.path) {
      try fm.removeItem(at: file)
    }
    try execute("BEGIN IMMEDIATE")
    do {
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

      var ftsDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "DELETE FROM captures_fts WHERE rowid=(SELECT rowid FROM captures WHERE id=?)", -1,
          &ftsDel, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsDel) }
      sqlite3_bind_text(ftsDel, 1, item.id, -1, copy)
      guard sqlite3_step(ftsDel) == SQLITE_DONE else { throw failure }

      var metaDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "DELETE FROM capture_meta WHERE id=?", -1, &metaDel, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(metaDel) }
      sqlite3_bind_text(metaDel, 1, item.id, -1, copy)
      guard sqlite3_step(metaDel) == SQLITE_DONE else { throw failure }

      var capDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "DELETE FROM captures WHERE id=?", -1, &capDel, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(capDel) }
      sqlite3_bind_text(capDel, 1, item.id, -1, copy)
      guard sqlite3_step(capDel) == SQLITE_DONE else { throw failure }

      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  /// Removes multiple captures from SQLite + metadata + FTS5 in a single transaction and returns
  /// their file URLs (originals and thumbnails) for caller-controlled unlinking.
  func removeBatch(_ items: [Capture]) throws -> [URL] {
    guard !items.isEmpty else { return [] }
    for item in items {
      pendingWrites.cancel(url: originalURL(for: item))
      invalidateThumbnail(for: item.id)
    }
    try execute("BEGIN IMMEDIATE")
    do {
      var ftsDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db, "DELETE FROM captures_fts WHERE rowid=(SELECT rowid FROM captures WHERE id=?)", -1,
          &ftsDel, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(ftsDel) }

      var metaDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "DELETE FROM capture_meta WHERE id=?", -1, &metaDel, nil)
          == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(metaDel) }

      var capDel: OpaquePointer?
      guard
        sqlite3_prepare_v2(db, "DELETE FROM captures WHERE id=?", -1, &capDel, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(capDel) }

      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for item in items {
        sqlite3_reset(ftsDel)
        sqlite3_clear_bindings(ftsDel)
        sqlite3_bind_text(ftsDel, 1, item.id, -1, copy)
        guard sqlite3_step(ftsDel) == SQLITE_DONE else { throw failure }

        sqlite3_reset(metaDel)
        sqlite3_clear_bindings(metaDel)
        sqlite3_bind_text(metaDel, 1, item.id, -1, copy)
        guard sqlite3_step(metaDel) == SQLITE_DONE else { throw failure }

        sqlite3_reset(capDel)
        sqlite3_clear_bindings(capDel)
        sqlite3_bind_text(capDel, 1, item.id, -1, copy)
        guard sqlite3_step(capDel) == SQLITE_DONE else { throw failure }
      }
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
    var files = [URL]()
    files.reserveCapacity(items.count * 2)
    for item in items {
      files.append(originalURL(for: item))
      files.append(thumb(item))
    }
    return files
  }
}
