import SwiftUI
import XCTest

@testable import Lumado

final class DeliveryTests: XCTestCase {
  @MainActor func fresh() throws -> Studio {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return try Studio(at: url)
  }

  private func black(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
    let tile = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
    let p = NSBitmapImageRep(cgImage: tile).colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!
    return p.redComponent + p.greenComponent + p.blueComponent < 0.02 && p.alphaComponent == 1
  }
  private let cover = Artwork(marks: [
    Mark(kind: .redact, points: [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.7, y: 0.7)])
  ])

  @MainActor func testFreshMacOpensNativeDeliveryWithoutUploadAndCancels() async throws {
    let s = try fresh()
    s.onShare = { _, _ in XCTFail("No link requested") }
    s.add(Fixture.card())
    let old = try XCTUnwrap(s.current)
    s.edit(cover)
    XCTAssertFalse(s.linkReady())
    s.presentDelivery(old)
    let delivery = try XCTUnwrap(s.outgoing)
    XCTAssertNil(delivery.file)
    let image = try XCTUnwrap(delivery.image)
    XCTAssertTrue(black(image, 720, 360))
    let png = SharedPNG(data: try Raster.encode(image))
    let provider = NSItemProvider()
    provider.register(png)
    let sent: Data = try await withCheckedThrowingContinuation { continuation in
      provider.loadDataRepresentation(forTypeIdentifier: "public.png") { bytes, error in
        if let bytes {
          continuation.resume(returning: bytes)
        } else {
          continuation.resume(throwing: error ?? Problem("Missing share image."))
        }
      }
    }
    XCTAssertEqual(sent, png.data)
    XCTAssertFalse(provider.hasItemConformingToTypeIdentifier("public.file-url"))
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.image"))
    s.outgoing = nil
    XCTAssertEqual(s.items.count, 1)
    s.remove()
    XCTAssertThrowsError(try s.delivery(old))
    XCTAssertNil(s.outgoing)
  }

  @MainActor func testCompareCopiesEditedVersionsOnlyInBothLayouts() throws {
    let s = try fresh()
    s.add(Fixture.card(width: 600, height: 400))
    let first = try XCTUnwrap(s.current)
    s.edit(cover)
    s.add(Fixture.card(), prior: first)
    s.add(Fixture.card(width: 800, height: 200), prior: first)
    s.edit(cover)
    let last = try XCTUnwrap(s.current)
    s.baselineID = first.id
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    for stacked in [false, true] {
      s.stacked = stacked
      s.exportPair(last, board: pb)
      let bytes = try XCTUnwrap(pb.data(forType: .png))
      let image = try XCTUnwrap(NSBitmapImageRep(data: bytes)?.cgImage)
      XCTAssertEqual(image.width, stacked ? 848 : 1672)
      XCTAssertEqual(image.height, stacked ? 984 : 492)
      XCTAssertTrue(black(image, 424, 268))
      XCTAssertTrue(black(image, stacked ? 424 : 1248, stacked ? 760 : 268))
      XCTAssertFalse(black(image, 200, 268))
      let labels = try Raster.recognize(image).lowercased()
      XCTAssertTrue(labels.contains("before") && labels.contains("after"), labels)
    }
    s.select(first)
    s.remove()
    XCTAssertThrowsError(try s.delivery(last, comparing: first))
    XCTAssertThrowsError(try s.delivery(last, comparing: last))
  }

  @MainActor func testComparisonSeparatesRedactedRevisionFromUnredactedOriginal() throws {
    let s = try fresh()
    s.add(Fixture.privateCard(), showPreview: false)
    let first = try XCTUnwrap(s.current)
    s.add(Fixture.privateCard(), prior: first, showPreview: false)
    let beforeEditing = try XCTUnwrap(s.current)
    s.edit(cover)
    let edited = try XCTUnwrap(s.current)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let single = try Raster.encode(XCTUnwrap(s.rendered(edited)))
    s.comparing = true
    for stacked in [false, true] {
      s.stacked = stacked
      XCTAssertTrue(s.copyIncludesBoth)
      s.copyCurrent(to: board)
      let pair = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(board.data(forType: .png)))?.cgImage)
      XCTAssertEqual(pair.width, stacked ? 1248 : 2472)
      XCTAssertEqual(pair.height, stacked ? 1384 : 692)
      XCTAssertFalse(black(pair, 624, 368))
      XCTAssertTrue(black(pair, stacked ? 624 : 1848, stacked ? 1060 : 368))
      // The explicit single-version action must also resolve stale snapshots to the latest edits.
      s.copy(beforeEditing, pasteboard: board)
      XCTAssertEqual(board.data(forType: .png), single)
      XCTAssertTrue(s.comparing)
    }
    s.presentDelivery(edited, pair: false)
    XCTAssertFalse(s.copyIncludesBoth)
    s.copyCurrent(to: board)
    XCTAssertEqual(board.data(forType: .png), single)
    s.outgoing = nil
    s.comparing = false
    XCTAssertFalse(s.copyIncludesBoth)
    s.copyCurrent(to: board)
    XCTAssertEqual(board.data(forType: .png), single)
  }

  @MainActor func testDirectLinkExplainsPublicAccessAndMissingControls() throws {
    let s = try fresh()
    s.add(Fixture.card(), showPreview: false)
    s.destination = { ShareSettings(destination: .s3, publicBase: "https://example.com") }
    let summary = try s.delivery(XCTUnwrap(s.current)).linkSummary
    for term in ["Anyone with the URL", "public file", "no viewer", "password", "expiry",
                 "discussion", "analytics"] {
      XCTAssertTrue(summary.contains(term), term)
    }
  }

  @MainActor func testRealOCRSelectiveCropUndoAndStale() async throws {
    let s = try fresh()
    XCTAssertTrue(PrivacyScan.matches("team picnic on December 24").isEmpty)
    XCTAssertEqual(PrivacyScan.matches("4242 4242 4242 4242").first?.0, "Card number")
    XCTAssertTrue(PrivacyScan.matches("4242 4242 4242 4243").isEmpty)
    s.add(Fixture.privateCard())
    let crop = CGRect(x: 0.15, y: 0.1, width: 0.8, height: 0.8)
    s.edit(Artwork(crop: crop))
    let id = try XCTUnwrap(s.selected)
    await s.indexingJobs[id]?.value
    let email = try XCTUnwrap(
      s.findings.first { $0.category == "Email" }, s.current?.text ?? "no text")
    let phone = try XCTUnwrap(
      s.findings.first { $0.category == "Phone" }, s.current?.text ?? "no text")
    s.review()
    s.accept([email.id])
    XCTAssertFalse(s.reviewing)
    XCTAssertEqual(s.current?.art.marks.count, 1)
    let image = try XCTUnwrap(s.preview)
    func covered(_ hit: Suggestion) -> Bool {
      black(
        image, Int(hit.rect.midX * CGFloat(image.width)),
        Int((1 - hit.rect.midY) * CGFloat(image.height)))
    }
    XCTAssertTrue(covered(email))
    XCTAssertFalse(covered(phone))
    XCTAssertTrue(s.findings.isEmpty)
    await s.indexingJobs[id]?.value
    XCTAssertFalse(s.findings.contains { $0.category == "Email" })
    s.undo()
    XCTAssertEqual(s.current?.art, Artwork(crop: crop))
    s.add(Fixture.card())
    s.accept([email.id, phone.id])
    XCTAssertTrue(s.current!.art.marks.isEmpty)
    XCTAssertTrue(s.findings.isEmpty)
    s.indexingJobs[s.selected!]?.cancel()
    s.indexingJobs[s.selected!] = nil
    XCTAssertEqual(s.reviewLabel, "Retry privacy scan")
    s.review()
    XCTAssertNotNil(s.indexingJobs[s.selected!])
  }

  @MainActor func testDeliveryLifecycleAndCompareMenu() throws {
    let s = try fresh()
    s.addSample()
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    let item = try XCTUnwrap(s.current)
    s.comparing = true
    s.copyCurrent(to: pb)
    XCTAssertEqual(
      pb.data(forType: .png),
      try Raster.encode(XCTUnwrap(s.delivery(item, comparing: s.previous).image)))
    s.onShare = { _, _ in XCTFail("Changed visibility must be reviewed") }
    s.destination = {
      ShareSettings(destination: .server, server: "https://example.com", isPrivate: true)
    }
    s.presentDelivery(item, pair: true)
    let opened = try XCTUnwrap(s.outgoing)
    s.destination = {
      ShareSettings(destination: .server, server: "https://example.com", isPrivate: false)
    }
    s.shareExport(opened)
    XCTAssertNotNil(s.failure)
    try FileManager.default.removeItem(at: s.library.original(XCTUnwrap(s.previous)))
    s.presentDelivery(item, pair: true)
    XCTAssertNil(s.outgoing)
  }

  @MainActor func testTallPagesIncludeEdgesAndTileBoundaries() throws {
    let seed = Fixture.privateCard()
    for h in [12000, 23040] {
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: 1200, height: h, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setFillColor(CGColor(gray: 1, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: h))
      let positions = [0, h / 2, h - 1200 - 320, h - 600]
      for y in positions { ctx.draw(seed, in: CGRect(x: 0, y: y, width: 1200, height: 600)) }
      let page = try XCTUnwrap(ctx.makeImage())
      let result = try PrivacyScan.read(page)
      XCTAssertEqual(result.suggestions.count, 8)
      for y in positions {
        let point = CGPoint(x: 0.4, y: CGFloat(y + 310) / CGFloat(h))
        XCTAssertTrue(
          result.suggestions.contains { $0.category == "Email" && $0.rect.contains(point) })
      }
    }
  }

  @MainActor func testSmallTextAtDocumentAndTileEdges() throws {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: 1200, height: 2400, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 2400))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for y in [10, 1200, 2316] {
      for (i, sample) in ["alex@example.com", "(415) 555-0198"].enumerated() {
        (sample as NSString).draw(
          at: CGPoint(x: 50, y: y + i * 28),
          withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    let scan = try PrivacyScan.read(XCTUnwrap(ctx.makeImage()))
    XCTAssertEqual(scan.suggestions.count, 6, scan.text)
  }
}
