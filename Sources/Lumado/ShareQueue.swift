import CryptoKit
import Foundation
import SQLite3
import Security

enum ShareDestination: String, Codable, CaseIterable {
  case local = "Local only"
  case s3 = "Object storage"
  case server = "Lumado server"

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    let name = try value.decode(String.self)
    if name == "Glint server" {
      self = .server
    } else if let destination = Self(rawValue: name) {
      self = destination
    } else {
      throw DecodingError.dataCorruptedError(
        in: value, debugDescription: "Unknown sharing destination")
    }
  }

  var displayName: String { rawValue }
}

struct ShareProblem: LocalizedError {
  let message: String
  let retryable: Bool
  init(_ message: String, retryable: Bool = false) {
    self.message = message
    self.retryable = retryable
  }
  var errorDescription: String? { message }
}

struct ShareSettings: Codable, Equatable {
  static let publicLinkNotice =
    "Anyone with the URL can open this public file directly. There’s no viewer, password, expiry, discussion or analytics."
  var destination: ShareDestination = .local
  var server = ""
  var isPrivate = true
  var endpoint = ""
  var bucket = ""
  var region = "us-east-1"
  var prefix = "lumado/{yyyy}/{mm}/"
  var publicBase = ""
  var publicACL = false

  static func validatedURL(_ string: String, allowQuery: Bool = false) throws -> URL {
    guard let url = URL(string: string), let host = url.host?.lowercased(), !host.isEmpty,
      url.user == nil, url.password == nil, url.fragment == nil,
      allowQuery || url.query == nil,
      url.scheme?.lowercased() == "https"
        || (url.scheme?.lowercased() == "http"
          && ["127.0.0.1", "localhost", "[::1]"].contains(host))
    else {
      throw ShareProblem("Enter a valid HTTPS URL. HTTP is supported only on localhost.")
    }
    return url
  }

  func validate() throws {
    switch destination {
    case .local: return
    case .server:
      _ = try Self.validatedURL(server)
    case .s3:
      _ = try Self.validatedURL(endpoint)
      _ = try Self.validatedURL(publicBase)
      guard
        bucket.range(of: #"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$"#, options: .regularExpression)
          != nil,
        region.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil
      else {
        throw ShareProblem("Check the bucket name and signing region.")
      }
      guard !prefix.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
        !prefix.contains(where: { $0.isNewline })
      else {
        throw ShareProblem("Enter an object prefix without relative path segments or line breaks.")
      }
    }
  }

  // Bind credentials to the actual destination. Editing the host cannot forward an old token.
  var account: String {
    let parts = destination == .server ? ["server", server] : ["s3", endpoint, bucket]
    return SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).shareHex
  }

  func key(for file: URL, date: Date = Date()) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let components = calendar.dateComponents([.year, .month], from: date)
    let root =
      prefix
      .replacingOccurrences(of: "{yyyy}", with: String(components.year!))
      .replacingOccurrences(of: "{mm}", with: String(format: "%02d", components.month!))
      .split(separator: "/").joined(separator: "/")
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    let code = String((0..<10).map { _ in alphabet.randomElement()! })
    return (root.isEmpty ? "" : root + "/") + code + "." + ShareJob.fileExtension(file)
  }
}

struct ShareCredentials: Codable {
  var identifier: String
  var secret: String

  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.lumado.sharing",
      kSecAttrAccount as String: account,
    ]
  }

  static func read(_ account: String) throws -> Self {
    var q = query(account)
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else {
      throw ShareProblem("No credential available. Save a token or storage keys in Sharing.")
    }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  func store(_ account: String) throws {
    let q = Self.query(account)
    let values: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(self),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    var status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(q.merging(values) { _, value in value } as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw ShareProblem("Keychain could not save these credentials.")
    }
  }

  static func forget(_ account: String) throws {
    let status = SecItemDelete(query(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw ShareProblem("Keychain could not remove this credential.")
    }
  }
}

extension Sequence where Element == UInt8 {
  var shareHex: String { map { String(format: "%02x", $0) }.joined() }
}

struct ShareJob: Codable, Identifiable {
  let id: UUID
  let captureID: String
  let groupID: String
  let title: String
  let settings: ShareSettings
  let key: String
  let stagedName: String
  let created: Date
  var itemID: String?
  var link: URL?
  var processingVersion: Int?
  var processingURL: URL?
  var uploadID: String?
  var sha256: String?
  var objectStored = false
  var partSize = 5 * 1024 * 1024
  var etags = [Int: String]()
  var attempts = 0
  var nextAttempt: Date? = .now
  var lastError: String?

  static func fileExtension(_ file: URL) -> String {
    let ext = file.pathExtension.lowercased()
    guard (1...12).contains(ext.utf8.count),
      ext.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) })
    else { return "bin" }
    return ext
  }

  init(
    captureID: String, file: URL, title: String, settings: ShareSettings, itemID: String? = nil,
    groupID: String? = nil
  ) {
    self.id = UUID()
    self.captureID = captureID
    self.groupID = groupID ?? captureID
    self.title = title
    self.settings = settings
    self.created = Date()
    self.key = settings.key(for: file)
    self.stagedName = id.uuidString + "." + Self.fileExtension(file)
    self.itemID = itemID
  }

  mutating func failed(_ error: Error, now: Date = .now) {
    let problem: ShareProblem
    if let direct = error as? ShareProblem {
      problem = direct
    } else if error is URLError {
      problem = ShareProblem(
        "Connection interrupted. Check the network and destination.", retryable: true)
    } else {
      // Transport descriptions may contain signed object URLs. Never put these in SQLite.
      problem = ShareProblem(
        "Cannot read this capture or the response. Check the file and destination settings.")
    }
    lastError = problem.message
    attempts += 1
    nextAttempt =
      problem.retryable ? now.addingTimeInterval(min(3600, 5 * pow(2, Double(attempts - 1)))) : nil
  }
}

/// One durable record per queued or completed upload. All calls are serialized by SharingController.
final class ShareQueue {
  let directory: URL
  private var db: OpaquePointer?

  init(directory root: URL) throws {
    directory = root.appendingPathComponent("Share Outbox", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    guard sqlite3_open(root.appendingPathComponent("share-queue.sqlite").path, &db) == SQLITE_OK
    else {
      throw ShareProblem("Cannot open the local sharing queue.")
    }
    sqlite3_busy_timeout(db, 2000)
    try execute(
      "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS uploads(id TEXT PRIMARY KEY, payload TEXT NOT NULL);"
    )
  }
  deinit { sqlite3_close(db) }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
      throw ShareProblem("Cannot update the local sharing queue. Check disk space and permissions.")
    }
  }

  func all() throws -> [ShareJob] {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(db, "SELECT payload FROM uploads ORDER BY rowid DESC", -1, &statement, nil)
        == SQLITE_OK
    else {
      throw ShareProblem("Cannot open the upload list.")
    }
    defer { sqlite3_finalize(statement) }
    let decoder = JSONDecoder()
    var jobs = [ShareJob]()
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW, let bytes = sqlite3_column_text(statement, 0) else {
        throw ShareProblem("Cannot read the upload list.")
      }
      let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
      let job = try decoder.decode(ShareJob.self, from: data)
      guard
        job.stagedName == job.id.uuidString + "."
          + ShareJob.fileExtension(URL(fileURLWithPath: job.stagedName))
      else {
        throw ShareProblem("Invalid file in upload queue.")
      }
      jobs.append(job)
    }
    return jobs
  }

  func save(_ job: ShareJob) throws {
    var statement: OpaquePointer?
    let sql =
      "INSERT INTO uploads(id,payload) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload"
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      throw ShareProblem("Cannot prepare a new upload.")
    }
    defer { sqlite3_finalize(statement) }
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let payload = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
    guard sqlite3_bind_text(statement, 1, job.id.uuidString, -1, copy) == SQLITE_OK,
      sqlite3_bind_text(statement, 2, payload, -1, copy) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_DONE
    else {
      throw ShareProblem("Cannot persist the upload. Check free disk space.")
    }
  }

  func file(_ job: ShareJob) -> URL { directory.appendingPathComponent(job.stagedName) }

  func stage(_ job: ShareJob, source: URL) throws {
    let staged = file(job)
    try FileManager.default.copyItem(at: source, to: staged)
    do { try save(job) } catch {
      try? FileManager.default.removeItem(at: staged)
      throw error
    }
  }

  func remove(_ job: ShareJob) throws {
    // UUID is a generated value, never a filename or user input.
    try execute("DELETE FROM uploads WHERE id='\(job.id.uuidString)'")
    try? FileManager.default.removeItem(at: file(job))
  }
}
