import AppKit
import SQLite3
import UniformTypeIdentifiers

struct Region: Codable, Equatable {
  let display: CGDirectDisplayID
  let rect: CGRect  // normalized, bottom-left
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
  var image: Bool { suffix == "png" }
  var movie: Bool { ["mp4", "mov", "m4v"].contains(suffix) }
  var filename: String { id + "." + suffix }
  var display: String { title + " (v" + String(version) + ")" }
  func matches(_ query: String) -> Bool {
    guard !query.isEmpty else { return true }
    return SearchQuery(query).matches(self)
  }
}

private final class ASCIIFastPathLocaleCache: @unchecked Sendable {
  static let shared = ASCIIFastPathLocaleCache()
  private let lock = NSLock()
  private var cached: Bool?
  private init() {
    NotificationCenter.default.addObserver(
      forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil
    ) { [weak self] _ in
      self?.lock.withLock { self?.cached = nil }
    }
  }
  var currentSupported: Bool {
    lock.withLock {
      if let cached { return cached }
      let value = Capture.SearchQuery.supportsASCIIFastPath(for: .current)
      cached = value
      return value
    }
  }
}

extension Capture {
  /// Precompiled, Unicode-safe search query with an ASCII UTF-8 fast-path.
  /// Stores zero extra state on `Capture`; falls back transparently to
  /// `localizedCaseInsensitiveContains` whenever special non-ASCII bytes or
  /// locale-sensitive case-folding (Turkish/Azeri/Taroko) are involved.
  struct SearchQuery {
    private enum ScanOutcome {
      case matched
      case noMatchPureASCII
      case needsUnicodeFallback
    }

    let raw: String
    private let locale: Locale?
    private let asciiLowerBytes: [UInt8]?

    var usesASCIIFastPath: Bool { asciiLowerBytes != nil }

    static func supportsASCIIFastPath(for locale: Locale) -> Bool {
      let lang = locale.language.languageCode?.identifier
      return lang != "tr" && lang != "az" && lang != "trv"
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
      (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 32) : byte
    }

    /// Empirically verified 3-byte UTF-8 punctuation and arrows that never match
    /// any ASCII sequence and never combine with a preceding ASCII base scalar:
    /// U+2010...U+2027 (dashes, smart quotes, bullet, ellipsis),
    /// U+2030...U+205E (general punctuation), U+2190...U+21FF (arrows).
    @inline(__always)
    private static func isSafePunctuation3Byte(_ buf: UnsafeBufferPointer<UInt8>, at i: Int) -> Bool {
      guard i &+ 2 < buf.count, buf[i] == 0xE2 else { return false }
      let b1 = buf[i &+ 1]
      let b2 = buf[i &+ 2]
      if b1 == 0x80 {
        return (b2 >= 0x90 && b2 <= 0xA7) || (b2 >= 0xB0 && b2 <= 0xBF)
      }
      if b1 == 0x81 {
        return b2 >= 0x80 && b2 <= 0x9E
      }
      if b1 == 0x86 {
        return b2 >= 0x90 && b2 <= 0xBF
      }
      if b1 == 0x87 {
        return b2 >= 0x80 && b2 <= 0xBF
      }
      return false
    }

    init(_ raw: String, locale: Locale? = nil) {
      self.raw = raw
      self.locale = locale
      let localeOK =
        locale.map { Self.supportsASCIIFastPath(for: $0) }
        ?? ASCIIFastPathLocaleCache.shared.currentSupported
      guard !raw.isEmpty, localeOK else {
        self.asciiLowerBytes = nil
        return
      }
      var lowered = [UInt8]()
      lowered.reserveCapacity(raw.utf8.count)
      for b in raw.utf8 {
        if b >= 0x80 {
          self.asciiLowerBytes = nil
          return
        }
        lowered.append(Self.asciiLower(b))
      }
      self.asciiLowerBytes = lowered
    }

    func canNarrow(from previousQuery: String) -> Bool {
      guard !previousQuery.isEmpty, let currentBytes = asciiLowerBytes else { return false }
      let prevUTF8 = previousQuery.utf8
      guard prevUTF8.count <= currentBytes.count else { return false }
      var i = 0
      for b in prevUTF8 {
        if b >= 0x80 || Self.asciiLower(b) != currentBytes[i] { return false }
        i &+= 1
      }
      return true
    }

    func matches(_ capture: Capture) -> Bool {
      evaluate(capture).matched
    }

    func evaluate(_ capture: Capture) -> (matched: Bool, hasSpecialNonASCII: Bool) {
      guard !raw.isEmpty else { return (true, false) }
      guard let needle = asciiLowerBytes else {
        return (containsLocalized(capture.title) || containsLocalized(capture.text), false)
      }
      return needle.withUnsafeBufferPointer { needleBuf in
        var hasSpecial = false
        switch scanUTF8(capture.title, needle: needleBuf) {
        case .matched:
          return (true, false)
        case .noMatchPureASCII:
          break
        case .needsUnicodeFallback:
          hasSpecial = true
          if containsLocalized(capture.title) { return (true, true) }
        }
        switch scanUTF8(capture.text, needle: needleBuf) {
        case .matched:
          return (true, hasSpecial)
        case .noMatchPureASCII:
          return (false, hasSpecial)
        case .needsUnicodeFallback:
          return (containsLocalized(capture.text), true)
        }
      }
    }

    private func containsLocalized(_ string: String) -> Bool {
      if let locale {
        return string.range(of: raw, options: [.caseInsensitive], locale: locale) != nil
      }
      return string.localizedCaseInsensitiveContains(raw)
    }

    private func scanUTF8(_ haystack: String, needle: UnsafeBufferPointer<UInt8>) -> ScanOutcome {
      haystack.utf8.withContiguousStorageIfAvailable { buf -> ScanOutcome in
        let hCount = buf.count
        let nCount = needle.count
        let n0 = needle[0]
        let n0Upper = (n0 >= 0x61 && n0 <= 0x7A) ? (n0 &- 32) : n0
        let lastStart = hCount &- nCount
        var sawSpecialNonASCII = false
        var i = 0
        while i < hCount {
          let b = buf[i]
          if b >= 0x80 {
            if Self.isSafePunctuation3Byte(buf, at: i) {
              i &+= 3
            } else {
              sawSpecialNonASCII = true
              i &+= 1
            }
            continue
          }
          if i <= lastStart && (b == n0 || b == n0Upper) {
            var j = 1
            while j < nCount {
              if Self.asciiLower(buf[i &+ j]) != needle[j] { break }
              j &+= 1
            }
            if j == nCount {
              let after = i &+ nCount
              if after == hCount || buf[after] < 0x80 || Self.isSafePunctuation3Byte(buf, at: after)
              {
                return .matched
              }
              // Immediately followed by a non-ASCII scalar (e.g. NFD combining accent):
              // defer to Foundation so `e\u{0301}` never falsely matches ASCII `e`.
              sawSpecialNonASCII = true
            }
          }
          i &+= 1
        }
        return sawSpecialNonASCII ? .needsUnicodeFallback : .noMatchPureASCII
      } ?? .needsUnicodeFallback
    }
  }
}

final class Library {
  let directory: URL
  private var db: OpaquePointer?
  private let fm = FileManager.default
  private let thumbCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 200
    cache.totalCostLimit = 32 * 1024 * 1024
    return cache
  }()
  private let thumbLock = NSLock()
  private var thumbRevisions = [String: UInt64]()
  private var thumbKeys = [String: NSString]()
  init(at url: URL) throws {
    directory = url
    try fm.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard sqlite3_open(url.appendingPathComponent("lumado.sqlite").path, &db) == SQLITE_OK else {
      throw Problem("Cannot open Lumado history. Check your storage permissions.")
    }
    try execute("PRAGMA journal_mode=WAL")
    try execute("CREATE TABLE IF NOT EXISTS captures(id TEXT PRIMARY KEY, details BLOB NOT NULL)")
  }
  deinit { sqlite3_close(db) }
  private func execute(_ sql: String, id: String? = nil, details: Data? = nil) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
    defer { sqlite3_finalize(statement) }
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    if let id { sqlite3_bind_text(statement, 1, id, -1, copy) }
    if let details {
      _ = details.withUnsafeBytes {
        sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), copy)
      }
    }
    var status = sqlite3_step(statement)
    while status == SQLITE_ROW { status = sqlite3_step(statement) }
    if status != SQLITE_DONE { throw failure }
  }
  private var failure: Problem { Problem("History error. " + String(cString: sqlite3_errmsg(db))) }
  func load() throws -> [Capture] {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        db, "SELECT details FROM captures ORDER BY rowid DESC", -1, &statement, nil) == SQLITE_OK
    else { throw failure }
    defer { sqlite3_finalize(statement) }
    var result = [Capture]()
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return result }
      guard status == SQLITE_ROW, let pointer = sqlite3_column_blob(statement, 0) else {
        throw failure
      }
      let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, 0)))
      result.append(try JSONDecoder().decode(Capture.self, from: data))
    }
  }
  func original(_ item: Capture) -> URL { directory.appendingPathComponent(item.filename) }
  func thumb(_ item: Capture) -> URL { directory.appendingPathComponent(item.id + "-thumb.png") }
  func thumbnailImage(for item: Capture) -> NSImage? {
    let key: NSString = thumbLock.withLock {
      if let existing = thumbKeys[item.id] { return existing }
      let rev = thumbRevisions[item.id] ?? 0
      let created = "\(item.id)#\(rev)" as NSString
      thumbKeys[item.id] = created
      return created
    }
    if let cached = thumbCache.object(forKey: key) {
      return cached
    }
    guard let loaded = NSImage(contentsOf: thumb(item)) else { return nil }
    let cost: Int
    if let rep = loaded.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
      cost = rep.pixelsWide * rep.pixelsHigh * 4
    } else {
      cost = max(1, Int(loaded.size.width * loaded.size.height) * 4)
    }
    thumbLock.withLock {
      // Only cache if the item wasn't invalidated while decoding from disk.
      if thumbKeys[item.id] == key {
        thumbCache.setObject(loaded, forKey: key, cost: cost)
      }
    }
    return loaded
  }
  func invalidateThumbnail(for id: String) {
    thumbLock.withLock {
      if let oldKey = thumbKeys.removeValue(forKey: id) {
        thumbCache.removeObject(forKey: oldKey)
      }
      thumbRevisions[id, default: 0] &+= 1
    }
  }
  func save(_ item: Capture) throws {
    try execute(
      "INSERT INTO captures VALUES (?,?) ON CONFLICT(id) DO UPDATE SET details=excluded.details",
      id: item.id, details: try JSONEncoder().encode(item))
  }
  // The library is shown in descending rowid order. Keep existing Lumado captures
  // first, then insert the older library in its original newest-first order.
  func insertEarlier(_ item: Capture) throws {
    try execute(
      "INSERT INTO captures(rowid,id,details) VALUES ((SELECT COALESCE(MIN(rowid),1)-1 FROM captures),?,?)",
      id: item.id, details: try JSONEncoder().encode(item))
  }
  func store(_ item: Capture, data: Data? = nil, source: URL? = nil) throws {
    let dest = original(item)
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
    let f = min(1, 160 / CGFloat(max(image.width, image.height)))
    let w = max(1, Int(CGFloat(image.width) * f))
    let h = max(1, Int(CGFloat(image.height) * f))
    guard
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    if let result = ctx.makeImage() {
      try Raster.encode(result).write(to: thumb(item), options: .atomic)
      let rendered = NSImage(cgImage: result, size: NSSize(width: w, height: h))
      thumbLock.withLock {
        if let oldKey = thumbKeys.removeValue(forKey: item.id) {
          thumbCache.removeObject(forKey: oldKey)
        }
        let nextRev = (thumbRevisions[item.id] ?? 0) &+ 1
        thumbRevisions[item.id] = nextRev
        let nextKey = "\(item.id)#\(nextRev)" as NSString
        thumbKeys[item.id] = nextKey
        thumbCache.setObject(rendered, forKey: nextKey, cost: w * h * 4)
      }
    }
  }
  func remove(_ item: Capture) throws {
    invalidateThumbnail(for: item.id)
    for file in [original(item), thumb(item)] where fm.fileExists(atPath: file.path) {
      try fm.removeItem(at: file)
    }
    try execute("DELETE FROM captures WHERE id=?", id: item.id)
  }
}
