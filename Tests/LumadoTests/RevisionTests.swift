import AppKit
import XCTest

@testable import Lumado

final class RevisionTests: XCTestCase {
  @MainActor func testStalePopover() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let s = try Studio(at: dir)
    defer {
      for job in s.indexingJobs.values { job.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    var popup: Capture?
    s.onPreview = { popup = $0 }
    s.add(Fixture.card(), title: "A")
    let flyout = try XCTUnwrap(popup)
    let disk = try Raster.encode(Raster.load(s.library.original(flyout)))
    let original = try Raster.encode(XCTUnwrap(s.preview))
    s.edit(Artwork(marks: [Mark(kind: .redact, points: [.zero, CGPoint(x: 1, y: 1)])]))
    let edited = try Raster.encode(XCTUnwrap(s.preview))
    XCTAssertNotEqual(original, edited)
    s.add(Fixture.card(palette: 1), title: "B", showPreview: false)
    var exported: Data?
    s.onShare = { file, _ in exported = try? Data(contentsOf: file) }
    s.share(flyout)
    XCTAssertEqual(exported, edited)
    XCTAssertNotEqual(exported, disk)
    s.select(flyout)
    XCTAssertEqual(try Raster.encode(XCTUnwrap(s.preview)), edited)
    s.share(s.current!)
    XCTAssertEqual(exported, edited)
    exported = nil
    s.remove()
    s.share(flyout)
    s.select(flyout)
    XCTAssertNil(exported)
    XCTAssertNotEqual(s.selected, flyout.id)
  }
  @MainActor func testTransparentEffect() async throws {
    let width = 200
    let height = 200
    let ctx = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    for x in stride(from: 0, to: width, by: 4) {
      ctx.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    let base = ctx.makeImage()!
    for kind in [Tool.blur, .pixelate] {
      let a = Artwork(marks: [Mark(kind: kind, points: [.zero, CGPoint(x: 1, y: 1)])])
      let export = try Raster.encode(a.render(base))
      let bm = NSBitmapImageRep(data: export)!
      let alpha = (96...103).map { bm.colorAt(x: $0, y: 100)!.alphaComponent }
      XCTAssertLessThan(alpha.max()!, 0.9)
      XCTAssertGreaterThan(alpha.min()!, 0.01)
    }
  }
  @MainActor func testLostOCR() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    do {
      let s = try Studio(at: dir)
      s.add(Fixture.card(), title: "A", showPreview: false)
      for job in s.indexingJobs.values { job.cancel() }
    }
    let restarted = try Studio(at: dir)
    let jobs = restarted.indexingJobs
    for job in jobs.values { await job.value }
    XCTAssertTrue(restarted.current!.matches("Quiet hours"))
  }
}
