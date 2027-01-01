import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class BatchIngestPerformanceTests: XCTestCase {
  private func freshFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lumado-batch-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  private func makeRotatedImageData(
    _ image: CGImage, type: UTType, orientation: Int
  ) throws -> Data {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw Problem("Cannot create image destination.") }
    CGImageDestinationAddImage(
      dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Problem("Cannot finalize rotated image.") }
    return data as Data
  }

  private func makeAnimatedAPNGData(_ frame1: CGImage, _ frame2: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 2, nil)
    else { throw Problem("Cannot create APNG destination.") }
    CGImageDestinationSetProperties(
      dest,
      [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
    let frameProps =
      [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]] as CFDictionary
    CGImageDestinationAddImage(dest, frame1, frameProps)
    CGImageDestinationAddImage(dest, frame2, frameProps)
    guard CGImageDestinationFinalize(dest) else { throw Problem("Cannot finalize APNG.") }
    return data as Data
  }

  private func makeOversizedIHDRPNG(width: UInt32, height: UInt32) -> Data {
    // Minimal structurally formatted PNG with IHDR dimensions exceeding Raster.maxPixels.
    var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    // IHDR length = 13
    bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
    bytes.append(contentsOf: [0x49, 0x48, 0x44, 0x52])  // IHDR
    var wBE = width.bigEndian
    var hBE = height.bigEndian
    withUnsafeBytes(of: &wBE) { bytes.append(contentsOf: $0) }
    withUnsafeBytes(of: &hBE) { bytes.append(contentsOf: $0) }
    bytes.append(contentsOf: [8, 6, 0, 0, 0])  // 8-bit RGBA
    bytes.append(contentsOf: [0, 0, 0, 0])  // dummy CRC
    // Minimal IDAT
    bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x01, 0x49, 0x44, 0x41, 0x54, 0x00, 0, 0, 0, 0])
    // Valid IEND
    bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    return bytes
  }

  @MainActor func testDirectCopyablePNGValidationEdgeCases() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let card = Fixture.card(width: 400, height: 200)
    let validPNG = try Raster.encode(card)
    let validURL = dir.appendingPathComponent("valid.png")
    try validPNG.write(to: validURL)
    XCTAssertTrue(Raster.isDirectCopyablePNG(validURL))
    XCTAssertTrue(Raster.isDirectCopyablePNG(validPNG))

    // 1. EXIF-rotated PNG (Orientation 6 = 90° CW -> 400x200 becomes 200x400 upright)
    let rotatedPNG = try makeRotatedImageData(card, type: .png, orientation: 6)
    let rotatedPNGURL = dir.appendingPathComponent("rotated.png")
    try rotatedPNG.write(to: rotatedPNGURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(rotatedPNGURL))
    XCTAssertFalse(Raster.isDirectCopyablePNG(rotatedPNG))
    studio.ingest(rotatedPNGURL)
    XCTAssertNil(studio.failure)
    let rotatedItem = try XCTUnwrap(studio.current)
    let storedRotated = try Raster.load(studio.library.original(rotatedItem))
    XCTAssertEqual(storedRotated.width, 200)
    XCTAssertEqual(storedRotated.height, 400)

    // 2. Truncated PNGs (half, 45 bytes, 1 byte off end, empty)
    for (name, slice) in [
      ("half.png", validPNG.prefix(validPNG.count / 2)),
      ("short45.png", validPNG.prefix(45)),
      ("minus1.png", validPNG.dropLast(1)),
      ("empty.png", Data()),
    ] {
      let url = dir.appendingPathComponent(name)
      try slice.write(to: url)
      XCTAssertFalse(Raster.isDirectCopyablePNG(url), "Expected false for \(name)")
      XCTAssertFalse(Raster.isDirectCopyablePNG(Data(slice)), "Expected false for \(name) data")
    }

    // 3. .png file containing JPEG bytes -> rejected by fast-path, falls back cleanly to decode+re-encode
    let jpegBytes = try Raster.encode(card, jpeg: 0.9)
    let fakePNGURL = dir.appendingPathComponent("jpeg_disguised.png")
    try jpegBytes.write(to: fakePNGURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(fakePNGURL))
    XCTAssertFalse(Raster.isDirectCopyablePNG(jpegBytes))
    studio.ingest(fakePNGURL)
    XCTAssertNil(studio.failure)
    let converted = try XCTUnwrap(studio.current)
    XCTAssertTrue(Raster.isDirectCopyablePNG(studio.library.original(converted)))

    // 4. Animated APNG -> rejected by fast-path, falls back cleanly
    let apngBytes = try makeAnimatedAPNGData(card, Fixture.card(width: 400, height: 200, palette: 1))
    let apngURL = dir.appendingPathComponent("anim.png")
    try apngBytes.write(to: apngURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(apngURL))
    XCTAssertFalse(Raster.isDirectCopyablePNG(apngBytes))
    studio.ingest(apngURL)
    XCTAssertNil(studio.failure)
    XCTAssertEqual(studio.current?.title, "anim")

    // 5. Oversized >100 MP PNG header -> rejected
    let hugeHeader = makeOversizedIHDRPNG(width: 20_000, height: 20_000)
    let hugeURL = dir.appendingPathComponent("huge.png")
    try hugeHeader.write(to: hugeURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(hugeURL))
    XCTAssertFalse(Raster.isDirectCopyablePNG(hugeHeader))

    // 6. Symlink to valid PNG -> rejected by direct-copy fast-path so Library never stores a symlink
    let symlinkURL = dir.appendingPathComponent("link.png")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(symlinkURL))
    studio.ingest(symlinkURL)
    XCTAssertNil(studio.failure)
    let linkedItem = try XCTUnwrap(studio.current)
    try FileManager.default.removeItem(at: validURL)
    XCTAssertEqual(try Raster.load(studio.library.original(linkedItem)).width, 400)

    // 7. Directory named folder.png -> rejected
    let folderPNG = dir.appendingPathComponent("folder.png")
    try FileManager.default.createDirectory(at: folderPNG, withIntermediateDirectories: true)
    XCTAssertFalse(Raster.isDirectCopyablePNG(folderPNG))
  }

  private func makePNGWithProperties(_ image: CGImage, properties: [CFString: Any]) throws -> Data {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { throw Problem("Cannot create PNG destination.") }
    CGImageDestinationAddImage(dest, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Problem("Cannot finalize PNG.") }
    return data as Data
  }

  @MainActor func testDirectCopyablePNGStripsPrivateGPSExifTIFFMetadata() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let card = Fixture.card(width: 320, height: 180)

    // Benign 144 DPI Retina PNG (ImageIO synthesizes {Exif} geometry + {TIFF} DPI keys) still uses APFS fast-path.
    let retinaPNG = try makePNGWithProperties(
      card, properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
    let retinaURL = dir.appendingPathComponent("retina.png")
    try retinaPNG.write(to: retinaURL)
    XCTAssertTrue(Raster.isDirectCopyablePNG(retinaURL))
    XCTAssertTrue(Raster.isDirectCopyablePNG(retinaPNG))

    // 1. PNG with GPS + EXIF + TIFF metadata must bypass direct copy on file ingest AND strip metadata.
    let privatePNG = try makePNGWithProperties(
      card,
      properties: [
        kCGImagePropertyGPSDictionary: [
          kCGImagePropertyGPSLatitude: 37.7749,
          kCGImagePropertyGPSLongitude: 122.4194,
        ],
        kCGImagePropertyExifDictionary: [
          kCGImagePropertyExifUserComment: "private-user-comment",
          kCGImagePropertyExifDateTimeOriginal: "2026:01:01 12:00:00",
        ],
        kCGImagePropertyTIFFDictionary: [
          kCGImagePropertyTIFFMake: "Apple",
          kCGImagePropertyTIFFModel: "iPhone 16 Pro",
        ],
      ])
    let privateURL = dir.appendingPathComponent("private-gps-exif.png")
    try privatePNG.write(to: privateURL)
    XCTAssertFalse(Raster.isDirectCopyablePNG(privateURL))
    XCTAssertFalse(Raster.isDirectCopyablePNG(privatePNG))

    studio.ingest(privateURL)
    XCTAssertNil(studio.failure)
    let ingested = try XCTUnwrap(studio.current)
    let storedURL = studio.library.original(ingested)
    let storedSource = try XCTUnwrap(CGImageSourceCreateWithURL(storedURL as CFURL, nil))
    let storedProps = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(storedSource, 0, nil) as? [CFString: Any])
    XCTAssertNil(storedProps[kCGImagePropertyGPSDictionary])
    XCTAssertNil(storedProps[kCGImagePropertyTIFFDictionary])
    let storedExif = storedProps[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    XCTAssertNil(storedExif[kCGImagePropertyExifUserComment])
    XCTAssertNil(storedExif[kCGImagePropertyExifDateTimeOriginal])
    XCTAssertTrue(Raster.isDirectCopyablePNG(storedURL))

    // 2. Individual metadata families (EXIF-only, TIFF-only, GPS-only, PNG text) all reject direct copy.
    let gpsOnly = try makePNGWithProperties(
      card,
      properties: [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 40.7128]
      ])
    XCTAssertFalse(Raster.isDirectCopyablePNG(gpsOnly))

    let exifOnly = try makePNGWithProperties(
      card,
      properties: [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret"]
      ])
    XCTAssertFalse(Raster.isDirectCopyablePNG(exifOnly))

    let tiffOnly = try makePNGWithProperties(
      card,
      properties: [
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon"]
      ])
    XCTAssertFalse(Raster.isDirectCopyablePNG(tiffOnly))

    let pngTextOnly = try makePNGWithProperties(
      card,
      properties: [
        kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGAuthor: "Alice"]
      ])
    XCTAssertFalse(Raster.isDirectCopyablePNG(pngTextOnly))

    // 3. Pasting raw PNG bytes containing GPS/EXIF/TIFF also bypasses direct copy and strips metadata.
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setData(privatePNG, forType: .png)
    studio.paste(board)
    XCTAssertNil(studio.failure)
    let pasted = try XCTUnwrap(studio.current)
    let pastedURL = studio.library.original(pasted)
    let pastedSource = try XCTUnwrap(CGImageSourceCreateWithURL(pastedURL as CFURL, nil))
    let pastedProps = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(pastedSource, 0, nil) as? [CFString: Any])
    XCTAssertNil(pastedProps[kCGImagePropertyGPSDictionary])
    XCTAssertNil(pastedProps[kCGImagePropertyTIFFDictionary])
    let pastedExif = pastedProps[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    XCTAssertNil(pastedExif[kCGImagePropertyExifUserComment])
    XCTAssertNil(pastedExif[kCGImagePropertyExifDateTimeOriginal])
  }

  @MainActor func testAPFSPNGFastPathPreservesBytesIsolatesSourceAndPaste() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let png1 = try Raster.encode(Fixture.card(width: 320, height: 180, palette: 1))
    let png2 = try Raster.encode(Fixture.card(width: 320, height: 180, palette: 0))
    let src1 = dir.appendingPathComponent("shot1.png")
    let src2 = dir.appendingPathComponent("shot2.png")
    try png1.write(to: src1)
    try png2.write(to: src2)

    // Direct APFS copy on single ingest preserves exact PNG bytes.
    studio.ingest(src1)
    let first = try XCTUnwrap(studio.current)
    XCTAssertEqual(try Data(contentsOf: studio.library.original(first)), png1)

    // Deleting original source leaves cloned library file intact.
    try FileManager.default.removeItem(at: src1)
    XCTAssertEqual(try Data(contentsOf: studio.library.original(first)), png1)

    // Direct APFS copy on importRevision preserves exact bytes & enters Compare mode.
    studio.importRevision(of: first, from: src2)
    let second = try XCTUnwrap(studio.current)
    XCTAssertEqual(second.group, first.group)
    XCTAssertEqual(second.version, 2)
    XCTAssertTrue(studio.comparing)
    XCTAssertEqual(try Data(contentsOf: studio.library.original(second)), png2)

    // Clipboard direct PNG paste preserves exact PNG bytes without re-encoding.
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setData(png1, forType: .png)
    studio.paste(board)
    let pasted = try XCTUnwrap(studio.current)
    XCTAssertEqual(pasted.title, "Pasted image")
    XCTAssertEqual(try Data(contentsOf: studio.library.original(pasted)), png1)

    // Clipboard EXIF-rotated PNG falls back cleanly and normalizes orientation.
    let rotated = try makeRotatedImageData(
      Fixture.card(width: 300, height: 150), type: .png, orientation: 6)
    board.clearContents()
    board.setData(rotated, forType: .png)
    studio.paste(board)
    let pastedRot = try XCTUnwrap(studio.current)
    let loadedRot = try Raster.load(studio.library.original(pastedRot))
    XCTAssertEqual(loadedRot.width, 150)
    XCTAssertEqual(loadedRot.height, 300)
  }

  @MainActor func testBatchIngestOrderingSingleOnOpenAndPersistence() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let png = try Raster.encode(Fixture.card(width: 240, height: 120))
    let urls = try (0..<10).map { i -> URL in
      let u = dir.appendingPathComponent(String(format: "Item_%02d.png", i))
      try png.write(to: u)
      return u
    }

    var openCount = 0
    studio.onOpen = { openCount += 1 }
    await studio.ingest(urls).value

    XCTAssertEqual(openCount, 1)
    XCTAssertNil(studio.failure)
    XCTAssertEqual(studio.items.count, 10)
    XCTAssertEqual(studio.current?.title, "Item_09")
    XCTAssertEqual(studio.items.map(\.title), (0..<10).reversed().map { String(format: "Item_%02d", $0) })

    // Verify SQLite persistence matches exact newest-first order.
    let reloaded = try Studio(at: libDir)
    defer { for job in reloaded.indexingJobs.values { job.cancel() } }
    XCTAssertEqual(reloaded.items.map(\.id), studio.items.map(\.id))
    XCTAssertEqual(reloaded.items.map(\.title), studio.items.map(\.title))

    // Single-item array delegates synchronously to single ingest(_ url:).
    let singleURL = dir.appendingPathComponent("Single.png")
    try png.write(to: singleURL)
    studio.ingest([singleURL])
    XCTAssertEqual(studio.current?.title, "Single")
    XCTAssertEqual(openCount, 2)
  }

  @MainActor func testDropProvidersAndMultiFilePasteBatchIngest() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let png = try Raster.encode(Fixture.card(width: 200, height: 100))
    let files = ["DropA", "DropB", "DropC"].map { dir.appendingPathComponent($0 + ".png") }
    for file in files { try png.write(to: file) }

    let dropped = expectation(description: "drop providers ingested")
    var openCount = 0
    studio.onOpen = {
      openCount += 1
      if studio.items.count == 3 { dropped.fulfill() }
    }
    let providers = files.map { NSItemProvider(object: $0 as NSURL) }
    studio.ingest(providers: providers)
    await fulfillment(of: [dropped], timeout: 5)
    XCTAssertEqual(openCount, 1)
    XCTAssertEqual(studio.items.map(\.title), ["DropC", "DropB", "DropA"])

    // Multi-file pasteboard delegates to batched ingest.
    let pasted = expectation(description: "multi-file paste ingested")
    studio.onOpen = {
      openCount += 1
      if studio.items.count == 6 { pasted.fulfill() }
    }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    board.writeObjects(files as [NSURL])
    studio.paste(board)
    await fulfillment(of: [pasted], timeout: 5)
    XCTAssertEqual(openCount, 2)
    XCTAssertEqual(studio.items.count, 6)
  }

  @MainActor func testMixedBatchBadConditionsAndZeroLeakedFiles() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let card = Fixture.card(width: 360, height: 180)
    let validPNG = try Raster.encode(card)
    let pngURL = dir.appendingPathComponent("good.png")
    try validPNG.write(to: pngURL)

    let jpgURL = dir.appendingPathComponent("photo.jpg")
    try Raster.encode(card, jpeg: 0.85).write(to: jpgURL)

    let rotJpgURL = dir.appendingPathComponent("rotated.jpg")
    try makeRotatedImageData(card, type: .jpeg, orientation: 6).write(to: rotJpgURL)

    let mp4URL = dir.appendingPathComponent("clip.mp4")
    try Data("synthetic-mp4".utf8).write(to: mp4URL)

    let corruptPNG = dir.appendingPathComponent("corrupt.png")
    try Data("this is not a valid png".utf8).write(to: corruptPNG)

    let truncatedHeaderPNG = dir.appendingPathComponent("truncated_header.png")
    try validPNG.prefix(20).write(to: truncatedHeaderPNG)

    let folderURL = dir.appendingPathComponent("not-a-file")
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

    let partialTruncatedPNG = dir.appendingPathComponent("partial.png")
    try validPNG.prefix(validPNG.count / 3).write(to: partialTruncatedPNG)
    XCTAssertFalse(Raster.isDirectCopyablePNG(partialTruncatedPNG))

    var openCount = 0
    studio.onOpen = { openCount += 1 }
    await studio.ingest([
      pngURL, jpgURL, rotJpgURL, mp4URL, partialTruncatedPNG, corruptPNG, truncatedHeaderPNG,
      folderURL,
    ]).value

    XCTAssertEqual(openCount, 1)
    XCTAssertNotNil(studio.failure)
    XCTAssertEqual(studio.items.count, 5)
    XCTAssertEqual(studio.items.map(\.title), ["partial", "clip", "rotated", "photo", "good"])
    XCTAssertEqual(studio.current?.title, "partial")

    // Partially truncated PNG bypassed direct copy and was re-encoded as a structurally intact PNG.
    let partialItem = try XCTUnwrap(studio.items.first { $0.title == "partial" })
    XCTAssertTrue(Raster.isDirectCopyablePNG(studio.library.original(partialItem)))

    // Verify rotated JPEG was normalized to upright dimensions (180x360).
    let rotItem = try XCTUnwrap(studio.items.first { $0.title == "rotated" })
    let rotLoaded = try Raster.load(studio.library.original(rotItem))
    XCTAssertEqual(rotLoaded.width, 180)
    XCTAssertEqual(rotLoaded.height, 360)

    // Verify zero orphan/leaked files in library directory.
    for job in studio.indexingJobs.values { job.cancel() }
    let expectedFiles = Set(
      studio.items.flatMap { [$0.filename, $0.id + "-thumb.png"] }
        + ["lumado.sqlite", "lumado.sqlite-wal", "lumado.sqlite-shm"])
    let actualFiles = Set(try FileManager.default.contentsOfDirectory(atPath: libDir.path))
    XCTAssertTrue(
      actualFiles.isSubset(of: expectedFiles),
      "Unexpected leaked files: \(actualFiles.subtracting(expectedFiles))")

    // Batch where ALL files fail leaves library intact and sets failure.
    studio.failure = nil
    await studio.ingest([corruptPNG, truncatedHeaderPNG, folderURL]).value
    XCTAssertEqual(studio.items.count, 5)
    XCTAssertNotNil(studio.failure)
  }

  @MainActor func testCancelledBatchLeavesZeroLeakedFiles() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let jpg = try Raster.encode(Fixture.card(width: 800, height: 600), jpeg: 0.9)
    let urls = try (0..<8).map { i -> URL in
      let u = dir.appendingPathComponent("cancel_\(i).jpg")
      try jpg.write(to: u)
      return u
    }

    let task = studio.ingest(urls)
    task.cancel()
    await task.value

    let expectedFiles = Set(
      studio.items.flatMap { [$0.filename, $0.id + "-thumb.png"] }
        + ["lumado.sqlite", "lumado.sqlite-wal", "lumado.sqlite-shm"])
    let actualFiles = Set(try FileManager.default.contentsOfDirectory(atPath: libDir.path))
    XCTAssertTrue(
      actualFiles.isSubset(of: expectedFiles),
      "Cancelled batch leaked files: \(actualFiles.subtracting(expectedFiles))")
  }

  @MainActor func testNonPinningIndexQueueGeneratesThumbnailsAndOCR() async throws {
    let dir = try freshFolder()
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    let card1 = try Raster.encode(Fixture.card())
    let card2 = try Raster.encode(Fixture.privateCard())
    let u1 = dir.appendingPathComponent("one.png")
    let u2 = dir.appendingPathComponent("two.png")
    let u3 = dir.appendingPathComponent("three.png")
    try card1.write(to: u1)
    try card2.write(to: u2)
    try card1.write(to: u3)

    await studio.ingest([u1, u2, u3]).value
    XCTAssertEqual(studio.items.count, 3)

    let jobs = Array(studio.indexingJobs.values)
    XCTAssertEqual(jobs.count, 3)
    for job in jobs { await job.value }

    for item in studio.items {
      XCTAssertEqual(item.indexed, true, "Item \(item.title) was not indexed")
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: studio.library.thumb(item).path),
        "Thumbnail missing for \(item.title)")
    }
    XCTAssertEqual(studio.items.filter { $0.matches("alex@example.com") }.count, 1)
    XCTAssertEqual(studio.items.filter { $0.matches("Quiet hours") }.count, 2)
  }

  @MainActor func testDeliveryOffMainPrepareAndCachedReuse() async throws {
    let libDir = try freshFolder()
    let studio = try Studio(at: libDir)
    defer { for job in studio.indexingJobs.values { job.cancel() } }

    studio.add(Fixture.card(width: 800, height: 400, palette: 1), title: "Deck", showPreview: false)
    let v1 = try XCTUnwrap(studio.current)
    studio.add(Fixture.card(width: 800, height: 400, palette: 0), prior: v1, showPreview: false)
    studio.edit(
      Artwork(marks: [
        Mark(kind: .redact, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.6)])
      ]))
    let v2 = try XCTUnwrap(studio.current)
    studio.destination = { ShareSettings(destination: .server, server: "https://example.com") }

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    // 1. Single edited capture: preparePNG + copy + copyCurrent + shareExport -> 1 total encode.
    let singleDelivery = try studio.delivery(v2)
    studio.outgoing = singleDelivery
    let singleBytes = try await singleDelivery.preparePNG()
    XCTAssertEqual(singleDelivery.pngEncodeCount, 1)
    let singleBytes2 = try await singleDelivery.preparePNG()
    XCTAssertEqual(singleBytes2, singleBytes)
    XCTAssertEqual(singleDelivery.pngEncodeCount, 1)

    try singleDelivery.copy(to: board)
    XCTAssertEqual(board.data(forType: .png), singleBytes)
    XCTAssertEqual(singleDelivery.pngEncodeCount, 1)

    studio.copyCurrent(to: board)
    XCTAssertEqual(board.data(forType: .png), singleBytes)
    XCTAssertEqual(singleDelivery.pngEncodeCount, 1)

    var sharedSingleBytes: Data?
    studio.onShare = { url, _ in sharedSingleBytes = try? Data(contentsOf: url) }
    studio.shareExport(singleDelivery)
    XCTAssertNil(studio.failure)
    XCTAssertEqual(sharedSingleBytes, singleBytes)
    XCTAssertEqual(singleDelivery.pngEncodeCount, 1)

    // 2. Stacked Before & After comparison: preparePNG + copy + shareExport -> 1 total encode.
    studio.stacked = true
    let pairDelivery = try studio.delivery(v2, comparing: v1)
    studio.outgoing = pairDelivery
    let pairBytes = try await pairDelivery.preparePNG()
    XCTAssertEqual(pairDelivery.pngEncodeCount, 1)

    try pairDelivery.copy(to: board)
    XCTAssertEqual(board.data(forType: .png), pairBytes)
    XCTAssertEqual(pairDelivery.pngEncodeCount, 1)

    var sharedPairBytes: Data?
    studio.onShare = { url, _ in sharedPairBytes = try? Data(contentsOf: url) }
    studio.shareExport(pairDelivery)
    XCTAssertNil(studio.failure)
    XCTAssertEqual(sharedPairBytes, pairBytes)
    XCTAssertEqual(pairDelivery.pngEncodeCount, 1)
  }
}
