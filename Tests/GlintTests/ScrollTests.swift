import AppKit
import XCTest

@testable import Glint

final class ScrollTests: XCTestCase {
  func page(repeatEvery: Int = 2000) -> CGImage {
    let ctx = CGContext(
      data: nil, width: 400, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 1600))
    for y in stride(from: 0, to: 1600, by: 16) {
      let row = y % repeatEvery
      ctx.setFillColor(CGColor(gray: CGFloat(row % 73) / 100, alpha: 1))
      ctx.fill(CGRect(x: 20, y: y, width: 125 + row % 231, height: 8))
    }
    return ctx.makeImage()!
  }
  func frame(_ image: CGImage, _ top: Int) -> CGImage {
    image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: 400))!
  }
  func testScrollingPixelsGapReverseRepeatAndCap() throws {
    let page = page()
    var join = try ScrollJoin(frame(page, 0))
    XCTAssertEqual(try join.append(frame(page, 0)), .unchanged)
    XCTAssertEqual(try join.append(frame(page, 193)), .appended(193))
    XCTAssertEqual(try join.append(frame(page, 0)), .unmatched)
    XCTAssertEqual(try join.append(frame(page, 950)), .unmatched)
    XCTAssertEqual(try join.append(frame(page, 386)), .appended(193))
    XCTAssertEqual(try join.append(frame(page, 599)), .appended(213))
    XCTAssertEqual(join.count, 4)
    XCTAssertEqual(join.output.height, 999)
    XCTAssertEqual(
      try Raster.encode(join.output),
      try Raster.encode(page.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 999))!))
    var capped = try ScrollJoin(frame(page, 0), pixelBudget: 400 * 500)
    XCTAssertEqual(try capped.append(frame(page, 193)), .full)
    XCTAssertEqual(capped.output.height, 400)
    let repeated = self.page(repeatEvery: 64)
    var ambiguous = try ScrollJoin(frame(repeated, 0))
    XCTAssertEqual(try ambiguous.append(frame(repeated, 85)), .unmatched)
    XCTAssertThrowsError(try ScrollJoin(Fixture.card(width: 60, height: 40)))
  }

  @MainActor func testCancelDuringReadDoesNotCommit() async throws {
    let page = page()
    var results = [Int?]()
    let s = try ScrollSession(first: frame(page, 0)) { results.append($0?.height) }
    s.start {
      s.finish(false)
      return self.frame(page, 120)
    }
    try await Task.sleep(for: .milliseconds(520))
    s.finish(true)
    XCTAssertEqual(results, [nil])
    XCTAssertFalse(s.accept(frame(page, 120)))
    let next = try ScrollSession(first: frame(page, 0)) { results.append($0?.height) }
    XCTAssertTrue(next.accept(frame(page, 120)))
    XCTAssertTrue(next.accept(frame(page, 980)))
    XCTAssertTrue(next.warning)
    next.finish(true)
    XCTAssertEqual(results, [nil, 520])
  }

  @MainActor func testNumberedRowsNeverMatchWrongOffset() throws {
    let width = 960
    let height = 3000
    let side = 720
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for i in 0..<100 {
      ("Row #\(i)     Test up and down in a numbered table." as NSString).draw(
        at: CGPoint(x: 50, y: 30 * i + 3),
        withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let table = try XCTUnwrap(ctx.makeImage())
    func part(_ top: Int) -> CGImage {
      table.cropping(to: CGRect(x: 0, y: top, width: width, height: side))!
    }
    let base = try ScrollJoin(part(800))
    for delta in stride(from: -200, through: 650, by: 5) {
      var join = base
      let change = try join.append(part(800 + delta))
      if delta == 0 {
        XCTAssertEqual(change, .unchanged)
      } else if (1...430).contains(delta) {
        XCTAssertEqual(change, .appended(delta))
      } else {
        XCTAssertEqual(change, .unmatched)
      }
    }
  }

  @MainActor func testFinishCollectsLastFrameAndDenialDoesNotCommit() async throws {
    let page = page()
    var results = [Int?]()
    let join = try ScrollSession(first: frame(page, 0)) { results.append($0?.height) }
    join.start { self.frame(page, 160) }
    join.requestFinish()
    for _ in 0..<40 where results.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertEqual(results, [560])
    let failed = try ScrollSession(first: frame(page, 0)) { results.append($0?.height) }
    failed.start { throw Problem("Denied") }
    failed.requestFinish()
    for _ in 0..<40 where !failed.warning { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertTrue(failed.warning)
    XCTAssertFalse(failed.finishing)
    failed.finish(false)
    XCTAssertEqual(results, [560, nil])
  }
}
