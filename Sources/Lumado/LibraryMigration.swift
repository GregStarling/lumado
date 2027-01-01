import AppKit
import SQLite3

/// The public 1.0.1 build still used Glint's paths. Work on private copies, including
/// committed WAL pages. Opening even a "read-only" SQLite connection can create sidecars.
struct LibraryMigration {
  let destination: URL
  let defaults: UserDefaults
  let legacyPreferences: [String: Any]
  var anotherCopyIsRunning: () -> Bool
  private let fm = FileManager.default
  private var support: URL { destination.deletingLastPathComponent() }
  private var source: URL { support.appendingPathComponent("Glint") }
  private let marker = ".imported-glint-v1"
  private static let preferencesKey = "importedGlintPreferencesV1"

  @MainActor static func prepare(_ root: URL) throws {
    let defaults = UserDefaults.standard
    let migration = Self(
      destination: root, defaults: defaults,
      legacyPreferences: defaults.bool(forKey: preferencesKey)
        ? [:] : (defaults.persistentDomain(forName: "app.glint.desktop") ?? [:])
    ) {
      ["app.glint.desktop", "app.lumado.desktop"].contains { identifier in
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
          .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
      }
    }
    try migration.run()
  }

  func run() throws {
    let receipt = destination.appendingPathComponent(marker)
    if fm.fileExists(atPath: receipt.path) {
      importPreferences()
      return
    }
    guard fm.fileExists(atPath: source.appendingPathComponent("glint.sqlite").path) else { return }
    guard !anotherCopyIsRunning() else {
      throw Problem("Quit the other copy of Lumado or Glint, then open Lumado again.")
    }
    try require(source, .typeDirectory)
    let existing = fm.fileExists(atPath: destination.path)
    let scratch = support.appendingPathComponent(".lumado-import-" + UUID().uuidString)
    try fm.createDirectory(
      at: scratch, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: scratch) }
    let staged = scratch.appendingPathComponent("merged")
    let snapshot = scratch.appendingPathComponent("old")
    if existing {
      try copyTree(destination, to: staged)
    } else {
      try makeDirectory(staged)
    }
    try makeDirectory(snapshot)
    try copyDatabase("glint.sqlite", as: "lumado.sqlite", into: snapshot)
    try importCaptures(from: snapshot, into: staged)
    try importSharing(from: snapshot, into: staged)
    try importRecordings(into: staged)
    try Data().write(to: staged.appendingPathComponent(marker), options: .withoutOverwriting)
    guard !anotherCopyIsRunning() else {
      throw Problem("Another copy opened during import. Quit both apps and try again.")
    }
    // Same-volume atomic commit. A failed copy or SQLite write never replaces the live library.
    guard
      renamex_np(staged.path, destination.path, UInt32(existing ? RENAME_SWAP : RENAME_EXCL)) == 0
    else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    importPreferences()
  }

  private func importPreferences() {
    // A crash immediately after the directory swap can resume here without re-importing rows.
    guard !defaults.bool(forKey: Self.preferencesKey) else { return }
    func fill(_ key: String, _ value: Any) {
      if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
    }
    if let after = legacyPreferences["afterCapture"] as? String,
      ["preview", "editor", "copy"].contains(after)
    {
      fill("afterCapture", after)
    }
    if let keys = legacyPreferences["shortcuts"] as? [String], keys.count == 5 {
      fill("shortcuts", keys)
    }
    if let distance = legacyPreferences["NSStatusItem Preferred Position GlintCapture"] as? NSNumber
    {
      fill("NSStatusItem Preferred Position LumadoCapture", distance)
    }
    for window in ["Library", "Quick Capture", "Screen Access"] {
      if let frame = legacyPreferences["NSWindow Frame Glint " + window] as? String {
        fill("NSWindow Frame Lumado " + window, frame)
      }
    }
    defaults.set(true, forKey: Self.preferencesKey)
  }

  private func require(_ file: URL, _ kind: FileAttributeType) throws {
    guard try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == kind else {
      throw Problem("An unexpected file or alias was found in the library.")
    }
  }

  private func makeDirectory(_ url: URL) throws {
    try fm.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
  }

  private func copyFile(_ from: URL, to: URL) throws {
    try require(from, .typeRegular)
    try fm.copyItem(at: from, to: to)
  }

  private func copyTree(_ from: URL, to: URL) throws {
    try require(from, .typeDirectory)
    try makeDirectory(to)
    for file in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
      let target = to.appendingPathComponent(file.lastPathComponent)
      if try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeDirectory {
        try copyTree(file, to: target)
      } else {
        try copyFile(file, to: target)
      }
    }
  }

  private func copyDatabase(_ name: String, as newName: String, into snapshot: URL) throws {
    for suffix in ["", "-wal", "-journal"] {
      let file = source.appendingPathComponent(name + suffix)
      if suffix.isEmpty || fm.fileExists(atPath: file.path) {
        try copyFile(file, to: snapshot.appendingPathComponent(newName + suffix))
      }
    }
    // The normal initializers create missing tables. Reject an empty or unrelated
    // legacy database before that could turn it into a successful, empty import.
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    let path = snapshot.appendingPathComponent(newName).path
    let query =
      name == "glint.sqlite"
      ? "SELECT id, details FROM captures LIMIT 0" : "SELECT id, payload FROM uploads LIMIT 0"
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK
    else {
      throw Problem(
        "The earlier database could not be read. Keep the original library for recovery.")
    }
  }

  private func importCaptures(from snapshot: URL, into staged: URL) throws {
    let old = try Library(at: snapshot)
    let library = try Library(at: staged)
    let existing = Set(try library.load().map(\.id))
    let toImport = try old.load().filter { !existing.contains($0.id) }
    for item in toImport {
      guard UUID(uuidString: item.id) != nil, !item.suffix.contains("/"),
        !item.suffix.utf8.contains(0)
      else { throw Problem("Invalid capture filename.") }
      try copyFile(source.appendingPathComponent(item.filename), to: library.original(item))
      let thumbnail = source.appendingPathComponent(item.id + "-thumb.png")
      if fm.fileExists(atPath: thumbnail.path) {
        try copyFile(thumbnail, to: library.thumb(item))
      }
    }
    try library.insertEarlierBatch(toImport)
  }

  private func importSharing(from snapshot: URL, into staged: URL) throws {
    let settings = source.appendingPathComponent("sharing.json")
    let target = staged.appendingPathComponent("sharing.json")
    if !fm.fileExists(atPath: target.path), fm.fileExists(atPath: settings.path) {
      try require(settings, .typeRegular)
      let saved = try JSONDecoder().decode(ShareSettings.self, from: Data(contentsOf: settings))
      try saved.validate()
      try JSONEncoder().encode(saved).write(to: target, options: .withoutOverwriting)
    }
    let name = "share-queue.sqlite"
    guard fm.fileExists(atPath: source.appendingPathComponent(name).path) else { return }
    try copyDatabase(name, as: name, into: snapshot)
    let jobs = try ShareQueue(directory: snapshot).all()
    let queue = try ShareQueue(directory: staged)
    let existing = Set(try queue.all().map(\.id))
    let outbox = source.appendingPathComponent("Share Outbox")
    for var job in jobs.reversed() where !existing.contains(job.id) {
      if job.link == nil {
        try require(outbox, .typeDirectory)
        try copyFile(outbox.appendingPathComponent(job.stagedName), to: queue.file(job))
        // An upgrade must never post a file or request access to the old Keychain.
        job.nextAttempt = nil
        job.lastError = "Paused after upgrade. Check Sharing, then choose Retry."
      }
      try queue.save(job)
    }
  }

  private func importRecordings(into staged: URL) throws {
    let folder = source.appendingPathComponent("recordings")
    let old = folder.appendingPathComponent("in-progress")
    guard fm.fileExists(atPath: old.path) else { return }
    try require(folder, .typeDirectory)
    try require(old, .typeDirectory)
    let target = staged.appendingPathComponent("recordings/in-progress")
    for session in try fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)
    where UUID(uuidString: session.lastPathComponent) != nil {
      let copy = target.appendingPathComponent(session.lastPathComponent)
      if !fm.fileExists(atPath: copy.path) { try copyTree(session, to: copy) }
    }
  }
}
