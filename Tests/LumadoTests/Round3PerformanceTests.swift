import AppKit
import AVFoundation
import os
import ServiceManagement
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class Round3PerformanceTests: XCTestCase {
  private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  private func solidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
    let ctx = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
  }

  private func isBlack(_ image: CGImage, x: Int, y: Int) -> Bool {
    guard let tile = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
      let color = NSBitmapImageRep(cgImage: tile).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)
    else { return false }
    return color.redComponent + color.greenComponent + color.blueComponent < 0.02
      && color.alphaComponent == 1
  }

  private func waitAsync(_ semaphore: DispatchSemaphore, timeoutSeconds: Double = 2) async {
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        _ = semaphore.wait(timeout: .now() + timeoutSeconds)
        cont.resume()
      }
    }
  }

  // MARK: - 1. Dedicated $TMPDIR/Lumado-Exports/ & Off-Main Cleanup

  @MainActor func testTemporaryExportsLiveInsideDedicatedSubdirAndCleanupHandlesMissingDir() async throws {
    _ = NSApplication.shared
    let fm = FileManager.default

    // Missing directory returns 0 cleanly without creating the directory.
    let missingDir = fm.temporaryDirectory.appendingPathComponent("Lumado-Missing-\(UUID().uuidString)")
    XCTAssertFalse(fm.fileExists(atPath: missingDir.path))
    XCTAssertEqual(MediaRetention.cleanTemporaryExports(in: missingDir), 0)
    XCTAssertFalse(fm.fileExists(atPath: missingDir.path))

    // Dedicated root path is $TMPDIR/Lumado-Exports/
    XCTAssertEqual(MediaRetention.temporaryExportsRoot.lastPathComponent, "Lumado-Exports")
    XCTAssertEqual(
      MediaRetention.temporaryExportsRoot.deletingLastPathComponent().standardizedFileURL,
      fm.temporaryDirectory.standardizedFileURL)

    // Studio.exported writes inside Lumado-Exports with 0o700 permissions.
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }
    studio.add(solidImage(width: 120, height: 80, r: 0.2, g: 0.5, b: 0.8), title: "ExportDir", showPreview: false)
    let item = try XCTUnwrap(studio.current)
    let exportedURL = try studio.exported(item)
    let exportFolder = exportedURL.deletingLastPathComponent()
    defer { try? fm.removeItem(at: exportFolder) }

    XCTAssertEqual(
      exportFolder.deletingLastPathComponent().standardizedFileURL,
      MediaRetention.temporaryExportsRoot.standardizedFileURL)
    XCTAssertTrue(exportFolder.lastPathComponent.hasPrefix("Lumado-"))
    let rootAttrs = try fm.attributesOfItem(atPath: MediaRetention.temporaryExportsRoot.path)
    let folderAttrs = try fm.attributesOfItem(atPath: exportFolder.path)
    XCTAssertEqual((rootAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    XCTAssertEqual((folderAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)

    // AppDelegate.runRetentionCleanup runs temp export cleanup off-main even when policy == .never.
    let stale = try MediaRetention.makeTemporaryExportDirectory()
    defer { try? fm.removeItem(at: stale) }
    let now = Date()
    try fm.setAttributes([.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: stale.path)

    let delegate = AppDelegate()
    try delegate.bootstrap(at: try folder(), isolated: true)
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }
    let removedCaptures = delegate.runRetentionCleanup(policy: .never, now: now, cleanTempExports: true)
    XCTAssertEqual(removedCaptures, 0)

    // Poll briefly for the detached utility task to finish cleaning the stale export directory.
    let deadline = Date().addingTimeInterval(3)
    while fm.fileExists(atPath: stale.path) && Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(fm.fileExists(atPath: stale.path), "Detached cleanup should remove stale export even when retention policy is .never")
  }

  // MARK: - 2. Unedited PNG Fast-Paths & Safety Guarantees

  @MainActor func testUneditedPNGFastPathsAndEditedFallback() async throws {
    _ = NSApplication.shared
    let fm = FileManager.default
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    // 1. Add + immediate auto-copy reuses encoded bytes and matches original on disk byte-for-byte.
    let img = solidImage(width: 240, height: 160, r: 0.9, g: 0.9, b: 0.9)
    var autoCopiedData: Data?
    studio.onPreview = { item in
      studio.copy(item, pasteboard: board)
      autoCopiedData = board.data(forType: .png)
    }
    studio.add(img, title: "FastPNG", showPreview: true)
    studio.onPreview = { _ in }
    let uneditedSnapshot = try XCTUnwrap(studio.current)
    let diskBytes = try Data(contentsOf: studio.library.original(uneditedSnapshot))
    XCTAssertEqual(autoCopiedData, diskBytes)

    // Standalone Studio.copy for unedited PNG matches disk bytes identically.
    studio.copy(uneditedSnapshot, pasteboard: board)
    XCTAssertEqual(board.data(forType: .png), diskBytes)

    // Studio.writeExport (PNG) creates exact byte copy, both new file and overwrite.
    let pngDest = dir.appendingPathComponent("saved.png")
    try studio.writeExport(of: uneditedSnapshot, to: pngDest)
    XCTAssertEqual(try Data(contentsOf: pngDest), diskBytes)
    try Data("old content".utf8).write(to: pngDest)
    try studio.writeExport(of: uneditedSnapshot, to: pngDest)
    XCTAssertEqual(try Data(contentsOf: pngDest), diskBytes)

    // Studio.writeExport (JPEG) encodes real JPEG, never raw PNG.
    let jpgDest = dir.appendingPathComponent("saved.jpg")
    try studio.writeExport(of: uneditedSnapshot, to: jpgDest, jpegQuality: 0.85)
    let jpgBytes = try Data(contentsOf: jpgDest)
    XCTAssertEqual(Array(jpgBytes.prefix(2)), [0xFF, 0xD8])

    // Delivery unedited fast-path: copy, write, and async prepareSharedPNG all return exact disk bytes.
    let uneditedDelivery = try studio.delivery(uneditedSnapshot)
    XCTAssertNil(uneditedDelivery.file)
    XCTAssertNotNil(uneditedDelivery.uneditedPNGURL)
    try uneditedDelivery.copy(to: board)
    XCTAssertEqual(board.data(forType: .png), diskBytes)
    let delivDest = dir.appendingPathComponent("delivery-unedited.png")
    try uneditedDelivery.write(to: delivDest)
    XCTAssertEqual(try Data(contentsOf: delivDest), diskBytes)
    let sharedUnedited = try await uneditedDelivery.prepareSharedPNG()
    XCTAssertEqual(sharedUnedited.data, diskBytes)

    // 2. Edited PNG MUST NEVER serve raw unedited original across ANY path (even via stale snapshot!).
    let redaction = Artwork(marks: [
      Mark(kind: .redact, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)])
    ])
    studio.edit(redaction)
    let edited = try XCTUnwrap(studio.current)
    let editedExpected = try Raster.encode(XCTUnwrap(studio.preview))
    XCTAssertNotEqual(editedExpected, diskBytes)
    XCTAssertNil(studio.uneditedOriginalPNGURL(for: edited))
    XCTAssertNil(studio.uneditedOriginalPNGData(for: edited))

    // Copy using stale uneditedSnapshot still resolves latest edits!
    studio.copy(uneditedSnapshot, pasteboard: board)
    let copiedEdited = try XCTUnwrap(board.data(forType: .png))
    XCTAssertEqual(copiedEdited, editedExpected)
    XCTAssertTrue(isBlack(try XCTUnwrap(NSBitmapImageRep(data: copiedEdited)?.cgImage), x: 120, y: 80))

    // writeExport using stale uneditedSnapshot still writes redacted image!
    let editedDest = dir.appendingPathComponent("saved-edited.png")
    try studio.writeExport(of: uneditedSnapshot, to: editedDest)
    XCTAssertEqual(try Data(contentsOf: editedDest), editedExpected)

    // Delivery for edited image has nil uneditedPNGURL and exports redacted bytes!
    let editedDelivery = try studio.delivery(uneditedSnapshot)
    XCTAssertNil(editedDelivery.uneditedPNGURL)
    try editedDelivery.copy(to: board)
    XCTAssertEqual(board.data(forType: .png), editedExpected)
    let sharedEdited = try await editedDelivery.prepareSharedPNG()
    XCTAssertEqual(sharedEdited.data, editedExpected)

    // dragProvider for edited image serves redacted bytes for both file-url and png!
    let drag = studio.dragProvider(for: uneditedSnapshot)
    let dragPNG: Data = try await withCheckedThrowingContinuation { cont in
      drag.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
        if let data { cont.resume(returning: data) } else { cont.resume(throwing: error ?? Problem("No data")) }
      }
    }
    XCTAssertEqual(dragPNG, editedExpected)
    let dragURL: URL = try await withCheckedThrowingContinuation { cont in
      _ = drag.loadObject(ofClass: URL.self) { url, error in
        if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? Problem("No URL")) }
      }
    }
    defer { try? fm.removeItem(at: dragURL.deletingLastPathComponent()) }
    XCTAssertEqual(try Data(contentsOf: dragURL), editedExpected)
    XCTAssertEqual(
      dragURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL,
      MediaRetention.temporaryExportsRoot.standardizedFileURL)
  }

  @MainActor func testLazyQuickLookDragProviderDoesNotExportUntilDropped() async throws {
    _ = NSApplication.shared
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }
    let img = solidImage(width: 160, height: 100, r: 0.3, g: 0.6, b: 0.9)
    studio.add(img, title: "LazyDrag", showPreview: false)
    let item = try XCTUnwrap(studio.current)

    var exportCallCount = 0
    let provider = QuickLookCard.dragProvider(for: item, image: img) {
      exportCallCount += 1
      return try studio.exported(item)
    }
    // Must be lazy: zero export calls at drag initiation!
    XCTAssertEqual(exportCallCount, 0)
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.png.identifier))

    // Loading file-url triggers lazy export.
    let url: URL = try await withCheckedThrowingContinuation { cont in
      _ = provider.loadObject(ofClass: URL.self) { url, error in
        if let url { cont.resume(returning: url) } else { cont.resume(throwing: error ?? Problem("No URL")) }
      }
    }
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    XCTAssertEqual(exportCallCount, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertEqual(try Raster.load(url).width, 160)
  }

  @MainActor func testNonPNGAndCorruptOriginalFallbacks() async throws {
    _ = NSApplication.shared
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    // 1. Original file with `.png` suffix whose bytes are actually JPEG -> PNGFileFastPath rejects it,
    //    falls back to Raster.load + Raster.encode and produces valid PNG bytes!
    let img = solidImage(width: 100, height: 80, r: 0.4, g: 0.7, b: 0.2)
    let jpegBytes = try Raster.encode(img, jpeg: 0.9)
    let jpegDisguised = Capture(
      group: UUID().uuidString, version: 1, title: "DisguisedJPEG", suffix: "png", indexed: true)
    try studio.library.store(jpegDisguised, data: jpegBytes)
    studio.items.insert(jpegDisguised, at: 0)

    XCTAssertFalse(PNGFileFastPath.isValidPNGFile(at: studio.library.original(jpegDisguised)))
    XCTAssertNil(studio.uneditedOriginalPNGURL(for: jpegDisguised))

    studio.copy(jpegDisguised, pasteboard: board)
    let copied = try XCTUnwrap(board.data(forType: .png))
    XCTAssertEqual(Array(copied.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    let savedPNG = dir.appendingPathComponent("converted.png")
    try studio.writeExport(of: jpegDisguised, to: savedPNG)
    XCTAssertTrue(PNGFileFastPath.isValidPNGFile(at: savedPNG))

    // 2. Corrupt/truncated PNG on disk (unselected) -> PNGFileFastPath rejects it, copy preserves clipboard and reports failure.
    let corrupt = Capture(
      group: UUID().uuidString, version: 1, title: "Corrupt", suffix: "png", indexed: true)
    try studio.library.store(corrupt, data: Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]))
    studio.items.insert(corrupt, at: 0)
    XCTAssertFalse(PNGFileFastPath.isValidPNGFile(at: studio.library.original(corrupt)))

    board.clearContents()
    board.setString("preserve-me", forType: .string)
    studio.failure = nil
    studio.copy(corrupt, pasteboard: board)
    XCTAssertEqual(board.string(forType: .string), "preserve-me")
    XCTAssertNotNil(studio.failure)
  }

  // MARK: - 3. Generation-Cancelled Async Selection & Mid-Flight Stress Tests

  @MainActor func testSelectAsyncOutOfOrderCompletionNeverClobbersNewerSelection() async throws {
    _ = NSApplication.shared
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    let imgA = solidImage(width: 200, height: 100, r: 1, g: 0, b: 0)
    let imgB = solidImage(width: 320, height: 180, r: 0, g: 0, b: 1)
    let itemA = Capture(group: UUID().uuidString, version: 1, title: "SlowA", suffix: "png", indexed: true)
    let itemB = Capture(group: UUID().uuidString, version: 1, title: "FastB", suffix: "png", indexed: true)
    try studio.library.store(itemA, data: try Raster.encode(imgA))
    try studio.library.store(itemB, data: try Raster.encode(imgB))
    studio.items = [itemB, itemA]

    let urlA = studio.library.original(itemA)
    let aEntered = DispatchSemaphore(value: 0)
    let releaseA = DispatchSemaphore(value: 0)
    studio.decodeImage = { url in
      if url == urlA {
        aEntered.signal()
        _ = releaseA.wait(timeout: .now() + 2)
      }
      return try Raster.load(url)
    }

    // Start slow decode of A.
    studio.selectAsync(itemA)
    XCTAssertEqual(studio.selected, itemA.id)
    XCTAssertNil(studio.preview)

    // Wait until A is actually inside decodeImage off-main, then switch to B!
    await waitAsync(aEntered)
    studio.selectAsync(itemB)
    XCTAssertEqual(studio.selected, itemB.id)
    await studio.waitForSelectionLoad()
    XCTAssertEqual(studio.selected, itemB.id)
    XCTAssertEqual(studio.preview?.width, 320)

    // Now let slow A finish decoding late; it must NEVER clobber B!
    releaseA.signal()
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(studio.selected, itemB.id)
    XCTAssertEqual(studio.preview?.width, 320)
    XCTAssertEqual(studio.base?.width, 320)
  }

  @MainActor func testMidFlightSelectAsyncSupportsEditUndoRedoCopySaveReviewAndDelete() async throws {
    _ = NSApplication.shared
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    let imgA = solidImage(width: 240, height: 120, r: 0.9, g: 0.9, b: 0.9)
    let imgB = solidImage(width: 180, height: 90, r: 0.1, g: 0.8, b: 0.2)
    let itemA = Capture(group: UUID().uuidString, version: 1, title: "MidFlightA", suffix: "png", indexed: true)
    let itemB = Capture(group: UUID().uuidString, version: 1, title: "MidFlightB", suffix: "png", indexed: true)
    try studio.library.store(itemA, data: try Raster.encode(imgA))
    try studio.library.store(itemB, data: try Raster.encode(imgB))
    studio.items = [itemA, itemB]

    // Hold the background decode open via a semaphore to guarantee mid-flight state.
    let releaseDecode = DispatchSemaphore(value: 0)
    let enteredDecode = DispatchSemaphore(value: 0)
    let holdFlag = OSAllocatedUnfairLock(initialState: true)
    studio.decodeImage = { url in
      let shouldHold = holdFlag.withLock { value -> Bool in
        if value {
          value = false
          return true
        }
        return false
      }
      if shouldHold {
        enteredDecode.signal()
        _ = releaseDecode.wait(timeout: .now() + 2)
      }
      return try Raster.load(url)
    }

    // 1. Mid-flight copy + edit + undo + redo + review
    studio.selectAsync(itemA)
    await waitAsync(enteredDecode)
    XCTAssertEqual(studio.selected, itemA.id)
    XCTAssertNil(studio.base)
    XCTAssertNil(studio.preview)

    // Copy while mid-flight succeeds via unedited PNG fast-path!
    studio.copy(itemA, pasteboard: board)
    XCTAssertNotNil(board.data(forType: .png))

    // Edit while mid-flight falls back synchronously, does NOT drop the edit!
    let mark = Mark(kind: .redact, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)])
    studio.edit(Artwork(marks: [mark]))
    XCTAssertEqual(studio.current?.art.marks.count, 1)
    XCTAssertNotNil(studio.preview)
    XCTAssertTrue(isBlack(try XCTUnwrap(studio.preview), x: 120, y: 60))

    // Release the old cancelled decode; it must NEVER clobber our edited preview!
    releaseDecode.signal()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(studio.current?.art.marks.count, 1)
    XCTAssertTrue(isBlack(try XCTUnwrap(studio.preview), x: 120, y: 60))

    // Undo / redo still work cleanly.
    studio.undo()
    XCTAssertEqual(studio.current?.art.marks.count, 0)
    studio.redo()
    XCTAssertEqual(studio.current?.art.marks.count, 1)

    // 2. Mid-flight review() materializes preview and enters review mode.
    let releaseReview = DispatchSemaphore(value: 0)
    let enteredReview = DispatchSemaphore(value: 0)
    holdFlag.withLock { $0 = true }
    studio.decodeImage = { url in
      let shouldHold = holdFlag.withLock { value -> Bool in
        if value {
          value = false
          return true
        }
        return false
      }
      if shouldHold {
        enteredReview.signal()
        _ = releaseReview.wait(timeout: .now() + 2)
      }
      return try Raster.load(url)
    }
    studio.selectAsync(itemB)
    await waitAsync(enteredReview)
    XCTAssertNil(studio.preview)
    studio.review()
    XCTAssertTrue(studio.reviewing)
    XCTAssertEqual(studio.preview?.width, 180)
    releaseReview.signal()

    // 3. Mid-flight remove() cancels stale load and never resurrects deleted item.
    let releaseDelete = DispatchSemaphore(value: 0)
    let enteredDelete = DispatchSemaphore(value: 0)
    holdFlag.withLock { $0 = true }
    studio.decodeImage = { url in
      let shouldHold = holdFlag.withLock { value -> Bool in
        if value {
          value = false
          return true
        }
        return false
      }
      if shouldHold {
        enteredDelete.signal()
        _ = releaseDelete.wait(timeout: .now() + 2)
      }
      return try Raster.load(url)
    }
    studio.selectAsync(itemA)
    await waitAsync(enteredDelete)
    studio.remove(itemA)
    releaseDelete.signal()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(studio.items.map(\.id), [itemB.id])
    XCTAssertEqual(studio.selected, itemB.id)
    XCTAssertEqual(studio.preview?.width, 180)
  }

  @MainActor func testSelectAsyncMissingFileAndSyncSupersedesAsyncAndComparisonDelivery() async throws {
    _ = NSApplication.shared
    let dir = try folder()
    let studio = try Studio(at: dir)
    defer { studio.indexingJobs.values.forEach { $0.cancel() } }

    // 1. Missing file on selectAsync reports failure cleanly without crashing.
    let missing = Capture(group: UUID().uuidString, version: 1, title: "Missing", suffix: "png", indexed: true)
    studio.items = [missing]
    studio.selectAsync(missing)
    await studio.waitForSelectionLoad()
    XCTAssertEqual(studio.selected, missing.id)
    XCTAssertNil(studio.preview)
    XCTAssertNotNil(studio.failure)

    // 2. Sync select(B) supersedes in-flight selectAsync(A).
    studio.failure = nil
    let imgA = solidImage(width: 220, height: 110, r: 1, g: 0.2, b: 0.2)
    let imgB = solidImage(width: 300, height: 150, r: 0.2, g: 0.8, b: 0.2)
    studio.add(imgA, title: "Versioned", showPreview: false)
    let v1 = try XCTUnwrap(studio.current)
    studio.add(imgB, prior: v1, showPreview: false)
    let v2 = try XCTUnwrap(studio.current)

    let enteredA = DispatchSemaphore(value: 0)
    let releaseA = DispatchSemaphore(value: 0)
    let urlV1 = studio.library.original(v1)
    studio.decodeImage = { url in
      if url == urlV1 {
        enteredA.signal()
        _ = releaseA.wait(timeout: .now() + 2)
      }
      return try Raster.load(url)
    }
    studio.selectAsync(v1)
    await waitAsync(enteredA)
    studio.select(v2)
    releaseA.signal()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(studio.selected, v2.id)
    XCTAssertEqual(studio.preview?.width, 300)

    // 3. Before & After comparison Delivery never uses unedited single-file fast-path!
    studio.decodeImage = { try Raster.load($0) }
    let pairDelivery = try studio.delivery(v2, comparing: v1)
    XCTAssertNil(pairDelivery.uneditedPNGURL)
    let pairShared = try await pairDelivery.prepareSharedPNG()
    let decodedPair = try XCTUnwrap(NSBitmapImageRep(data: pairShared.data)?.cgImage)
    XCTAssertGreaterThan(decodedPair.width, 300)
  }

  // MARK: - 4. Off-Main Login Item & Capture Device Helpers

  @MainActor func testOffMainLoginStatusAndDeviceHelpers() async {
    let loginStatus = await PreferencesView.fetchLoginStatus()
    // Valid SMAppService.Status enum value returned asynchronously without blocking MainActor.
    XCTAssertTrue([.notRegistered, .enabled, .requiresApproval, .notFound].contains(loginStatus))

    let devices = await RecordingController.defaultDeviceIDs(audio: true, video: true)
    // On headless CI or Mac with devices, both nil and non-nil IDs are valid; just verify clean completion.
    _ = devices
  }
}
