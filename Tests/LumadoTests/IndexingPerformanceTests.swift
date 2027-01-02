import AppKit
import Combine
import SQLite3
import XCTest

@testable import Lumado

final class IndexingPerformanceTests: XCTestCase {

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "LumadoIndexingTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  // MARK: - 1. Backwards-compatible Capture decoding & lazy legacy migration

  @MainActor func testLegacyCaptureWithoutSuggestionsDecodesAndMigratesLazily() async throws {
    let dir = try makeTempDir()
    let id = UUID().uuidString
    let group = UUID().uuidString
    let legacyJSON = """
    {
      "id": "\(id)",
      "group": "\(group)",
      "version": 1,
      "created": 700000000,
      "title": "Legacy Row",
      "suffix": "png",
      "art": { "marks": [], "crop": [[0, 0], [1, 1]] },
      "text": "Legacy searchable text",
      "indexed": true
    }
    """
    let decoded = try JSONDecoder().decode(Capture.self, from: Data(legacyJSON.utf8))
    XCTAssertEqual(decoded.id, id)
    XCTAssertEqual(decoded.indexed, true)
    XCTAssertNil(decoded.suggestions)

    // Write the legacy JSON row directly into SQLite (no "suggestions" key) alongside its PNG + thumb.
    let lib = try Library(at: dir)
    let card = Fixture.privateCard()
    try Raster.encode(card).write(to: lib.original(decoded), options: .atomic)
    try lib.thumbnail(decoded, image: card)
    let oldDate = Date().addingTimeInterval(-120)
    try FileManager.default.setAttributes(
      [.modificationDate: oldDate], ofItemAtPath: lib.thumb(decoded).path)

    var db: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(dir.appendingPathComponent("lumado.sqlite").path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    let hex = Data(legacyJSON.utf8).map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(
      sqlite3_exec(db, "INSERT INTO captures VALUES ('\(id)', x'\(hex)')", nil, nil, nil),
      SQLITE_OK)

    // Opening Studio selects the legacy row, sees indexed==true && suggestions==nil,
    // lazily runs OCR once, persists suggestions, and does NOT rewrite the existing thumbnail.
    let studio = try Studio(at: dir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }
    let job = try XCTUnwrap(studio.indexingJobs[id], "Legacy row without suggestions should trigger one-time migration scan")
    await job.value

    XCTAssertNotNil(studio.scans[id])
    XCTAssertFalse(try XCTUnwrap(studio.scans[id]).isEmpty)
    XCTAssertEqual(studio.current?.suggestions, studio.scans[id])

    let thumbAttrs = try FileManager.default.attributesOfItem(atPath: lib.thumb(decoded).path)
    let thumbMtime = try XCTUnwrap(thumbAttrs[.modificationDate] as? Date)
    XCTAssertLessThan(
      abs(thumbMtime.timeIntervalSince(oldDate)), 1.0,
      "Legacy select migration must not rewrite an existing thumbnail")

    // Reopening in a brand-new Studio session hydrates persisted suggestions with ZERO OCR jobs.
    let reopened = try Studio(at: dir)
    defer { for job in reopened.indexingJobs.values { job.cancel() } }
    XCTAssertTrue(reopened.indexingJobs.isEmpty, "Persisted suggestions must skip re-OCR on reopen")
    XCTAssertFalse(reopened.indexing)
    XCTAssertEqual(reopened.scans[id], studio.scans[id])
  }

  // MARK: - 2. Persisted suggestions skip re-OCR and thumbnail rewrite on select

  @MainActor func testPersistedSuggestionsSkipReOCRAndThumbnailRewriteOnSelect() async throws {
    let dir = try makeTempDir()
    var savedIDs = [String]()
    var expectedCounts = [String: Int]()

    do {
      let studio = try Studio(at: dir)
      for i in 0..<3 {
        studio.add(Fixture.privateCard(), title: "Card-\(i)", showPreview: false)
        savedIDs.append(try XCTUnwrap(studio.current?.id))
      }
      let jobs = studio.indexingJobs
      for job in jobs.values { await job.value }
      for id in savedIDs {
        let count = try XCTUnwrap(studio.scans[id]?.count)
        XCTAssertGreaterThan(count, 0)
        expectedCounts[id] = count
      }
    }

    // Backdate every thumbnail so any disk write is detectable.
    let fm = FileManager.default
    let oldDate = Date().addingTimeInterval(-120)
    let lib = try Library(at: dir)
    for item in try lib.load() {
      let thumb = lib.thumb(item)
      XCTAssertTrue(fm.fileExists(atPath: thumb.path))
      try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: thumb.path)
    }

    let reopened = try Studio(at: dir)
    defer { for job in reopened.indexingJobs.values { job.cancel() } }
    XCTAssertTrue(reopened.indexingJobs.isEmpty)

    for item in reopened.items {
      reopened.select(item)
      XCTAssertNil(reopened.indexingJobs[item.id], "Selecting indexed item with suggestions must not spawn OCR")
      XCTAssertEqual(reopened.scans[item.id]?.count, expectedCounts[item.id])
      let attrs = try fm.attributesOfItem(atPath: lib.thumb(item).path)
      let mtime = try XCTUnwrap(attrs[.modificationDate] as? Date)
      XCTAssertLessThan(
        abs(mtime.timeIntervalSince(oldDate)), 1.0,
        "Selecting an unchanged indexed item must not rewrite its thumbnail")
    }
    XCTAssertFalse(reopened.indexing)
  }

  // MARK: - 3. Non-hiding edits preserve indexed/text/scans and update thumbnail off-main

  @MainActor func testNonHidingEditsPreserveIndexedAndSkipOCR() async throws {
    let dir = try makeTempDir()
    let studio = try Studio(at: dir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    studio.add(Fixture.privateCard(), title: "Private", showPreview: false)
    let id = try XCTUnwrap(studio.selected)
    await studio.indexingJobs[id]?.value

    let originalText = try XCTUnwrap(studio.current?.text)
    let originalSuggestions = try XCTUnwrap(studio.current?.suggestions)
    XCTAssertFalse(originalSuggestions.isEmpty)
    XCTAssertEqual(studio.current?.indexed, true)

    let fm = FileManager.default
    let oldDate = Date().addingTimeInterval(-120)
    let thumbURL = studio.library.thumb(try XCTUnwrap(studio.current))
    try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: thumbURL.path)

    // Apply non-hiding marks: arrow, rectangle, highlight, spotlight.
    var art = Artwork()
    let nonHidingKinds: [Tool] = [.arrow, .rectangle, .highlight, .spotlight, .ellipse, .line, .pen]
    for (idx, kind) in nonHidingKinds.enumerated() {
      art.marks.append(
        Mark(
          kind: kind,
          points: [
            CGPoint(x: 0.05 + Double(idx) * 0.04, y: 0.1),
            CGPoint(x: 0.15 + Double(idx) * 0.04, y: 0.2),
          ], width: 4))
      studio.edit(art)
      XCTAssertEqual(studio.current?.indexed, true, "Non-hiding edit (\(kind)) must preserve indexed")
      XCTAssertEqual(studio.current?.text, originalText)
      XCTAssertEqual(studio.current?.suggestions, originalSuggestions)
      XCTAssertEqual(studio.scans[id], originalSuggestions)
      XCTAssertNil(studio.indexingJobs[id], "Non-hiding edit (\(kind)) must not trigger Vision OCR")
    }

    // Wait for the debounced off-main thumbnail update to complete.
    let deadline = Date().addingTimeInterval(3)
    var updated = false
    while Date() < deadline {
      if let mtime = (try? fm.attributesOfItem(atPath: thumbURL.path))?[.modificationDate] as? Date,
        mtime.timeIntervalSince(oldDate) > 1.0
      {
        updated = true
        break
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(updated, "Non-hiding edit should still refresh the sidebar thumbnail off-main")
  }

  // MARK: - 4. Hiding, text, and crop edits trigger re-OCR (and undo restores)

  @MainActor func testHidingTextAndCropEditsTriggerReOCR() async throws {
    let dir = try makeTempDir()
    let studio = try Studio(at: dir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    studio.add(Fixture.privateCard(), title: "Private", showPreview: false)
    let id = try XCTUnwrap(studio.selected)
    await studio.indexingJobs[id]?.value
    XCTAssertEqual(studio.current?.indexed, true)

    let triggeringEdits: [(String, Artwork)] = [
      ("redact", Artwork(marks: [Mark(kind: .redact, points: [.init(x: 0.1, y: 0.1), .init(x: 0.9, y: 0.9)])])),
      ("blur", Artwork(marks: [Mark(kind: .blur, points: [.init(x: 0.1, y: 0.1), .init(x: 0.9, y: 0.9)])])),
      ("pixelate", Artwork(marks: [Mark(kind: .pixelate, points: [.init(x: 0.1, y: 0.1), .init(x: 0.9, y: 0.9)])])),
      ("text", Artwork(marks: [Mark(kind: .text, points: [.init(x: 0.2, y: 0.2)], label: "Note")])),
      ("crop", Artwork(crop: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))),
    ]

    for (label, art) in triggeringEdits {
      // Reset to clean indexed state before each check
      if studio.current?.art != Artwork() {
        studio.edit(Artwork(), record: false)
        await studio.indexingJobs[id]?.value
      }
      XCTAssertEqual(studio.current?.indexed, true)

      studio.edit(art)
      XCTAssertEqual(studio.current?.indexed, false, "\(label) edit must invalidate indexed")
      XCTAssertNil(studio.current?.suggestions, "\(label) edit must clear persisted suggestions")
      XCTAssertNil(studio.scans[id], "\(label) edit must clear live scans until re-OCR finishes")
      XCTAssertNotNil(studio.indexingJobs[id], "\(label) edit must schedule re-OCR")
      await studio.indexingJobs[id]?.value
      XCTAssertEqual(studio.current?.indexed, true)
      XCTAssertNotNil(studio.current?.suggestions)
    }
  }

  // MARK: - 5. Batched prune & batched migration insert

  @MainActor func testBatchedPruneCommitsInOneTransactionAndUnlinksInBackground() async throws {
    let dir = try makeTempDir()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let tiny = try Raster.encode(Fixture.card(width: 64, height: 64))
    var expiredURLs = [URL]()
    var freshIDs = Set<String>()

    do {
      let lib = try Library(at: dir)
      for i in 0..<25 {
        let id = UUID().uuidString
        let item = Capture(
          id: id, group: id, version: 1,
          created: now.addingTimeInterval(-45 * 86_400),
          title: "Old-\(i)", suffix: "png", indexed: true, suggestions: [])
        try lib.store(item, data: tiny)
        try tiny.write(to: lib.thumb(item))
        expiredURLs.append(lib.original(item))
        expiredURLs.append(lib.thumb(item))
      }
      for i in 0..<3 {
        let id = UUID().uuidString
        let item = Capture(
          id: id, group: id, version: 1,
          created: now.addingTimeInterval(-1 * 86_400),
          title: "Fresh-\(i)", suffix: "png", indexed: true, suggestions: [])
        try lib.store(item, data: tiny)
        try tiny.write(to: lib.thumb(item))
        freshIDs.insert(id)
      }
    }

    let studio = try Studio(at: dir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let removed = studio.pruneExpiredCaptures(for: .days30, now: now)
    XCTAssertEqual(removed, 25)
    XCTAssertEqual(Set(studio.items.map(\.id)), freshIDs)
    XCTAssertEqual(Set(try studio.library.load().map(\.id)), freshIDs)

    // Await the background cleanup task and confirm every expired original + thumb was unlinked.
    await studio.cleanupTask?.value
    let fm = FileManager.default
    for url in expiredURLs {
      XCTAssertFalse(fm.fileExists(atPath: url.path), "Expected expired file unlinked: \(url.lastPathComponent)")
    }
    for item in studio.items {
      XCTAssertTrue(fm.fileExists(atPath: studio.library.original(item).path))
      XCTAssertTrue(fm.fileExists(atPath: studio.library.thumb(item).path))
    }
  }

  func testInsertEarlierBatchPreservesDescendingOrder() throws {
    let dir = try makeTempDir()
    let lib = try Library(at: dir)
    let newer = Capture(group: UUID().uuidString, version: 1, title: "Newer", suffix: "png")
    let newest = Capture(group: UUID().uuidString, version: 1, title: "Newest", suffix: "png")
    try lib.save(newer)
    try lib.save(newest)

    let older = (0..<50).map { i in
      Capture(group: UUID().uuidString, version: 1, title: "Old-\(i)", suffix: "png")
    }
    try lib.insertEarlierBatch(older)

    let loaded = try lib.load()
    XCTAssertEqual(loaded.map(\.title), ["Newest", "Newer"] + older.map(\.title))
  }

  // MARK: - 6. Bad-condition stress tests: corrupt/missing files & mid-queue deletion/cancellation

  @MainActor func testCorruptAndMissingFilesInIndexingQueueDoNotStallWorker() async throws {
    let dir = try makeTempDir()
    let lib = try Library(at: dir)

    // Seed 3 unindexed items: valid -> corrupt bytes -> missing file -> valid (newest-first load order)
    let validOld = Capture(group: UUID().uuidString, version: 1, title: "ValidOld", suffix: "png")
    try lib.store(validOld, data: try Raster.encode(Fixture.privateCard()))

    let missing = Capture(group: UUID().uuidString, version: 1, title: "Missing", suffix: "png")
    try lib.save(missing)

    let corrupt = Capture(group: UUID().uuidString, version: 1, title: "Corrupt", suffix: "png")
    try lib.store(corrupt, data: Data("not-a-valid-png-header-bytes".utf8))

    let validNew = Capture(group: UUID().uuidString, version: 1, title: "ValidNew", suffix: "png")
    try lib.store(validNew, data: try Raster.encode(Fixture.card()))

    let studio = try Studio(at: dir)
    let jobs = studio.indexingJobs
    XCTAssertEqual(jobs.count, 4)
    for job in jobs.values { await job.value }

    XCTAssertFalse(studio.indexing, "Worker must clear indexing after encountering corrupt/missing files")
    XCTAssertTrue(studio.indexingJobs.isEmpty)

    let byID = Dictionary(uniqueKeysWithValues: studio.items.map { ($0.id, $0) })
    XCTAssertEqual(byID[validNew.id]?.indexed, true)
    XCTAssertEqual(byID[validOld.id]?.indexed, true)
    XCTAssertNotNil(byID[validOld.id]?.suggestions)
    XCTAssertFalse(byID[validOld.id]?.suggestions?.isEmpty ?? true)
    XCTAssertNotEqual(byID[corrupt.id]?.indexed, true)
    XCTAssertNotEqual(byID[missing.id]?.indexed, true)
  }

  @MainActor func testDeletingItemsMidIndexingQueueNeverResurrectsThumbOrRow() async throws {
    let dir = try makeTempDir()
    let studio = try Studio(at: dir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    var added = [Capture]()
    for i in 0..<8 {
      studio.add(Fixture.card(), title: "Burst-\(i)", showPreview: false)
      added.append(try XCTUnwrap(studio.current))
    }

    // Delete half the items immediately while they are still queued / in debounce.
    let toDelete = Array(added.prefix(4))
    let toKeep = Array(added.suffix(4))
    for item in toDelete {
      studio.remove(item)
    }

    // Wait for all remaining indexing jobs to drain.
    let remainingJobs = studio.indexingJobs
    for job in remainingJobs.values { await job.value }

    XCTAssertFalse(studio.indexing)
    XCTAssertTrue(studio.indexingJobs.isEmpty)
    XCTAssertEqual(Set(studio.items.map(\.id)), Set(toKeep.map(\.id)))
    XCTAssertEqual(Set(try studio.library.load().map(\.id)), Set(toKeep.map(\.id)))

    let fm = FileManager.default
    for item in toDelete {
      XCTAssertNil(studio.scans[item.id])
      XCTAssertFalse(fm.fileExists(atPath: studio.library.original(item).path))
      XCTAssertFalse(fm.fileExists(atPath: studio.library.thumb(item).path))
    }
    for item in toKeep {
      let latest = try XCTUnwrap(studio.items.first { $0.id == item.id })
      XCTAssertEqual(latest.indexed, true)
      XCTAssertNotNil(latest.suggestions)
      XCTAssertTrue(fm.fileExists(atPath: studio.library.thumb(item).path))
    }
  }

  @MainActor func testOCRCompletionCoalescesItemsUpdateIntoSingleMutation() async throws {
    let dir = try makeTempDir()
    let studio = try Studio(at: dir)
    studio.add(Fixture.card(width: 400, height: 220), title: "Coalesce OCR", showPreview: false)
    let added = try XCTUnwrap(studio.current)
    let job = try XCTUnwrap(studio.indexingJobs[added.id])

    var itemMutations = 0
    let cancellable = studio.$items.dropFirst().sink { _ in
      itemMutations += 1
    }
    defer { cancellable.cancel() }

    await job.value

    XCTAssertEqual(
      itemMutations, 1,
      "Completing OCR must emit exactly 1 @Published items mutation instead of 3"
    )
    let updated = try XCTUnwrap(studio.items.first { $0.id == added.id })
    XCTAssertEqual(updated.indexed, true)
    XCTAssertNotNil(updated.suggestions)
  }
}
