import AppKit
import CryptoKit
import ImageIO
import SQLite3
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

// MARK: - Deterministic Mock URLProtocol for Unified Upload Tests

private final class UnifiedShareMockProtocol: URLProtocol {
  typealias Handler = @Sendable (URLRequest, Data) async throws -> (HTTPURLResponse, Data)
  private static let lock = NSLock()
  nonisolated(unsafe) private static var handlers = [String: Handler]()

  static func register(token: String, handler: @escaping Handler) {
    lock.withLock { handlers[token] = handler }
  }

  static func unregister(token: String) {
    lock.withLock { _ = handlers.removeValue(forKey: token) }
  }

  static func configuration(token: String) -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [UnifiedShareMockProtocol.self]
    config.httpAdditionalHeaders = ["X-Lumado-Mock-Token": token]
    return config
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private static func readBody(of request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufSize = 64 * 1024
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
    defer { buf.deallocate() }
    while true {
      let n = stream.read(buf, maxLength: bufSize)
      if n > 0 {
        data.append(buf, count: n)
      } else {
        break
      }
    }
    return data
  }

  private var loadingTask: Task<Void, Never>?

  override func startLoading() {
    let req = request
    let token = req.value(forHTTPHeaderField: "X-Lumado-Mock-Token") ?? ""
    let handler = Self.lock.withLock { Self.handlers[token] }
    guard let handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let body = Self.readBody(of: req)
    loadingTask = Task {
      do {
        let (response, data) = try await handler(req, body)
        guard !Task.isCancelled else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
          client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
      } catch {
        guard !Task.isCancelled else { return }
        client?.urlProtocol(self, didFailWithError: error)
      }
    }
  }

  override func stopLoading() {
    loadingTask?.cancel()
  }
}

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value
  init(_ initial: Value) { value = initial }
  func withLock<R>(_ body: (inout Value) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

final class RootCorePerformanceTests: XCTestCase {
  private func tempDir(_ name: String = UUID().uuidString) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "LumadoRootTests-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  private func makePNGWithGPSMetadata(size: Int = 64) throws -> Data {
    let img = Fixture.card(width: size, height: size)
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
    else { throw Problem("Could not create PNG destination.") }
    let props: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 37.7749,
        kCGImagePropertyGPSLongitude: -122.4194,
      ]
    ]
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Problem("Finalize failed.") }
    return out as Data
  }

  // MARK: - 1. Legacy v1 Migration, Relational Metadata & FTS5 Trigram Search

  @MainActor func testLegacyV1DatabaseMigratesSeamlesslyToRelationalAndFTS5() throws {
    let dir = try tempDir("v1-migrate")
    let dbURL = dir.appendingPathComponent("lumado.sqlite")
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
    XCTAssertEqual(
      sqlite3_exec(
        db,
        "PRAGMA journal_mode=WAL; CREATE TABLE captures(id TEXT PRIMARY KEY, details BLOB NOT NULL);",
        nil, nil, nil), SQLITE_OK)

    let region = Region(display: 42, rect: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
    let mark = Mark(kind: .redact, points: [.zero, CGPoint(x: 0.5, y: 0.5)])
    let items: [Capture] = [
      Capture(
        id: UUID().uuidString, group: "g1", version: 1, title: "Invoice \"Q4\" 42-42",
        suffix: "png", region: region, art: Artwork(marks: [mark]),
        text: "Secret café résumé total $99.00", indexed: true,
        shared: URL(string: "https://example.com/i/1"),
        suggestions: [Suggestion(category: "Email", rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1))]
      ),
      Capture(
        id: UUID().uuidString, group: "g2", version: 1, title: "日本語テスト 試験",
        suffix: "png", region: nil, art: Artwork(),
        text: "QUIET HOURS memo cafe\u{0301}", indexed: true, shared: nil, suggestions: []
      ),
      Capture(
        id: UUID().uuidString, group: "g3", version: 1, title: "Plain Screenshot",
        suffix: "png", region: nil, art: Artwork(), text: "", indexed: false, shared: nil,
        suggestions: nil
      ),
    ]

    let encoder = JSONEncoder()
    var stmt: OpaquePointer?
    XCTAssertEqual(
      sqlite3_prepare_v2(db, "INSERT INTO captures(id, details) VALUES (?,?)", -1, &stmt, nil),
      SQLITE_OK)
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for item in items {
      let data = try encoder.encode(item)
      sqlite3_reset(stmt)
      sqlite3_clear_bindings(stmt)
      sqlite3_bind_text(stmt, 1, item.id, -1, copy)
      _ = data.withUnsafeBytes {
        sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32($0.count), copy)
      }
      XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
      try Raster.encode(Fixture.card(width: 64, height: 64)).write(
        to: dir.appendingPathComponent(item.filename))
    }
    sqlite3_finalize(stmt)
    sqlite3_close(db)

    // Open through Studio(eagerSelect: false) — triggers seamless v1 -> v2 migration
    let studio = try Studio(at: dir, eagerSelect: false)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    XCTAssertEqual(studio.items.count, 3)
    // Unselected list rows are lightweight (text is not retained in RAM)
    XCTAssertTrue(studio.items.allSatisfy { $0.text.isEmpty })
    // Region is immediately available even before selection
    let first = try XCTUnwrap(studio.item(id: items[0].id))
    XCTAssertEqual(first.region, region)
    XCTAssertEqual(first.shared, URL(string: "https://example.com/i/1"))
    XCTAssertTrue(studio.hasRecognizedText(for: first))
    XCTAssertTrue(studio.hasArt(for: first))

    // FTS5 trigram + <3-scalar fallback parity against Capture.matches
    let queries = [
      "42-42", "inv", "invoice", "\"Q4\"", "CAFÉ", "café", "quiet hours",
      "日本語", "試験", "42", "z", "Q", "résumé", "no-such-match-xyz",
    ]
    for q in queries {
      let expected = Set(items.filter { $0.matches(q) }.map(\.id))
      let actual = Set(studio.matching(q).map(\.id))
      XCTAssertEqual(actual, expected, "FTS5 mismatch for query: \(q)")
    }

    // Mutating shared URL on an unhydrated item must NEVER clobber art/text/suggestions
    let updatedURL = URL(string: "https://example.com/i/updated")!
    studio.shared(items[0].id, url: updatedURL)
    let reloaded = try Library(at: dir).loadFull(id: items[0].id)
    XCTAssertEqual(reloaded?.shared, updatedURL)
    XCTAssertEqual(reloaded?.art, Artwork(marks: [mark]))
    XCTAssertEqual(reloaded?.text, items[0].text)
    XCTAssertEqual(reloaded?.suggestions?.count, 1)

    // Selecting hydrates full record and restores persisted PII suggestions into `scans`
    studio.select(first)
    XCTAssertEqual(studio.current?.art, Artwork(marks: [mark]))
    XCTAssertEqual(studio.current?.text, items[0].text)
    XCTAssertEqual(studio.scans[items[0].id]?.count, 1)

    // Removing deletes from captures, capture_meta, and captures_fts
    studio.remove(first)
    XCTAssertTrue(studio.matching("42-42").isEmpty)
    XCTAssertEqual(try studio.library.load().count, 2)
  }

  // MARK: - 2. Lazy Cold Launch + Async Studio.add Pending-Write Barrier

  @MainActor func testLazyColdLaunchDefersWindowAndImageDecode() throws {
    let dir = try tempDir("lazy-launch")
    do {
      let s = try Studio(at: dir)
      s.add(Fixture.card(width: 640, height: 360), title: "Warm Capture", showPreview: false)
      s.indexingJobs.values.forEach { $0.cancel() }
    }

    let delegate = AppDelegate()
    try delegate.bootstrap(at: dir, isolated: true, eagerSelect: false)
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }

    XCTAssertFalse(delegate.hasLibraryWindow)
    XCTAssertEqual(delegate.studio.items.count, 1)
    XCTAssertNil(delegate.studio.selected)
    XCTAssertNil(delegate.studio.base)
    XCTAssertNil(delegate.studio.preview)

    let window = delegate.ensureLibraryWindow()
    XCTAssertTrue(delegate.hasLibraryWindow)
    XCTAssertNotNil(window.contentView)
    XCTAssertNotNil(delegate.studio.selected)
    XCTAssertEqual(delegate.studio.base?.width, 640)
  }

  @MainActor func testAsyncAddPendingWriteBarrierReuseCopyAndCancelDelete() async throws {
    let dir = try tempDir("async-add")
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let img = Fixture.card(width: 1280, height: 720)
    studio.add(img, title: "Instant", showPreview: false)
    let item = try XCTUnwrap(studio.current)

    // Immediate copy reuses the single in-flight encode via barrier
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    studio.copy(item, pasteboard: board)
    let copiedBytes = try XCTUnwrap(board.data(forType: .png))
    let diskBytes = try Data(contentsOf: studio.library.original(item))
    XCTAssertEqual(copiedBytes, diskBytes)
    XCTAssertEqual(try Raster.load(studio.library.original(item)).width, 1280)

    // Immediate add-then-remove leaves zero orphan files on disk
    studio.add(img, title: "Transient", showPreview: false)
    let transient = try XCTUnwrap(studio.current)
    let transientPath = studio.library.originalURL(for: transient)
    studio.remove(transient)
    await studio.flushPendingWrites()
    // Give detached cancellation cleanup a beat if it was mid-write
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertFalse(FileManager.default.fileExists(atPath: transientPath.path))
  }

  // MARK: - 3. Non-Hiding Edit Skips Re-OCR & Serial Indexer

  @MainActor func testNonHidingEditSkipsReOCRAndHidingEditRescans() async throws {
    let dir = try tempDir("smart-rescan")
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    studio.add(Fixture.card(), title: "Card", showPreview: false)
    let id = try XCTUnwrap(studio.selected)
    if let job = studio.indexingJobs[id] { await job.value }
    XCTAssertEqual(studio.current?.indexed, true)
    let originalText = try XCTUnwrap(studio.current?.text)
    XCTAssertFalse(originalText.isEmpty)

    // Non-hiding arrow edit must preserve text/indexed and NOT schedule OCR
    let arrow = Mark(kind: .arrow, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.2, y: 0.2)])
    studio.edit(Artwork(marks: [arrow]))
    XCTAssertEqual(studio.current?.indexed, true)
    XCTAssertEqual(studio.current?.text, originalText)
    XCTAssertNil(studio.indexingJobs[id])

    // Hiding redact edit MUST invalidate text/indexed and schedule re-OCR
    let redact = Mark(kind: .redact, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9)])
    studio.edit(Artwork(marks: [arrow, redact]))
    XCTAssertEqual(studio.current?.indexed, false)
    XCTAssertNotNil(studio.indexingJobs[id])
  }

  // MARK: - 4. GPU Canvas, Debounced Nudge & ColorPicker, Underlay Cache, Compare Cache, Thumbs, selectAsync

  @MainActor func testCanvasDebouncedNudgeColorPickerAndUnderlayCache() async throws {
    _ = NSApplication.shared
    let dir = try tempDir("canvas-perf")
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    studio.add(Fixture.card(width: 800, height: 600), title: "Canvas", showPreview: false)
    let spot = Mark(kind: .spotlight, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.6)])
    let rect = Mark(kind: .rectangle, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.3, y: 0.3)])
    studio.edit(Artwork(marks: [spot, rect]))
    let view = DrawingView(studio: studio)
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    view.layout()
    view.nudgeDebounceInterval = 0.05
    studio.restyleDebounceInterval = 0.05

    // Backing CALayer holds studio.preview directly
    XCTAssertNotNil(view.imageLayer.contents)

    // 10 rapid arrow nudges coalesce into ONE undo entry while `current` reflects live coordinates
    studio.tool = .select
    studio.activeMark = 1
    let undoBefore = studio.undoList.count
    let startX = try XCTUnwrap(studio.current?.art.marks[1].points[0].x)
    for _ in 0..<10 {
      let ev = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
          isARepeat: false, keyCode: 124))
      view.keyDown(with: ev)
    }
    XCTAssertEqual(studio.undoList.count, undoBefore, "Should debounce before committing")
    let liveX = try XCTUnwrap(studio.current?.art.marks[1].points[0].x)
    XCTAssertEqual(liveX, startX + 100.0 / 800.0, accuracy: 0.0001)
    view.flushPendingNudge()
    XCTAssertEqual(studio.undoList.count, undoBefore + 1)

    // 20 rapid ColorPicker restyles coalesce into ONE undo entry
    studio.activeMark = 1
    let undoBeforeColor = studio.undoList.count
    for step in 1...20 {
      studio.toolbarColor = Color(red: Double(step) / 20.0, green: 0.2, blue: 0.8)
    }
    XCTAssertTrue(studio.hasPendingRestyle)
    XCTAssertEqual(studio.undoList.count, undoBeforeColor)
    studio.flushPendingRestyle(keepSelection: true)
    XCTAssertEqual(studio.undoList.count, undoBeforeColor + 1)

    // Spotlight underlay cache reused on repeated gestures
    studio.activeMark = 0
    for _ in 0..<5 {
      let ev = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
          isARepeat: false, keyCode: 124))
      view.keyDown(with: ev)
      view.flushPendingNudge()
    }
    XCTAssertEqual(view.spotlightUnderlayRenderCount, 1)
  }

  @MainActor func testCompareCacheThumbnailCacheAndSelectAsyncCancellation() async throws {
    let dir = try tempDir("ui-caches")
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    studio.add(Fixture.card(width: 400, height: 300), title: "A", showPreview: false)
    let first = try XCTUnwrap(studio.current)
    studio.add(Fixture.card(width: 400, height: 300), prior: first, showPreview: false)
    let second = try XCTUnwrap(studio.current)
    await studio.flushPendingWrites()

    // Thumbnail cache hits and invalidates cleanly
    try studio.library.thumbnail(first, image: Fixture.card(width: 400, height: 300))
    let thumb1 = try XCTUnwrap(studio.library.thumbnailImage(for: first))
    let thumb2 = try XCTUnwrap(studio.library.thumbnailImage(for: first))
    XCTAssertTrue(thumb1 === thumb2)
    studio.library.invalidateThumbnail(for: first.id)
    let thumb3 = try XCTUnwrap(studio.library.thumbnailImage(for: first))
    XCTAssertFalse(thumb1 === thumb3)

    // Compare baseline image caches while comparing, clears when exiting compare
    studio.comparing = true
    let b1 = try XCTUnwrap(studio.baselineImage(for: first))
    let b2 = try XCTUnwrap(studio.baselineImage(for: first))
    XCTAssertTrue(b1 === b2)
    studio.comparing = false
    XCTAssertNil(studio.baselineImage(for: first))

    // selectAsync generation cancellation: rapid toggles land cleanly on final item
    for _ in 0..<5 {
      studio.selectAsync(first)
      studio.selectAsync(second)
    }
    await studio.waitForSelectionLoad()
    XCTAssertEqual(studio.selected, second.id)
    XCTAssertNotNil(studio.preview)
  }

  // MARK: - 5. PNGFileFastPath Privacy Guard, Batch Ingest & Dedicated $TMPDIR Cleanup

  @MainActor func testPNGFileFastPathPrivacyGuardAndBatchIngest() async throws {
    let dir = try tempDir("batch-ingest")
    let srcDir = try tempDir("batch-src")
    let cleanURL = srcDir.appendingPathComponent("clean.png")
    let gpsURL = srcDir.appendingPathComponent("gps.png")
    let corruptURL = srcDir.appendingPathComponent("corrupt.png")

    let cleanBytes = try Raster.encode(Fixture.card(width: 240, height: 160))
    try cleanBytes.write(to: cleanURL)
    let gpsBytes = try makePNGWithGPSMetadata(size: 160)
    try gpsBytes.write(to: gpsURL)
    try Data("not a png".utf8).write(to: corruptURL)

    XCTAssertTrue(PNGFileFastPath.isDirectCopyablePNG(cleanURL))
    XCTAssertFalse(PNGFileFastPath.isDirectCopyablePNG(gpsURL), "GPS metadata PNG must re-encode to strip PII")
    XCTAssertFalse(PNGFileFastPath.isDirectCopyablePNG(corruptURL))

    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let task = studio.ingest([cleanURL, gpsURL, corruptURL])
    await task.value

    XCTAssertEqual(studio.items.count, 2)
    XCTAssertNotNil(studio.failure, "Corrupt PNG should report an import failure")
    let importedGPS = try XCTUnwrap(studio.items.first { $0.title == "gps" })
    let storedGPS = studio.library.original(importedGPS)
    // Verify GPS dictionary was stripped on import!
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(storedGPS as CFURL, nil))
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    XCTAssertNil(props?[kCGImagePropertyGPSDictionary])
  }

  func testDedicatedTempExportsCleanupAndMacAccessAsync() async throws {
    let root = try tempDir("temp-exports")
    let stale = root.appendingPathComponent("Lumado-" + UUID().uuidString, isDirectory: true)
    let fresh = root.appendingPathComponent("Lumado-" + UUID().uuidString, isDirectory: true)
    let unrelated = root.appendingPathComponent("OtherApp-Folder", isDirectory: true)
    for d in [stale, fresh, unrelated] {
      try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }
    let oldDate = Date().addingTimeInterval(-100_000)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: stale.path)

    let removed = MediaRetention.cleanTemporaryExports(in: root, maxAge: 86_400, now: Date())
    XCTAssertEqual(removed, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))

    // MacAccess async refresh runs off-main and updates state cleanly
    let access = await MainActor.run {
      MacAccess(asyncRead: {
        XCTAssertFalse(Thread.isMainThread)
        return AccessState(screen: true, accessibility: true, microphone: .authorized, camera: .denied)
      })
    }
    await access.refreshNow()
    let state = await MainActor.run { access.state }
    XCTAssertTrue(state.screen)
    XCTAssertEqual(state.microphone, .authorized)
  }

  // MARK: - 6. Unified Multi-Lane Streaming Upload Engine

  func testStreamingConcurrentMultipartServerAndS3AndRewind() async throws {
    let dir = try tempDir("stream-multipart")
    let payloadURL = dir.appendingPathComponent("video.mp4")
    let size = 12 * 1024 * 1024  // 12 MB -> 3 parts of 5 MB, 5 MB, 2 MB
    var bytes = Data(count: size)
    bytes.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      for i in 0..<size { base[i] = UInt8((i &* 31 &+ 7) & 0xFF) }
    }
    try bytes.write(to: payloadURL)
    let expectedDigest = SHA256.hash(data: bytes).shareHex

    // 1) Test ShareFileSliceStream exact read & rewind
    let slice = try ShareFileSliceStream(url: payloadURL, offset: 5 * 1024 * 1024, length: 1024)
    slice.open()
    var readBuf = [UInt8](repeating: 0, count: 1024)
    XCTAssertEqual(slice.read(&readBuf, maxLength: 1024), 1024)
    slice.close()
    XCTAssertEqual(Data(readBuf), bytes.subdata(in: (5 * 1024 * 1024)..<(5 * 1024 * 1024 + 1024)))

    // 2) Test Lumado Server concurrent streaming multipart upload + persisted sha256
    let serverToken = UUID().uuidString
    let serverState = LockedBox<(parts: [Int: Data], digest: String?)>(([:], nil))
    UnifiedShareMockProtocol.register(token: serverToken) { req, body in
      let url = req.url!
      let path = url.path
      if path == "/api/v1/uploads" && req.httpMethod == "POST" {
        let json: [String: Any] = [
          "upload_id": "up-stream-1",
          "part_size": 5 * 1024 * 1024,
          "parts": [
            ["part_number": 1, "url": "https://storage.example.com/p1"],
            ["part_number": 2, "url": "https://storage.example.com/p2"],
            ["part_number": 3, "url": "https://storage.example.com/p3"],
          ],
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      if url.host == "storage.example.com", req.httpMethod == "PUT" {
        let num = Int(url.lastPathComponent.dropFirst())!
        serverState.withLock { $0.parts[num] = body }
        return (
          HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "\"etag-\(num)\""]
          )!, Data()
        )
      }
      if path == "/api/v1/uploads/up-stream-1/complete" {
        let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        serverState.withLock { $0.digest = obj?["sha256"] as? String }
        let json: [String: Any] = [
          "item": [
            "id": "item-123",
            "status": "ready",
            "share_url": "https://lumado.example.com/i/item-123",
          ]
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      throw URLError(.badURL)
    }
    defer { UnifiedShareMockProtocol.unregister(token: serverToken) }

    var serverSettings = ShareSettings()
    serverSettings.destination = .server
    serverSettings.server = "https://lumado.example.com"
    let serverJob = ShareJob(
      captureID: "c1", file: payloadURL, title: "Big Video", settings: serverSettings)
    let serverTransfer = ShareTransfer(
      job: serverJob, file: payloadURL,
      credentials: ShareCredentials(identifier: "", secret: "secret"),
      configuration: UnifiedShareMockProtocol.configuration(token: serverToken))
    let serverDone = try await serverTransfer.run()
    XCTAssertEqual(serverDone.link?.absoluteString, "https://lumado.example.com/i/item-123")
    let finalServer = serverState.withLock { $0 }
    XCTAssertEqual(finalServer.digest, expectedDigest)
    var reassembled = Data()
    for p in 1...3 { reassembled.append(try XCTUnwrap(finalServer.parts[p])) }
    XCTAssertEqual(reassembled, bytes)

    // 3) Test S3 concurrent streaming multipart upload (verifying SigV4 x-amz-content-sha256!)
    let s3Token = UUID().uuidString
    let s3State = LockedBox<(parts: [Int: Data], hashesValid: Bool)>(([:], true))
    UnifiedShareMockProtocol.register(token: s3Token) { req, body in
      let url = req.url!
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      if req.httpMethod == "POST", query.contains(where: { $0.name == "uploads" }) {
        let xml =
          "<InitiateMultipartUploadResult><UploadId>s3-up-1</UploadId></InitiateMultipartUploadResult>"
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          Data(xml.utf8)
        )
      }
      if req.httpMethod == "PUT", let numStr = query.first(where: { $0.name == "partNumber" })?.value,
        let num = Int(numStr)
      {
        let sentHash = req.value(forHTTPHeaderField: "x-amz-content-sha256")
        let actualHash = SHA256.hash(data: body).shareHex
        s3State.withLock {
          $0.parts[num] = body
          if sentHash != actualHash { $0.hashesValid = false }
        }
        return (
          HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "\"s3-\(num)\""])!,
          Data()
        )
      }
      if req.httpMethod == "POST", query.contains(where: { $0.name == "uploadId" }) {
        let xml = "<CompleteMultipartUploadResult></CompleteMultipartUploadResult>"
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          Data(xml.utf8)
        )
      }
      if req.httpMethod == "HEAD" {
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
      }
      throw URLError(.badURL)
    }
    defer { UnifiedShareMockProtocol.unregister(token: s3Token) }

    var s3Settings = ShareSettings()
    s3Settings.destination = .s3
    s3Settings.endpoint = "https://s3.example.com"
    s3Settings.bucket = "bucket"
    s3Settings.region = "us-east-1"
    s3Settings.publicBase = "https://cdn.example.com"
    let s3Job = ShareJob(captureID: "c2", file: payloadURL, title: "S3 Video", settings: s3Settings)
    let s3Transfer = ShareTransfer(
      job: s3Job, file: payloadURL,
      credentials: ShareCredentials(identifier: "AKIA", secret: "SECRET"),
      configuration: UnifiedShareMockProtocol.configuration(token: s3Token))
    let s3Done = try await s3Transfer.run()
    XCTAssertNotNil(s3Done.link)
    let finalS3 = s3State.withLock { $0 }
    XCTAssertTrue(finalS3.hashesValid, "Streamed S3 parts must carry valid SigV4 x-amz-content-sha256")
    var s3Reassembled = Data()
    for p in 1...3 { s3Reassembled.append(try XCTUnwrap(finalS3.parts[p])) }
    XCTAssertEqual(s3Reassembled, bytes)
  }

  @MainActor func testMultiLaneFastScreenshotsBypassStalledLargeVideoAndSerializeGroup() async throws {
    let dir = try tempDir("multi-lane")
    let token = UUID().uuidString
    let largeURL = dir.appendingPathComponent("large.mp4")
    try Data(repeating: 0xAB, count: 6 * 1024 * 1024).write(to: largeURL)
    let smallURLs = try (1...3).map { i -> URL in
      let u = dir.appendingPathComponent("shot-\(i).png")
      try Data(repeating: UInt8(i), count: 8 * 1024).write(to: u)
      return u
    }

    let laneState = LockedBox<(releaseLarge: CheckedContinuation<Void, Never>?, largeStarted: Bool)>(
      (nil, false))

    UnifiedShareMockProtocol.register(token: token) { req, _ in
      let url = req.url!
      let path = url.path
      if path == "/api/v1/uploads" {
        laneState.withLock { $0.largeStarted = true }
        await withCheckedContinuation { cont in
          laneState.withLock { $0.releaseLarge = cont }
        }
        let json: [String: Any] = [
          "item": [
            "id": "large-item",
            "status": "ready",
            "share_url": "https://lumado.example.com/i/large-item",
          ]
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      if path == "/api/v1/items" {
        let id = "small-\(UUID().uuidString.prefix(8))"
        let json: [String: Any] = [
          "item": [
            "id": id,
            "status": "ready",
            "share_url": "https://lumado.example.com/i/\(id)",
          ]
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      throw URLError(.badURL)
    }
    defer { UnifiedShareMockProtocol.unregister(token: token) }

    var settings = ShareSettings()
    settings.destination = .server
    settings.server = "https://lumado.example.com"
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    var sharedCount = 0
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in ShareCredentials(identifier: "", secret: "secret") },
      sessionConfiguration: { UnifiedShareMockProtocol.configuration(token: token) }
    ) { _, _ in
      sharedCount += 1
    }

    // Enqueue stalled 6 MB video first (large lane)
    controller.share(file: largeURL, captureID: "large-cap", title: "Large", groupID: "grp-large")
    for _ in 0..<50 {
      if laneState.withLock({ $0.largeStarted }) { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(laneState.withLock { $0.largeStarted })

    // Enqueue 3 small screenshots while large video is stalled — fast lane must complete ALL 3!
    for (idx, u) in smallURLs.enumerated() {
      controller.share(file: u, captureID: "s-\(idx)", title: "Shot \(idx)", groupID: "grp-\(idx)")
    }
    for _ in 0..<100 {
      if sharedCount >= 3 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(sharedCount, 3, "Fast-lane screenshots must complete while large video is stalled")

    // Release large video and confirm it also finishes cleanly
    let cont = laneState.withLock { state -> CheckedContinuation<Void, Never>? in
      let c = state.releaseLarge
      state.releaseLarge = nil
      return c
    }
    cont?.resume()
    for _ in 0..<100 {
      if sharedCount >= 4 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(sharedCount, 4)
  }

  @MainActor func testGroupIDSerializationUnderMultiLaneConcurrency() async throws {
    let dir = try tempDir("group-serial")
    let token = UUID().uuidString
    let f1 = dir.appendingPathComponent("v1.png")
    let f2 = dir.appendingPathComponent("v2.png")
    let fOther = dir.appendingPathComponent("other.png")
    for (i, u) in [f1, f2, fOther].enumerated() {
      try Data(repeating: UInt8(i + 1), count: 4096).write(to: u)
    }

    let state = LockedBox<(
      v1Started: Bool,
      releaseV1: CheckedContinuation<Void, Never>?,
      v2StartedBeforeV1Done: Bool,
      v1Done: Bool,
      events: [String]
    )>((false, nil, false, false, []))

    UnifiedShareMockProtocol.register(token: token) { req, body in
      let url = req.url!
      let bodyStr = String(decoding: body, as: UTF8.self)
      if bodyStr.contains("Version 1") {
        state.withLock {
          $0.v1Started = true
          $0.events.append("v1-start")
        }
        await withCheckedContinuation { cont in
          state.withLock { $0.releaseV1 = cont }
        }
        state.withLock {
          $0.v1Done = true
          $0.events.append("v1-end")
        }
        let json: [String: Any] = [
          "item": [
            "id": "grp-item-1",
            "status": "ready",
            "share_url": "https://lumado.example.com/i/grp-item-1",
          ]
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      if bodyStr.contains("Version 2") || url.path.contains("/versions") {
        state.withLock {
          if !$0.v1Done { $0.v2StartedBeforeV1Done = true }
          $0.events.append("v2-start")
        }
        let json: [String: Any] = [
          "item": [
            "id": "grp-item-1",
            "status": "ready",
            "share_url": "https://lumado.example.com/i/grp-item-1/v2",
          ]
        ]
        return (
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
          try JSONSerialization.data(withJSONObject: json)
        )
      }
      state.withLock { $0.events.append("other") }
      let json: [String: Any] = [
        "item": [
          "id": "other-item",
          "status": "ready",
          "share_url": "https://lumado.example.com/i/other-item",
        ]
      ]
      return (
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
        try JSONSerialization.data(withJSONObject: json)
      )
    }
    defer { UnifiedShareMockProtocol.unregister(token: token) }

    var settings = ShareSettings()
    settings.destination = .server
    settings.server = "https://lumado.example.com"
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    // Pre-stage v1, v2 (same groupID, different timestamps), and other (different groupID)
    // directly in ShareQueue so SharingController.init schedules them through the multi-lane
    // scheduler and enforces strict groupID ordering on resumed queues.
    let queue = try ShareQueue(directory: dir)
    let jobV1 = ShareJob(
      captureID: "c-v1", file: f1, title: "Version 1", settings: settings, groupID: "same-group")
    try queue.stage(jobV1, source: f1)
    try await Task.sleep(for: .milliseconds(5))
    let jobV2 = ShareJob(
      captureID: "c-v2", file: f2, title: "Version 2", settings: settings, groupID: "same-group")
    try queue.stage(jobV2, source: f2)
    let jobOther = ShareJob(
      captureID: "c-other", file: fOther, title: "Other", settings: settings, groupID: "other-group")
    try queue.stage(jobOther, source: fOther)

    var doneCount = 0
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in ShareCredentials(identifier: "", secret: "secret") },
      sessionConfiguration: { UnifiedShareMockProtocol.configuration(token: token) }
    ) { _, _ in doneCount += 1 }

    // Wait for v1 to start and "other" (different groupID) to finish while v1 is paused!
    for _ in 0..<100 {
      let ok = state.withLock { $0.v1Started && $0.events.contains("other") }
      if ok { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(state.withLock { $0.v1Started })
    XCTAssertTrue(state.withLock { $0.events.contains("other") })
    XCTAssertFalse(state.withLock { $0.v2StartedBeforeV1Done })

    // Now release v1 -> v2 must run strictly AFTER v1
    let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
      let c = s.releaseV1
      s.releaseV1 = nil
      return c
    }
    cont?.resume()
    for _ in 0..<100 {
      if doneCount >= 3 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(doneCount, 3)
    XCTAssertEqual(controller.jobs.count, 3)
    XCTAssertFalse(state.withLock { $0.v2StartedBeforeV1Done })
  }

  func testShareNoRedirectRewindBodyStreamFactoryAndCleanup() throws {
    let dir = try tempDir("rewind-stream")
    let file = dir.appendingPathComponent("slice.bin")
    let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
    try payload.write(to: file)

    let delegate = ShareNoRedirect()
    let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let task = session.uploadTask(withStreamedRequest: URLRequest(url: URL(string: "https://example.invalid")!))
    delegate.registerBodyStream(forTaskIdentifier: task.taskIdentifier) {
      try? ShareFileSliceStream(url: file, offset: 1024, length: 512)
    }
    XCTAssertEqual(delegate.registeredBodyStreamCount, 1)

    // Simulate two retries invoking needNewBodyStream — both must yield identical rewound bytes
    for _ in 0..<2 {
      var provided: InputStream?
      delegate.urlSession(session, task: task) { provided = $0 }
      let stream = try XCTUnwrap(provided)
      stream.open()
      var buf = [UInt8](repeating: 0, count: 512)
      XCTAssertEqual(stream.read(&buf, maxLength: 512), 512)
      stream.close()
      XCTAssertEqual(Data(buf), payload.subdata(in: 1024..<1536))
    }
    delegate.unregisterBodyStream(forTaskIdentifier: task.taskIdentifier)
    XCTAssertEqual(delegate.registeredBodyStreamCount, 0)
  }

  @MainActor func testAppDelegateReleasesClosedPinsFlyoutAndPrefs() throws {
    _ = NSApplication.shared
    let dir = try tempDir("window-leaks")
    let delegate = AppDelegate()
    try delegate.bootstrap(at: dir, isolated: true, eagerSelect: false)
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }

    let img = Fixture.card(width: 320, height: 240)
    delegate.pin(img)
    XCTAssertEqual(delegate.pins.count, 1)
    let pinned = try XCTUnwrap(delegate.pins.first)
    delegate.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: pinned))
    XCTAssertTrue(delegate.pins.isEmpty)
    XCTAssertNil(pinned.contentView)

    delegate.studio.add(img, title: "Fly", showPreview: false)
    let item = try XCTUnwrap(delegate.studio.current)
    delegate.preview(item)
    if let flyout = delegate.flyout {
      delegate.dismissFlyout()
      XCTAssertNil(delegate.flyout)
      XCTAssertNil(flyout.contentView)
    }
  }
}
