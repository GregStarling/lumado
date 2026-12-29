import SQLite3
import XCTest

@testable import Lumado

final class LibraryMigrationTests: XCTestCase {
  private let fm = FileManager.default
  private var support: URL!
  private var old: URL { support.appendingPathComponent("Glint") }
  private var new: URL { support.appendingPathComponent("Lumado") }
  private var defaults: UserDefaults!
  private let suite = "MigrationTests." + UUID().uuidString
  private var migration: LibraryMigration {
    LibraryMigration(
      destination: new, defaults: defaults,
      legacyPreferences: [
        "afterCapture": "editor", "shortcuts": ["S", "R", "V", "4", "5"],
        "NSStatusItem Preferred Position GlintCapture": 42,
        "NSWindow Frame Glint Library": "10 10 100 200", "unrelated": "ignore",
      ], anotherCopyIsRunning: { false })
  }

  override func setUpWithError() throws {
    support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: support, withIntermediateDirectories: false)
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDownWithError() throws {
    defaults.removePersistentDomain(forName: suite)
    try fm.removeItem(at: support)
  }

  private func seed(_ captures: [Capture]) throws {
    do {
      let db = try Library(at: old)
      for item in captures {
        try db.store(item, data: Data(item.title.utf8))
        try Data("preview".utf8).write(to: db.thumb(item))
      }
    }
    try fm.moveItem(
      at: old.appendingPathComponent("lumado.sqlite"),
      to: old.appendingPathComponent("glint.sqlite"))
  }

  private func files(_ root: URL) throws -> [String: Data] {
    var result: [String: Data] = [:]
    for case let file as URL in fm.enumerator(at: root, includingPropertiesForKeys: nil)! {
      if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        result[file.path] = try Data(contentsOf: file)
      }
    }
    return result
  }

  private func image(_ title: String) -> Capture {
    Capture(
      group: UUID().uuidString, version: 1, created: Date(timeIntervalSince1970: 500),
      title: title, suffix: "png")
  }

  func testFreshInstallIsNoOp() throws {
    try migration.run()
    XCTAssertFalse(fm.fileExists(atPath: new.path))
    XCTAssertNil(defaults.object(forKey: "afterCapture"))
  }

  func testOneTimeMergePreservesNewerEditsPreferencesAndOrder() throws {
    let first = image("first")
    var edited = image("edited")
    edited.version = 2
    edited.group = first.group
    edited.art = Artwork(marks: [Mark(kind: .redact, points: [.zero, CGPoint(x: 1, y: 1)])])
    edited.text = "Searchable"
    edited.shared = URL(string: "https://example.invalid/share")
    let duplicate = image("old title")
    try seed([first, edited, duplicate])
    var newer = duplicate
    newer.title = "recent title"
    let latest = image("recent")
    do {
      let current = try Library(at: new)
      try current.store(newer, data: Data("newer original".utf8))
      try current.store(latest, data: Data("new".utf8))
    }
    defaults.set("copy", forKey: "afterCapture")
    let before = try files(old)
    try migration.run()
    let result = try Library(at: new)
    XCTAssertEqual(try result.load(), [latest, newer, edited, first])
    XCTAssertEqual(try Data(contentsOf: result.original(newer)), Data("newer original".utf8))
    XCTAssertEqual(try Data(contentsOf: result.thumb(edited)), Data("preview".utf8))
    XCTAssertEqual(defaults.string(forKey: "afterCapture"), "copy")
    XCTAssertEqual(defaults.stringArray(forKey: "shortcuts"), ["S", "R", "V", "4", "5"])
    XCTAssertEqual(defaults.integer(forKey: "NSStatusItem Preferred Position LumadoCapture"), 42)
    XCTAssertEqual(defaults.string(forKey: "NSWindow Frame Lumado Library"), "10 10 100 200")
    XCTAssertNil(defaults.object(forKey: "unrelated"))
    try result.remove(edited)
    defaults.removeObject(forKey: "shortcuts")
    try migration.run()
    XCTAssertEqual(try result.load(), [latest, newer, first])
    XCTAssertNil(defaults.object(forKey: "shortcuts"))
    XCTAssertEqual(try files(old), before)
  }

  func testCommittedWALAndInterruptedRecording() throws {
    try seed([])
    let item = image("WAL")
    let db = old.appendingPathComponent("glint.sqlite")
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(db.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let bytes = try JSONEncoder().encode(item).shareHex
    XCTAssertEqual(
      sqlite3_exec(
        connection, "INSERT INTO captures VALUES ('\(item.id)', x'\(bytes)')", nil, nil, nil),
      SQLITE_OK)
    XCTAssertTrue(fm.fileExists(atPath: db.path + "-wal"))
    try Data([1, 2]).write(to: old.appendingPathComponent(item.filename))
    let folder = "recordings/in-progress"
    let session = try RecordSession.create(
      in: old.appendingPathComponent(folder), options: RecordOptions())
    try Data([2, 3]).write(to: session.part(1))
    let before = try files(old)
    try migration.run()
    XCTAssertEqual(try Library(at: new).load(), [item])
    XCTAssertEqual(defaults.string(forKey: "afterCapture"), "editor")
    let recovered = try XCTUnwrap(
      RecordSession.pending(in: new.appendingPathComponent(folder)).first)
    XCTAssertEqual(try Data(contentsOf: recovered.part(1)), Data([2, 3]))
    XCTAssertEqual(try files(old), before)
  }

  func testOldDestinationJobsAndOutboxArePreservedButPaused() throws {
    let item = image("Share")
    try seed([item])
    var settings = ShareSettings()
    settings.destination = .server
    settings.server = "https://example.invalid"
    func legacy<T: Encodable>(_ value: T) throws -> Data {
      let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
      return Data(text.replacingOccurrences(of: "Lumado server", with: "Glint server").utf8)
    }
    try legacy(settings).write(to: old.appendingPathComponent("sharing.json"))
    let file = old.appendingPathComponent(item.filename)
    let queued = ShareJob(captureID: item.id, file: file, title: "queue", settings: settings)
    var done = ShareJob(captureID: item.id, file: file, title: "done", settings: settings)
    done.link = URL(string: "https://example.invalid/link")
    do {
      let queue = try ShareQueue(directory: old)
      try queue.stage(queued, source: file)
      try queue.save(done)
    }
    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(old.appendingPathComponent("share-queue.sqlite").path, &db), SQLITE_OK)
    XCTAssertEqual(
      sqlite3_exec(
        db, "UPDATE uploads SET payload=replace(payload,'Lumado server','Glint server')", nil, nil,
        nil), SQLITE_OK)
    sqlite3_close(db)
    let before = try files(old)
    try migration.run()
    let queue = try ShareQueue(directory: new)
    let jobs = try queue.all()
    XCTAssertEqual(jobs.map(\.id), [done.id, queued.id])
    XCTAssertEqual(jobs.first?.link, done.link)
    XCTAssertNil(jobs.last?.nextAttempt)
    XCTAssertEqual(jobs.last?.settings, settings)
    XCTAssertEqual(try Data(contentsOf: queue.file(queued)), try Data(contentsOf: file))
    let saved = try Data(contentsOf: new.appendingPathComponent("sharing.json"))
    XCTAssertEqual(try JSONDecoder().decode(ShareSettings.self, from: saved), settings)
    XCTAssertEqual(try files(old), before)
  }

  func testFailureDoesNotCommitPartialFilesOrDefaultsAndNextLaunchCanRetry() throws {
    let item = image("original")
    try seed([item, image("copied first")])
    _ = try Library(at: new)
    let before = try files(new)
    let file = old.appendingPathComponent(item.filename)
    try fm.removeItem(at: file)
    XCTAssertThrowsError(try migration.run())
    XCTAssertEqual(try files(new), before)
    XCTAssertNil(defaults.object(forKey: "afterCapture"))
    try fm.createSymbolicLink(
      at: file, withDestinationURL: old.appendingPathComponent("glint.sqlite"))
    XCTAssertThrowsError(try migration.run())
    XCTAssertEqual(try files(new), before)
    try fm.removeItem(at: file)
    try Data([1]).write(to: file)
    try migration.run()
    XCTAssertEqual(try Library(at: new).load().count, 2)
  }

  func testEmptyDatabaseDoesNotMarkImportComplete() throws {
    try seed([])
    try Data().write(to: old.appendingPathComponent("glint.sqlite"))
    XCTAssertThrowsError(try migration.run())
    XCTAssertFalse(fm.fileExists(atPath: new.path))
    XCTAssertNil(defaults.object(forKey: "afterCapture"))
  }

  func testConcurrentLaunchAndCorruptionNeverCommit() throws {
    try seed([image("photo")])
    var busy = migration
    var calls = 0
    busy.anotherCopyIsRunning = {
      calls += 1
      return calls > 1
    }
    XCTAssertThrowsError(try busy.run())
    XCTAssertThrowsError(try busy.run())
    XCTAssertFalse(fm.fileExists(atPath: new.path))
    try Data(repeating: 9, count: 4096).write(to: old.appendingPathComponent("glint.sqlite"))
    XCTAssertThrowsError(try migration.run())
    XCTAssertFalse(fm.fileExists(atPath: new.path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: support.path), ["Glint"])
  }

  func testPublicInstallerFixtureWhenProvided() throws {
    guard let fixture = ProcessInfo.processInfo.environment["LUMADO_101_FIXTURE"] else {
      throw XCTSkip("Supply the isolated sample library created by the 1.0.1 installer.")
    }
    try fm.copyItem(at: URL(fileURLWithPath: fixture), to: old)
    let before = try files(old)
    try migration.run()
    let db = try Library(at: new)
    let items = try db.load()
    XCTAssertEqual(items.count, 4)
    let edited = try XCTUnwrap(items.first { $0.version == 2 })
    XCTAssertEqual(edited.art.marks.first?.kind, .spotlight)
    XCTAssertTrue(items.contains { $0.group == edited.group && $0.version == 1 })
    for item in items {
      XCTAssertEqual(
        try Data(contentsOf: db.original(item)),
        try Data(contentsOf: old.appendingPathComponent(item.filename)))
      XCTAssertNotNil(try item.art.render(Raster.load(db.original(item))))
    }
    XCTAssertEqual(try files(old), before)
  }
}
