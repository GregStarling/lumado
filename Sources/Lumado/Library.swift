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
    query.isEmpty || title.localizedCaseInsensitiveContains(query)
      || text.localizedCaseInsensitiveContains(query)
  }
}

final class Library {
  let directory: URL
  private var db: OpaquePointer?
  private let fm = FileManager.default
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
  func save(_ item: Capture) throws {
    try execute(
      "INSERT INTO captures VALUES (?,?) ON CONFLICT(id) DO UPDATE SET details=excluded.details",
      id: item.id, details: try JSONEncoder().encode(item))
  }
  func saveBatch(_ captures: [Capture]) throws {
    guard !captures.isEmpty else { return }
    let encoder = JSONEncoder()
    let encoded = try captures.map { ($0.id, try encoder.encode($0)) }
    try execute("BEGIN IMMEDIATE")
    do {
      var statement: OpaquePointer?
      guard
        sqlite3_prepare_v2(
          db,
          "INSERT INTO captures VALUES (?,?) ON CONFLICT(id) DO UPDATE SET details=excluded.details",
          -1, &statement, nil) == SQLITE_OK
      else { throw failure }
      defer { sqlite3_finalize(statement) }
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      for (id, details) in encoded {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_text(statement, 1, id, -1, copy)
        _ = details.withUnsafeBytes {
          sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), copy)
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW { status = sqlite3_step(statement) }
        if status != SQLITE_DONE { throw failure }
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
    try Self.writeThumbnail(image: image, to: thumb(item))
  }
  static func writeThumbnail(image: CGImage, to url: URL) throws {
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
      try Raster.encode(result).write(to: url, options: .atomic)
    }
  }
  func remove(_ item: Capture) throws {
    for file in [original(item), thumb(item)] where fm.fileExists(atPath: file.path) {
      try fm.removeItem(at: file)
    }
    try execute("DELETE FROM captures WHERE id=?", id: item.id)
  }
}
