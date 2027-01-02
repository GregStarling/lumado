import AppKit
import XCTest

@testable import Lumado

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
  // Draw an extra on-screen layer in viewport coordinates. ScreenCaptureKit
  // suppresses the system cursor but cannot suppress every drawn pointer.
  private func overlay(_ input: CGImage, _ boxes: [CGRect]) -> CGImage {
    let context = CGContext(
      data: nil, width: input.width, height: input.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
    context.translateBy(x: 0, y: CGFloat(input.height))
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    for box in boxes { context.fillEllipse(in: box) }
    return context.makeImage()!
  }

  func testPageDrawnArrowsAndRingsSurviveTheEntireJoin() throws {
    let ctx = CGContext(
      data: nil, width: 400, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(page(), in: CGRect(x: 0, y: 0, width: 400, height: 1600))
    // Baked-in artwork on the first frame, across a seam and in the final rows.
    for y: CGFloat in [1550, 1200, 45] {
      ctx.setLineWidth(3)
      ctx.strokeEllipse(in: CGRect(x: 170, y: y - 24, width: 48, height: 48))
      ctx.move(to: CGPoint(x: 185, y: y + 15))
      ctx.addLine(to: CGPoint(x: 187, y: y - 14))
      ctx.addLine(to: CGPoint(x: 194, y: y - 6))
      ctx.addLine(to: CGPoint(x: 207, y: y - 7))
      ctx.fillPath()
    }
    let source = try XCTUnwrap(ctx.makeImage())
    var join = try ScrollJoin(frame(source, 0))
    for top in stride(from: 150, through: 1200, by: 150) {
      XCTAssertEqual(try join.append(frame(source, top)), .appended(150))
    }
    XCTAssertEqual(try Raster.encode(join.output), try Raster.encode(source))
  }

  @MainActor func testScrollPastDrawnPointerAndFinish() throws {
    let source = page()
    let cursor = CGRect(x: 180, y: 270, width: 18, height: 19)
    func sample(_ top: Int, _ x: CGFloat) -> CGImage {
      overlay(frame(source, top), [cursor.offsetBy(dx: x, dy: 0)])
    }
    var result: CGImage?
    let session = try ScrollSession(first: frame(source, 0)) { result = $0 }
    // The initial match is unobstructed. The pointer in the second frame
    // moves into the shared band on the next scroll, even if it stays put.
    for (top, x) in [(160, 0), (320, 0), (356, 80), (521, 15), (711, 42)] {
      XCTAssertTrue(session.accept(sample(top, CGFloat(x))))
      XCTAssertFalse(session.warning)
      XCTAssertEqual(session.height, 400 + top)
    }
    XCTAssertTrue(session.accept(sample(711, 132)))
    XCTAssertFalse(session.warning)
    XCTAssertEqual(session.height, 1111)
    session.finish(true)
    XCTAssertEqual(result?.height, 1111)
  }

  func testSeamUsesCleanRowsAroundStationaryOverlay() throws {
    let source = page()
    let radius = CGRect(x: 300, y: 262, width: 15, height: 18)
    // Sparse shadow pixels precede the solid shape. Two far-apart pixels
    // on the first row are still part of the same compact patch.
    let pointer = [
      CGRect(x: 302, y: 260, width: 1, height: 1),
      CGRect(x: 312, y: 260, width: 1, height: 1), radius,
    ]
    var join = try ScrollJoin(frame(source, 0))
    for top in [150, 300, 450, 600] {
      XCTAssertEqual(try join.append(overlay(frame(source, top), pointer)), .appended(150))
    }
    let area = CGRect(x: 0, y: 0, width: 400, height: 850)
    XCTAssertEqual(
      try Raster.encode(XCTUnwrap(join.output.cropping(to: area))),
      try Raster.encode(XCTUnwrap(source.cropping(to: area))))
  }

  func testPointerDoesNotAuthorizeUnrelatedOrRepeatedContent() throws {
    let cursor = CGRect(x: 230, y: 188, width: 16, height: 17)
    let source = page()
    var join = try ScrollJoin(overlay(frame(source, 320), [cursor]))
    let distant = frame(source, 890)
    let blank = overlay(distant, [CGRect(x: 0, y: 0, width: 400, height: 400)])
    for bad in [distant, blank, frame(source, 160), overlay(frame(source, 440), [
      CGRect(x: 20, y: 60, width: 120, height: 15)
    ]), overlay(frame(source, 440), [
      CGRect(x: 15, y: 50, width: 5, height: 6),
      CGRect(x: 155, y: 115, width: 6, height: 7),
      CGRect(x: 258, y: 161, width: 6, height: 8),
    ])] {
      XCTAssertEqual(try join.append(bad), .unmatched)
      XCTAssertEqual(join.count, 1)
    }
    XCTAssertEqual(try join.append(frame(source, 440)), .appended(120))
    let repeated = page(repeatEvery: 64)
    var ambiguous = try ScrollJoin(overlay(frame(repeated, 0), [cursor]))
    XCTAssertEqual(try ambiguous.append(overlay(frame(repeated, 85), [cursor])), .unmatched)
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

  @MainActor func testFinishNeedsAReadStartedAfterTheClick() async throws {
    let source = page()
    let first = frame(source, 0)
    let last = frame(source, 160)
    var results = [Int?]()
    var reads = 0
    let session = try ScrollSession(first: first) { results.append($0?.height) }
    defer { session.finish(false) }
    session.start {
      reads += 1
      if reads == 1 {
        // The page moved while the old sample was still in flight.
        session.requestFinish()
        return first
      }
      return last
    }
    for _ in 0..<80 where results.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(results, [560])
    XCTAssertFalse(session.warning)
  }

  @MainActor func testInterruptedReaderOffersExplicitRecovery() async throws {
    let first = frame(page(), 0)
    var results = [Int?]()
    let session = try ScrollSession(first: first) { results.append($0?.height) }
    session.start { throw CancellationError() }
    session.requestFinish()
    for _ in 0..<50 where !session.warning { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertTrue(session.warning)
    XCTAssertFalse(session.finishing)
    XCTAssertTrue(results.isEmpty)
    session.requestFinish()
    XCTAssertEqual(results, [400])
  }

  @MainActor func testCancelWhileWaitingForFinalReadDiscardsResult() async throws {
    let source = page()
    var results = [Int?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0?.height) }
    session.start {
      session.finish(false)
      return self.frame(source, 160)
    }
    session.requestFinish()
    for _ in 0..<50 where results.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertEqual(results, [nil])
    XCTAssertFalse(session.warning)
  }

  func testViewportShadedChatBubblesStitchCleanlyAndStillRejectWrongOffsets() throws {
    // Simulate Apple Messages: right-aligned blue bubbles take a screen-space
    // vertical gradient (lighter near the top of the viewport, deeper blue near
    // the bottom), so scrolling shifts bubble RGB values smoothly by ~15-24 levels.
    let width = 600
    let viewport = 500
    struct Bubble {
      let y: Int
      let height: Int
      let outgoing: Bool
      let label: String
    }
    let messages: [Bubble] = (0..<14).map { idx in
      Bubble(
        y: 20 + idx * 105,
        height: 76,
        outgoing: idx % 2 == 1,
        label: "Message #\(idx) — testing smooth scroll join with screen-space gradient \(idx * 17)")
    }
    func renderViewport(scrollTop: Int) throws -> CGImage {
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: width, height: viewport, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: viewport))
      for msg in messages {
        let localTop = msg.y - scrollTop
        let localBottom = localTop + msg.height
        guard localBottom > 0, localTop < viewport else { continue }
        // CoreGraphics origin is bottom-left.
        let rect = CGRect(
          x: msg.outgoing ? 170 : 24,
          y: viewport - localBottom,
          width: 400,
          height: msg.height)
        let path = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        if msg.outgoing {
          // Screen-space vertical blue gradient fixed to viewport coordinates.
          let colors = [
            CGColor(red: 0.24, green: 0.66, blue: 1.0, alpha: 1.0),
            CGColor(red: 0.05, green: 0.45, blue: 0.96, alpha: 1.0),
          ] as CFArray
          let grad = try XCTUnwrap(
            CGGradient(
              colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors,
              locations: [0.0, 1.0]))
          ctx.drawLinearGradient(
            grad, start: CGPoint(x: 0, y: viewport), end: CGPoint(x: 0, y: 0), options: [])
        } else {
          ctx.setFillColor(CGColor(red: 0.91, green: 0.91, blue: 0.93, alpha: 1))
          ctx.fill(rect)
        }
        ctx.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (msg.label as NSString).draw(
          in: rect.insetBy(dx: 14, dy: 14),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: msg.outgoing ? NSColor.white : NSColor.black,
          ])
        NSGraphicsContext.restoreGraphicsState()
      }
      return try XCTUnwrap(ctx.makeImage())
    }

    var join = try ScrollJoin(renderViewport(scrollTop: 0))
    for top in [165, 340, 520] {
      let step = top - (join.output.height - viewport)
      XCTAssertEqual(try join.append(try renderViewport(scrollTop: top)), .appended(step))
    }
    XCTAssertEqual(join.count, 4)
    XCTAssertEqual(join.output.height, viewport + 520)

    // Scrolling backward or jumping past overlap must still fail alignment.
    XCTAssertEqual(try join.append(try renderViewport(scrollTop: 100)), .unmatched)
    XCTAssertEqual(try join.append(try renderViewport(scrollTop: 990)), .unmatched)
  }

  func testShiftZeroWithRetinaOverlayScrollbarAndTintShiftStaysUnchanged() throws {
    // Reproduces Messages activating and fading in a 32px Retina overlay scrollbar
    // on the right edge before any scrolling has occurred (shift == 0), then scrolling.
    let width = 1200
    let viewport = 700
    func render(scrollTop: Int, activeTint: Bool, showScrollbar: Bool) throws -> CGImage {
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: width, height: viewport, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: viewport))
      for idx in 0..<18 {
        let localTop = 20 + idx * 96 - scrollTop
        let localBottom = localTop + 70
        guard localBottom > 0, localTop < viewport else { continue }
        let outgoing = idx % 2 == 1
        let rect = CGRect(
          x: outgoing ? 320 : 30, y: viewport - localBottom, width: 820, height: 70)
        let blueShift: CGFloat = activeTint ? 0.04 : 0.0
        ctx.setFillColor(
          outgoing
            ? CGColor(red: 0.14 + blueShift, green: 0.56 + blueShift, blue: 0.98, alpha: 1)
            : CGColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 1))
        ctx.fill(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ("Chat bubble #\(idx) with unique text \(idx * 31)" as NSString).draw(
          at: CGPoint(x: rect.minX + 16, y: rect.minY + 24),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: 18, weight: .medium),
            .foregroundColor: outgoing ? NSColor.white : NSColor.black,
          ])
        NSGraphicsContext.restoreGraphicsState()
      }
      if showScrollbar {
        // 32px-wide Retina overlay scrollbar thumb near the right edge.
        ctx.setFillColor(CGColor(gray: 0.45, alpha: 1))
        ctx.fill(CGRect(x: width - 38, y: 120, width: 22, height: 320))
      }
      return try XCTUnwrap(ctx.makeImage())
    }

    var join = try ScrollJoin(render(scrollTop: 0, activeTint: false, showScrollbar: false))
    // Tick #1 after activation: same scroll position, slight tint shift + Retina scrollbar.
    XCTAssertEqual(
      try join.append(render(scrollTop: 0, activeTint: true, showScrollbar: true)), .unchanged)
    // Next scroll step with scrollbar still visible joins cleanly.
    XCTAssertEqual(
      try join.append(render(scrollTop: 220, activeTint: true, showScrollbar: true)), .appended(220))
    XCTAssertEqual(
      try join.append(render(scrollTop: 440, activeTint: true, showScrollbar: true)), .appended(220))
    XCTAssertEqual(join.count, 3)
  }

  func testDeferredJoinPixelExactParityWithEagerComposite() throws {
    // Reference implementation of the original eager CGContext stitch.
    func eagerStitch(first: CGImage, steps: [(frame: CGImage, shift: Int, cut: Int)]) throws -> CGImage {
      var image = first
      for step in steps {
        let w = image.width
        let h = image.height + step.shift
        let ctx = try XCTUnwrap(
          CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: step.shift, width: w, height: image.height))
        ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: step.frame.height - step.cut))
        ctx.draw(step.frame, in: CGRect(x: 0, y: 0, width: w, height: step.frame.height))
        image = try XCTUnwrap(ctx.makeImage())
      }
      return image
    }

    let source = page()
    let pointer = [CGRect(x: 300, y: 262, width: 15, height: 18)]
    let f0 = frame(source, 0)
    let tops = [150, 300, 450, 600, 750, 900]
    var join = try ScrollJoin(f0)
    for top in tops {
      XCTAssertEqual(try join.append(overlay(frame(source, top), pointer)), .appended(150))
    }
    let outputPNG = try Raster.encode(join.output)
    let cleanArea = CGRect(x: 0, y: 0, width: 400, height: 1150)
    XCTAssertEqual(
      try Raster.encode(XCTUnwrap(join.output.cropping(to: cleanArea))),
      try Raster.encode(XCTUnwrap(source.cropping(to: cleanArea))))
    // Verify takeOutput() produces identical bytes to non-mutating output.
    var consumed = join
    XCTAssertEqual(try Raster.encode(consumed.takeOutput()), outputPNG)

    // Verify exact parity on unobstructed variable-shift scroll vs eager CGContext composite.
    let varTops = [150, 310, 490, 660, 840, 1020]
    var exactJoin = try ScrollJoin(f0)
    var eagerSteps: [(frame: CGImage, shift: Int, cut: Int)] = []
    var prev = 0
    for top in varTops {
      let next = frame(source, top)
      let shift = top - prev
      XCTAssertEqual(try exactJoin.append(next), .appended(shift))
      eagerSteps.append((next, shift, (400 - shift + 1) / 2))
      prev = top
    }
    let eagerRef = try eagerStitch(first: f0, steps: eagerSteps)
    let expectedClean = try Raster.encode(
      XCTUnwrap(source.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 1420))))
    XCTAssertEqual(try Raster.encode(exactJoin.output), try Raster.encode(eagerRef))
    XCTAssertEqual(try Raster.encode(exactJoin.output), expectedClean)
  }

  @MainActor func testScrollSessionOffMainAlignmentAndOverlapRecovery() async throws {
    let source = page()
    var results = [CGImage?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0) }
    defer { session.finish(false) }

    // Sequence: progress -> gap (warning) -> scroll back to match (recover) -> progress -> done.
    let sequence = [160, 960, 160, 320]
    var index = 0
    session.start {
      let top = sequence[min(index, sequence.count - 1)]
      index += 1
      if index == sequence.count { session.requestFinish() }
      return self.frame(source, top)
    }

    for _ in 0..<120 where results.isEmpty {
      try await Task.sleep(for: .milliseconds(40))
    }
    let finalImage = try XCTUnwrap(results.first ?? nil)
    XCTAssertEqual(finalImage.height, 720)
    XCTAssertEqual(session.sectionCount, 3)
    XCTAssertFalse(session.warning)
    XCTAssertLessThanOrEqual(session.liveStrip.width, 240)
    XCTAssertEqual(
      try Raster.encode(finalImage),
      try Raster.encode(XCTUnwrap(source.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 720)))))
  }
}
