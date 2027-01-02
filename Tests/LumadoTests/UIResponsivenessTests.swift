import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class UIResponsivenessTests: XCTestCase {
  private func tempFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lumado-ui-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  private func pixelBytes(_ image: CGImage) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: ctx.data!, count: image.height * image.width * 4)
  }

  private func solidImage(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat)
    -> CGImage
  {
    let ctx = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
  }

  private func countLumadoTempDirs(in dir: URL) -> Int {
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return entries.filter { $0.hasPrefix("Lumado-") }.count
  }

  private func loadFileURL(from provider: NSItemProvider) async throws -> URL {
    try await withCheckedThrowingContinuation { cont in
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { value, error in
        if let error {
          cont.resume(throwing: error)
        } else if let data = value as? Data,
          let url = URL(dataRepresentation: data, relativeTo: nil)
        {
          cont.resume(returning: url)
        } else if let url = value as? URL {
          cont.resume(returning: url)
        } else {
          cont.resume(throwing: Problem("Missing file URL"))
        }
      }
    }
  }

  private func loadPNGData(from provider: NSItemProvider) async throws -> Data {
    try await withCheckedThrowingContinuation { cont in
      _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
        if let error {
          cont.resume(throwing: error)
        } else if let data {
          cont.resume(returning: data)
        } else {
          cont.resume(throwing: Problem("Missing PNG data"))
        }
      }
    }
  }

  @MainActor func testCompareBaselineCacheHitInvalidationAndRelease() throws {
    let studio = try Studio(at: tempFolder())
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let red = solidImage(width: 240, height: 120, red: 0.9, green: 0.1, blue: 0.1)
    let green = solidImage(width: 240, height: 120, red: 0.1, green: 0.8, blue: 0.2)
    let blue = solidImage(width: 240, height: 120, red: 0.1, green: 0.2, blue: 0.9)

    studio.add(red, title: "Compare Cache", showPreview: false)
    let v1 = try XCTUnwrap(studio.current)
    studio.add(green, prior: v1, showPreview: false)
    let v2 = try XCTUnwrap(studio.current)
    studio.add(blue, prior: v2, showPreview: false)
    let v3 = try XCTUnwrap(studio.current)
    studio.indexingJobs.values.forEach { $0.cancel() }

    XCTAssertFalse(studio.hasCachedBaseline)
    XCTAssertNil(studio.baselineImage(for: v2))

    // Entering Compare mode caches the rendered baseline and returns the identical CGImage on repeat calls.
    studio.comparing = true
    let previous = try XCTUnwrap(studio.previous)
    XCTAssertEqual(previous.id, v2.id)
    let first = try XCTUnwrap(studio.baselineImage(for: previous))
    XCTAssertTrue(studio.hasCachedBaseline)
    XCTAssertEqual(studio.cachedBaselineID, v2.id)
    let second = try XCTUnwrap(studio.baselineImage(for: previous))
    XCTAssertTrue(first === second, "Repeat Compare evals must hit the cached CGImage")

    // Rapidly switching baselines updates the cached image immediately.
    for _ in 0..<5 {
      studio.baselineID = v1.id
      let imgV1 = try XCTUnwrap(studio.baselineImage(for: try XCTUnwrap(studio.previous)))
      XCTAssertEqual(studio.cachedBaselineID, v1.id)
      XCTAssertEqual(pixelBytes(imgV1), pixelBytes(red))

      studio.baselineID = v2.id
      let imgV2 = try XCTUnwrap(studio.baselineImage(for: try XCTUnwrap(studio.previous)))
      XCTAssertEqual(studio.cachedBaselineID, v2.id)
      XCTAssertEqual(pixelBytes(imgV2), pixelBytes(green))
    }

    // Editing baseline artwork invalidates stale pixels on next Compare lookup.
    studio.select(v1)
    let cover = Artwork(marks: [
      Mark(kind: .redact, points: [CGPoint(x: 0.0, y: 0.0), CGPoint(x: 1.0, y: 1.0)])
    ])
    studio.edit(cover)
    let v1Edited = try XCTUnwrap(studio.current)
    studio.select(v3)
    studio.comparing = true
    studio.baselineID = v1Edited.id
    let redactedBaseline = try XCTUnwrap(studio.baselineImage(for: v1Edited))
    XCTAssertNotEqual(pixelBytes(redactedBaseline), pixelBytes(red))

    // Leaving Compare mode immediately releases the cached CGImage.
    studio.comparing = false
    XCTAssertFalse(studio.hasCachedBaseline)
    XCTAssertNil(studio.cachedBaselineID)

    // Deleting the cached baseline clears the cache immediately.
    studio.comparing = true
    studio.baselineID = v2.id
    XCTAssertNotNil(studio.baselineImage(for: v2))
    XCTAssertTrue(studio.hasCachedBaseline)
    studio.remove(v2)
    XCTAssertFalse(studio.hasCachedBaseline)
  }

  @MainActor func testLazyDragProviderFastPathEditedRenderAndErrors() async throws {
    let studio = try Studio(at: tempFolder())
    let dragTmp = try tempFolder()
    studio.exportTempDirectory = dragTmp
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let baseImg = Fixture.card(width: 480, height: 240)
    studio.add(baseImg, title: "Unedited Shot", showPreview: false)
    let unedited = try XCTUnwrap(studio.current)

    studio.add(baseImg, title: "Edited Shot", showPreview: false)
    let redact = Artwork(marks: [
      Mark(kind: .redact, points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9)])
    ])
    studio.edit(redact)
    let edited = try XCTUnwrap(studio.current)
    let expectedEdited = try XCTUnwrap(studio.preview)

    // Select a different item so both targets are unselected.
    studio.add(Fixture.card(width: 320, height: 160, palette: 1), title: "Other", showPreview: false)
    studio.indexingJobs.values.forEach { $0.cancel() }

    // Cancelled drags must create zero temporary directories.
    let uneditedProvider = studio.dragProvider(for: unedited)
    let editedProvider = studio.dragProvider(for: edited)
    XCTAssertEqual(countLumadoTempDirs(in: dragTmp), 0, "Initiating drag must not eagerly write temp files")
    XCTAssertEqual(uneditedProvider.suggestedName, "Unedited Shot.png")
    XCTAssertEqual(editedProvider.suggestedName, "Edited Shot.png")
    XCTAssertTrue(uneditedProvider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    XCTAssertTrue(uneditedProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))
    XCTAssertTrue(editedProvider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    XCTAssertTrue(editedProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))

    // Unedited drop fast-path: exact original bytes copied to a temp dir (never pointing to library dir).
    let originalBytes = try Data(contentsOf: studio.library.original(unedited))
    let droppedUneditedURL = try await loadFileURL(from: uneditedProvider)
    defer { try? FileManager.default.removeItem(at: droppedUneditedURL.deletingLastPathComponent()) }
    XCTAssertNotEqual(
      droppedUneditedURL.deletingLastPathComponent().standardizedFileURL,
      studio.library.directory.standardizedFileURL)
    XCTAssertEqual(try Data(contentsOf: droppedUneditedURL), originalBytes)
    let droppedUneditedData = try await loadPNGData(from: uneditedProvider)
    XCTAssertEqual(droppedUneditedData, originalBytes)

    // Edited drop renders off-main with all redactions flattened.
    let droppedEditedURL = try await loadFileURL(from: editedProvider)
    defer { try? FileManager.default.removeItem(at: droppedEditedURL.deletingLastPathComponent()) }
    let droppedEditedImage = try Raster.load(droppedEditedURL)
    XCTAssertEqual(pixelBytes(droppedEditedImage), pixelBytes(expectedEdited))
    let droppedEditedData = try await loadPNGData(from: editedProvider)
    let decodedFromData = try XCTUnwrap(NSBitmapImageRep(data: droppedEditedData)?.cgImage)
    XCTAssertEqual(pixelBytes(decodedFromData), pixelBytes(expectedEdited))

    // Non-image (MP4) lazy drag provider exposes file URL + MPEG-4 representation without copying.
    let mp4Src = try tempFolder().appendingPathComponent("clip.mp4")
    let mp4Bytes = Data("synthetic-mp4-content".utf8)
    try mp4Bytes.write(to: mp4Src)
    studio.ingest(mp4Src)
    let mp4Item = try XCTUnwrap(studio.current)
    let mp4Provider = studio.dragProvider(for: mp4Item)
    XCTAssertEqual(mp4Provider.suggestedName, "clip.mp4")
    XCTAssertTrue(mp4Provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    XCTAssertTrue(mp4Provider.hasItemConformingToTypeIdentifier(UTType.mpeg4Movie.identifier))
    let mp4URL = try await loadFileURL(from: mp4Provider)
    XCTAssertEqual(mp4URL.standardizedFileURL, studio.library.original(mp4Item).standardizedFileURL)

    // Deleted item & missing file fail gracefully without leaking temp directories.
    let tmpBeforeErrors = countLumadoTempDirs(in: dragTmp)
    let deletedProvider = studio.dragProvider(
      for: Capture(group: UUID().uuidString, version: 1, title: "Deleted", suffix: "png"))
    do {
      _ = try await loadFileURL(from: deletedProvider)
      XCTFail("Expected error when dropping deleted item")
    } catch {}
    XCTAssertEqual(countLumadoTempDirs(in: dragTmp), tmpBeforeErrors)

    try FileManager.default.removeItem(at: studio.library.original(unedited))
    let missingProvider = studio.dragProvider(for: unedited)
    do {
      _ = try await loadFileURL(from: missingProvider)
      XCTFail("Expected error when dropping item with missing file on disk")
    } catch {}
    XCTAssertEqual(countLumadoTempDirs(in: dragTmp), tmpBeforeErrors)
  }

  @MainActor func testThumbnailCacheHitInvalidationEvictionAndRemoval() throws {
    let dir = try tempFolder()
    let library = try Library(at: dir)
    let red = solidImage(width: 200, height: 120, red: 0.9, green: 0.1, blue: 0.1)
    let blue = solidImage(width: 200, height: 120, red: 0.1, green: 0.2, blue: 0.9)

    let item = Capture(group: UUID().uuidString, version: 1, title: "Thumb", suffix: "png")
    try library.store(item, data: try Raster.encode(red))
    try library.thumbnail(item, image: red)

    let first = try XCTUnwrap(library.thumbnailImage(for: item))
    let second = try XCTUnwrap(library.thumbnailImage(for: item))
    XCTAssertTrue(first === second, "Repeat thumbnail lookups must return cached NSImage")

    // Rewriting thumbnail immediately invalidates and replaces the cached image.
    try library.thumbnail(item, image: blue)
    let updated = try XCTUnwrap(library.thumbnailImage(for: item))
    XCTAssertFalse(first === updated, "Rewritten thumbnail must invalidate cache immediately")
    let updatedCG = try XCTUnwrap(updated.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let rep = NSBitmapImageRep(cgImage: updatedCG)
    let color = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
    XCTAssertGreaterThan(color.blueComponent, 0.7)
    XCTAssertLessThan(color.redComponent, 0.3)

    // Removing the item immediately evicts the cached thumbnail.
    try library.remove(item)
    XCTAssertNil(library.thumbnailImage(for: item))

    // Bounded NSCache (countLimit = 200) transparently reloads evicted thumbnails from disk.
    var many = [Capture]()
    for i in 0..<220 {
      let c = Capture(group: UUID().uuidString, version: 1, title: "Many \(i)", suffix: "png")
      try library.thumbnail(c, image: red)
      many.append(c)
    }
    XCTAssertNotNil(library.thumbnailImage(for: many[0]))
    XCTAssertNotNil(library.thumbnailImage(for: many[219]))
  }

  @MainActor func testMemoizedFilteredItemsAndO1Lookups() throws {
    let studio = try Studio(at: tempFolder())
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    var items = [Capture]()
    for i in 0..<500 {
      var c = Capture(group: "g-\(i % 250)", version: i < 250 ? 1 : 2, title: "Item \(i)", suffix: "png", indexed: true)
      c.text = i == 42 ? "secret-invoice-token" : "standard text \(i)"
      items.append(c)
    }
    studio.items = items
    studio.selected = items[255].id

    // Empty query returns all items without scanning.
    XCTAssertEqual(studio.filteredItems.count, 500)
    XCTAssertEqual(studio.current?.id, items[255].id)
    XCTAssertEqual(studio.earlierVersions.map(\.id), [items[5].id])
    XCTAssertEqual(studio.previous?.id, items[5].id)

    // Query filters once and stays stable across unrelated UI state changes.
    studio.query = "secret-invoice-token"
    XCTAssertEqual(studio.filteredItems.map(\.id), [items[42].id])
    studio.zoom = 2.0
    studio.tool = .blur
    studio.notice = "Updated"
    XCTAssertEqual(studio.filteredItems.map(\.id), [items[42].id])

    // Zero-match query yields empty filteredItems without needing a second scan.
    studio.query = "does-not-exist-anywhere"
    XCTAssertTrue(studio.filteredItems.isEmpty)

    // QuickCapture matching() caches independently without touching studio.query and invalidates on items mutation.
    XCTAssertEqual(studio.matching("Item 499").map(\.id), [items[499].id])
    XCTAssertEqual(studio.query, "does-not-exist-anywhere")

    var added = Capture(group: "new-g", version: 1, title: "Fresh", suffix: "png", indexed: true)
    added.text = "does-not-exist-anywhere"
    studio.items.insert(added, at: 0)
    XCTAssertEqual(studio.filteredItems.map(\.id), [added.id])
    XCTAssertEqual(studio.matching("Fresh").map(\.id), [added.id])
  }

  @MainActor func testAtomicAPFSSaveNewOverwriteSamePathAndMissingSource() throws {
    let dir = try tempFolder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let outDir = try tempFolder()
    let srcMP4 = outDir.appendingPathComponent("recording.mp4")
    var payload = Data(count: 2 * 1024 * 1024)
    payload.withUnsafeMutableBytes { buf in
      for i in 0..<buf.count { buf[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
    }
    try payload.write(to: srcMP4)
    studio.ingest(srcMP4)
    let mp4Item = try XCTUnwrap(studio.current)

    // New destination file.
    let destNew = outDir.appendingPathComponent("exported-new.mp4")
    try studio.writeFile(for: mp4Item, to: destNew)
    XCTAssertEqual(try Data(contentsOf: destNew), payload)

    // Overwrite existing file atomically.
    let destOverwrite = outDir.appendingPathComponent("exported-existing.mp4")
    try Data("stale-bytes".utf8).write(to: destOverwrite)
    try studio.writeFile(for: mp4Item, to: destOverwrite)
    XCTAssertEqual(try Data(contentsOf: destOverwrite), payload)

    // Same-path save is a safe no-op.
    let original = studio.library.original(mp4Item)
    try Studio.copyFileAtomically(from: original, to: original)
    XCTAssertEqual(try Data(contentsOf: original), payload)

    // Zero leftover temporary files in output folder.
    let files = try FileManager.default.contentsOfDirectory(atPath: outDir.path)
    XCTAssertFalse(files.contains { $0.contains(".lumado-") && $0.hasSuffix(".tmp") })

    // Missing source throws cleanly and leaves existing destination untouched.
    try FileManager.default.removeItem(at: original)
    let untouched = outDir.appendingPathComponent("untouched.mp4")
    let sentinel = Data("keep-me".utf8)
    try sentinel.write(to: untouched)
    XCTAssertThrowsError(try studio.writeFile(for: mp4Item, to: untouched))
    XCTAssertEqual(try Data(contentsOf: untouched), sentinel)

    // Image saves: unedited PNG fast-path, edited PNG render, and JPEG export.
    let img = Fixture.card(width: 240, height: 120)
    studio.add(img, title: "Image Save", showPreview: false)
    let uneditedImg = try XCTUnwrap(studio.current)
    let pngDest = outDir.appendingPathComponent("unedited.png")
    try studio.writeFile(for: uneditedImg, to: pngDest)
    XCTAssertEqual(try Data(contentsOf: pngDest), try Data(contentsOf: studio.library.original(uneditedImg)))

    let jpgDest = outDir.appendingPathComponent("exported.jpg")
    try studio.writeFile(for: uneditedImg, to: jpgDest, jpegQuality: 0.85)
    XCTAssertEqual(Array(try Data(contentsOf: jpgDest).prefix(2)), [0xFF, 0xD8])
  }

  func testAtomicReplaceUnsupportedFallbackAndErrorPreservation() throws {
    let dir = try tempFolder()
    let fm = FileManager.default

    // 1. Direct NSFeatureUnsupportedError falls back to remove + move.
    let dest1 = dir.appendingPathComponent("smb-target.mp4")
    let temp1 = dir.appendingPathComponent(".smb-target.mp4.lumado-1.tmp")
    try Data("old-smb-bytes".utf8).write(to: dest1)
    try Data("new-smb-bytes".utf8).write(to: temp1)
    try Studio.replaceFileAtomically(at: dest1, with: temp1, fileManager: fm) { _, _ in
      throw CocoaError(.featureUnsupported)
    }
    XCTAssertEqual(try Data(contentsOf: dest1), Data("new-smb-bytes".utf8))
    XCTAssertFalse(fm.fileExists(atPath: temp1.path))

    // 2. CocoaError wrapping POSIX ENOTSUP falls back cleanly.
    let dest2 = dir.appendingPathComponent("fuse-target.mp4")
    let temp2 = dir.appendingPathComponent(".fuse-target.mp4.lumado-2.tmp")
    try Data("old-fuse".utf8).write(to: dest2)
    try Data("new-fuse".utf8).write(to: temp2)
    let wrappedENOTSUP = NSError(
      domain: NSCocoaErrorDomain,
      code: CocoaError.fileWriteUnknown.rawValue,
      userInfo: [
        NSUnderlyingErrorKey: NSError(
          domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOTSUP.rawValue))
      ])
    XCTAssertTrue(Studio.isReplaceUnsupportedError(wrappedENOTSUP))
    try Studio.replaceFileAtomically(at: dest2, with: temp2, fileManager: fm) { _, _ in
      throw wrappedENOTSUP
    }
    XCTAssertEqual(try Data(contentsOf: dest2), Data("new-fuse".utf8))
    XCTAssertFalse(fm.fileExists(atPath: temp2.path))

    // 3. Direct POSIX EXDEV falls back cleanly.
    let dest3 = dir.appendingPathComponent("exfat-target.mp4")
    let temp3 = dir.appendingPathComponent(".exfat-target.mp4.lumado-3.tmp")
    try Data("old-exfat".utf8).write(to: dest3)
    try Data("new-exfat".utf8).write(to: temp3)
    let exdev = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EXDEV.rawValue))
    XCTAssertTrue(Studio.isReplaceUnsupportedError(exdev))
    try Studio.replaceFileAtomically(at: dest3, with: temp3, fileManager: fm) { _, _ in
      throw exdev
    }
    XCTAssertEqual(try Data(contentsOf: dest3), Data("new-exfat".utf8))
    XCTAssertFalse(fm.fileExists(atPath: temp3.path))

    // 4. Non-unsupported errors (e.g. permission denied) must NOT delete dest.
    let dest4 = dir.appendingPathComponent("protected.mp4")
    let temp4 = dir.appendingPathComponent(".protected.mp4.lumado-4.tmp")
    try Data("keep-intact".utf8).write(to: dest4)
    try Data("replacement".utf8).write(to: temp4)
    let noPerm = CocoaError(.fileWriteNoPermission)
    XCTAssertFalse(Studio.isReplaceUnsupportedError(noPerm))
    XCTAssertThrowsError(
      try Studio.replaceFileAtomically(at: dest4, with: temp4, fileManager: fm) { _, _ in
        throw noPerm
      }
    )
    XCTAssertEqual(try Data(contentsOf: dest4), Data("keep-intact".utf8))
    try? fm.removeItem(at: temp4)
  }

  func testUnicodeSafeUTF8SearchFastPathParity() {
    let samples: [(title: String, text: String)] = [
      ("Invoice #1042", "Quarterly billing summary for ACME Corp"),
      ("Lumado’s — Release Notes", "Compare mode • faster search → zero lag…"),
      ("café receipt", "espresso and croissant"),
      ("NFD cafe\u{0301}", "accented cafe\u{0301} order"),
      ("NFD cafe\u{0301} cafe", "plain copy too"),
      ("Straße 42", "Berlin Hauptstraße"),
      ("baß guitar", "deep low end"),
      ("ﬁle manager", "oﬃce ﬂow and ﬁles"),
      ("100K lab note", "Kelvin scale measurement"),
      ("math x⁰ + y²", "step ① complete"),
      ("zwnj e\u{200C} test", "combining a\u{20DD} mark"),
      ("short", "hi"),
      ("", "Lumado’s"),
      ("invoice→paid", "status—complete’s"),
    ]

    let queries = [
      "", "i", "in", "inv", "invoice", "INVOICE", "acme", "lumado", "zero lag",
      "cafe", "caf", "café", "cafe\u{0301}", "e", "a",
      "s", "ss", "strasse", "b", "ba", "bas", "bass",
      "f", "fi", "file", "fl", "ffi", "office",
      "k", "0", "1", "2", "paid", "status", "complete",
      "missing", "—", "→", "’", "   ", "invoice ",
    ]

    var mismatches = 0
    for (title, text) in samples {
      var capture = Capture(group: "g", version: 1, title: title, suffix: "png", indexed: true)
      capture.text = text
      for q in queries {
        let expected =
          q.isEmpty || title.localizedCaseInsensitiveContains(q)
          || text.localizedCaseInsensitiveContains(q)
        let actual = capture.matches(q)
        if actual != expected {
          mismatches += 1
          XCTFail(
            "Parity mismatch for title=\(title.debugDescription) text=\(text.debugDescription) query=\(q.debugDescription): actual=\(actual) expected=\(expected)"
          )
        }
      }
    }
    XCTAssertEqual(mismatches, 0)

    // Verify Turkish, Azeri, and Taroko locales disable the ASCII fast-path and match Foundation.
    for localeID in ["tr_TR", "az_Latn_AZ", "trv_TW"] {
      let loc = Locale(identifier: localeID)
      XCTAssertFalse(Capture.SearchQuery.supportsASCIIFastPath(for: loc))
      let compiled = Capture.SearchQuery("invoice", locale: loc)
      XCTAssertFalse(compiled.usesASCIIFastPath)
      var cap = Capture(group: "g", version: 1, title: "INVOICE", suffix: "png", indexed: true)
      cap.text = "istanbul"
      let expected =
        cap.title.range(of: "invoice", options: [.caseInsensitive], locale: loc) != nil
        || cap.text.range(of: "invoice", options: [.caseInsensitive], locale: loc) != nil
      XCTAssertEqual(compiled.matches(cap), expected)
    }
    XCTAssertTrue(Capture.SearchQuery.supportsASCIIFastPath(for: Locale(identifier: "en_US")))
  }

  @MainActor func testIncrementalPrefixNarrowingWithUnicodeReentry() throws {
    let studio = try Studio(at: tempFolder())
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let entries: [(String, String)] = [
      ("Invoice #1", "Paid via ACH — Lumado’s → ok"),
      ("baß solo", "acoustic track"),
      ("basset hound", "park photo"),
      ("Straße map", "old town"),
      ("ﬁle explorer", "oﬃce docs"),
      ("cafe\u{0301} menu", "latte"),
      ("Invoice #2", "Pending review • urgent"),
      ("bass line", "studio session"),
      ("plain item", "nothing special"),
    ]
    studio.items = entries.enumerated().map { idx, pair in
      var c = Capture(group: "g-\(idx)", version: 1, title: pair.0, suffix: "png", indexed: true)
      c.text = pair.1
      return c
    }

    func oracle(_ q: String) -> [String] {
      if q.isEmpty { return studio.items.map(\.id) }
      return studio.items.filter {
        $0.title.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q)
      }.map(\.id)
    }

    // Sequence tests: s -> ss (baß & Straße enter!), b -> ba -> bas -> bass (baß drops at bas, re-enters at bass in exact order!),
    // f -> fi -> file (ﬁle enters!), i -> in -> inv -> invoice, backspace, whitespace transitions.
    let sequence = [
      "s", "ss", "",
      "b", "ba", "bas", "bass", "",
      "f", "fi", "file", "",
      "i", "in", "inv", "invo", "invoi", "invoic", "invoice", "inv", "inv ", "invoice", "",
      "c", "ca", "caf", "cafe", "cafe\u{0301}", "",
    ]

    for q in sequence {
      studio.query = q
      XCTAssertEqual(
        studio.filteredItems.map(\.id), oracle(q),
        "filteredItems mismatch at query=\(q.debugDescription)"
      )
    }

    // Same sequence through QuickCapture's independent matching(_:) cache.
    studio.query = ""
    for q in sequence {
      XCTAssertEqual(
        studio.matching(q).map(\.id), oracle(q),
        "matching(_:) mismatch at query=\(q.debugDescription)"
      )
    }
  }
}
