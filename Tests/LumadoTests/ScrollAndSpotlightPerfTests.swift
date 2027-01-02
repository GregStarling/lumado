import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class ScrollAndSpotlightPerfTests: XCTestCase {
  private func renderRGBA(_ image: CGImage) throws -> Data {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: try XCTUnwrap(ctx.data), count: image.width * image.height * 4)
  }

  private func makeRichImage(width: Int, height: Int, isBGRA: Bool = false) -> CGImage {
    var raw = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let r = UInt8((x * 3 + y * 5) & 0xFF)
        let g = UInt8((x * 7 + y * 11) & 0xFF)
        let b = UInt8((x ^ (y * 2)) & 0xFF)
        let i = (y * width + x) * 4
        if isBGRA {
          raw[i + 0] = b
          raw[i + 1] = g
          raw[i + 2] = r
          raw[i + 3] = 255
        } else {
          raw[i + 0] = r
          raw[i + 1] = g
          raw[i + 2] = b
          raw[i + 3] = 255
        }
      }
    }
    let bitmapInfo: CGBitmapInfo =
      isBGRA
      ? CGBitmapInfo(
        rawValue: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue)
      : CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: bitmapInfo, provider: CGDataProvider(data: Data(raw) as CFData)!,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  private func makeScrollingDoc(width: Int, height: Int, repeatEvery: Int? = nil) throws -> CGImage
  {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for y in stride(from: 0, to: height, by: 16) {
      let row = repeatEvery.map { y % $0 } ?? y
      let r = CGFloat((row * 17) % 83) / 100
      let g = CGFloat((row * 31) % 89) / 100
      let b = CGFloat((row * 47) % 97) / 100
      ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
      ctx.fill(CGRect(x: 24, y: y, width: 110 + (row * 13) % max(40, width - 190), height: 9))
    }
    return try XCTUnwrap(ctx.makeImage())
  }

  /// Reference CoreGraphics evenOdd spotlight render for exact byte-for-byte parity tests.
  private func renderSpotlightsReference(_ art: Artwork, base: CGImage) throws -> CGImage {
    let frame = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(base, in: frame)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    for m in art.marks where m.kind != .spotlight {
      m.draw(frame, source: m.kind.hides ? ctx.makeImage() : nil)
    }
    let visible = CGRect(
      origin: frame.point(art.crop.origin),
      size: CGSize(width: frame.width * art.crop.width, height: frame.height * art.crop.height))
    let spots = art.marks.filter {
      $0.kind == .spotlight && !$0.box.isEmpty && $0.bounds(frame).intersects(visible)
    }
    if !spots.isEmpty {
      ctx.saveGState()
      for spot in spots {
        ctx.addRect(visible)
        ctx.addRect(spot.bounds(frame).intersection(visible))
        ctx.clip(using: .evenOdd)
      }
      ctx.setFillColor(CGColor(gray: 0, alpha: 0.33))
      ctx.fill(visible)
      ctx.restoreGState()
      for spot in spots { spot.draw(frame, factor: 1) }
    }
    var output = try XCTUnwrap(ctx.makeImage())
    if art.crop != unitSquare {
      output = try XCTUnwrap(output.cropping(to: art.crop.imagePixels(in: output)))
    }
    return output
  }

  private func assertByteExact(_ a: CGImage, _ b: CGImage, _ label: String) throws {
    XCTAssertEqual(a.width, b.width, "\(label): width mismatch")
    XCTAssertEqual(a.height, b.height, "\(label): height mismatch")
    let da = try renderRGBA(a)
    let db = try renderRGBA(b)
    XCTAssertEqual(da.count, db.count, "\(label): byte count mismatch")
    var maxDiff = 0
    var diffBytes = 0
    da.withUnsafeBytes { pa in
      db.withUnsafeBytes { pb in
        let ba = pa.bindMemory(to: UInt8.self)
        let bb = pb.bindMemory(to: UInt8.self)
        for i in 0..<ba.count {
          let d = abs(Int(ba[i]) - Int(bb[i]))
          if d > 0 {
            diffBytes += 1
            if d > maxDiff { maxDiff = d }
          }
        }
      }
    }
    XCTAssertEqual(maxDiff, 0, "\(label): maxDiff=\(maxDiff) diffBytes=\(diffBytes)")
    XCTAssertEqual(diffBytes, 0, "\(label): diffBytes=\(diffBytes)")
  }

  // MARK: - Scrolling Bad-Condition & Parity Tests

  func testCroppedCGImageNonZeroOriginMatchesCGContextFallback() throws {
    let fullRGBA = makeRichImage(width: 500, height: 500, isBGRA: false)
    let fullBGRA = makeRichImage(width: 500, height: 500, isBGRA: true)

    // Encode & decode PNG to test ImageIO-backed CGImage cropping too.
    let pngData = try Raster.encode(fullRGBA)
    let src = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
    let pngDecoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))

    let ctxImg: CGImage = try {
      let c = try XCTUnwrap(
        CGContext(
          data: nil, width: 500, height: 500, bitsPerComponent: 8, bytesPerRow: 500 * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      c.draw(fullRGBA, in: CGRect(x: 0, y: 0, width: 500, height: 500))
      return try XCTUnwrap(c.makeImage())
    }()

    let cropRect = CGRect(x: 73, y: 141, width: 220, height: 240)
    let croppedRGBA = try XCTUnwrap(fullRGBA.cropping(to: cropRect))
    let croppedBGRA = try XCTUnwrap(fullBGRA.cropping(to: cropRect))
    let croppedCtx = try XCTUnwrap(ctxImg.cropping(to: cropRect))
    let croppedPNG = try XCTUnwrap(pngDecoded.cropping(to: cropRect))
    let doubleCropped = try XCTUnwrap(
      croppedRGBA.cropping(to: CGRect(x: 19, y: 27, width: 150, height: 160)))

    for (name, img, expectZeroCopy) in [
      ("croppedRGBA", croppedRGBA, true),
      ("croppedBGRA", croppedBGRA, true),
      ("croppedCGContext", croppedCtx, true),
      ("doubleCropped", doubleCropped, true),
      ("croppedPNG", croppedPNG, false),
    ] {
      let stripes = try Stripes(img)
      if expectZeroCopy {
        XCTAssertTrue(stripes.usedZeroCopy, "\(name) should use zero-copy fast path")
      }
      XCTAssertEqual(
        stripes.rgbaPixelsCopy(), try renderRGBA(img),
        "\(name) pixels must match CGContext draw byte-for-byte")
    }

    // Verify ScrollJoin aligns and stitches non-zero X/Y cropped frames cleanly.
    let doc = try makeScrollingDoc(width: 600, height: 1200)
    let f0 = try XCTUnwrap(doc.cropping(to: CGRect(x: 64, y: 50, width: 420, height: 360)))
    let f1 = try XCTUnwrap(doc.cropping(to: CGRect(x: 64, y: 210, width: 420, height: 360)))
    let f2 = try XCTUnwrap(doc.cropping(to: CGRect(x: 64, y: 375, width: 420, height: 360)))
    var join = try ScrollJoin(f0)
    XCTAssertEqual(try join.append(f1), .appended(160))
    XCTAssertEqual(try join.append(f2), .appended(165))
    let expected = try XCTUnwrap(doc.cropping(to: CGRect(x: 64, y: 50, width: 420, height: 685)))
    try assertByteExact(join.output, expected, "Non-zero-origin cropped ScrollJoin output")
  }

  func testNonStandardPixelFormatsAndBGRARGBAParity() throws {
    // 1. BGRA vs RGBA Rec.601 luma strip parity (verifies R/B weights are NOT swapped)
    let rgbaImg = makeRichImage(width: 320, height: 240, isBGRA: false)
    let bgraImg = makeRichImage(width: 320, height: 240, isBGRA: true)
    let sRGBA = try Stripes(rgbaImg)
    let sBGRA = try Stripes(bgraImg)
    XCTAssertTrue(sRGBA.usedZeroCopy)
    XCTAssertTrue(sBGRA.usedZeroCopy)
    XCTAssertFalse(sRGBA.isBGRA)
    XCTAssertTrue(sBGRA.isBGRA)
    XCTAssertEqual(sRGBA.rows, sBGRA.rows, "BGRA and RGBA must yield identical Rec.601 luma strips")
    XCTAssertEqual(sRGBA.rgbaPixelsCopy(), sBGRA.rgbaPixelsCopy())

    // Mixed BGRA -> RGBA pair must align cleanly via normalizedRGBA()
    let doc = try makeScrollingDoc(width: 400, height: 900)
    let frame0 = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 320)))
    let frame1RGBA = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: 120, width: 400, height: 320)))
    // Re-encode frame1 as BGRA32Little
    let rgbaBytes = try renderRGBA(frame1RGBA)
    var bgraBytes = Data(count: rgbaBytes.count)
    rgbaBytes.withUnsafeBytes { src in
      bgraBytes.withUnsafeMutableBytes { dst in
        let s = src.bindMemory(to: UInt8.self)
        let d = dst.bindMemory(to: UInt8.self)
        for i in stride(from: 0, to: s.count, by: 4) {
          d[i + 0] = s[i + 2]
          d[i + 1] = s[i + 1]
          d[i + 2] = s[i + 0]
          d[i + 3] = s[i + 3]
        }
      }
    }
    let frame1BGRA = try XCTUnwrap(
      CGImage(
        width: 400, height: 320, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 400 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(
          rawValue: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue),
        provider: CGDataProvider(data: bgraBytes as CFData)!,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    var mixedJoin = try ScrollJoin(frame0)
    XCTAssertEqual(try mixedJoin.append(frame1BGRA), .appended(120))

    // 2. 8-bit Grayscale -> falls back cleanly to CGContext and aligns accurately
    func makeGrayFrame(_ top: Int) throws -> CGImage {
      let cropped = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: top, width: 400, height: 320)))
      let gCtx = try XCTUnwrap(
        CGContext(
          data: nil, width: 400, height: 320, bitsPerComponent: 8, bytesPerRow: 400,
          space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue))
      gCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: 400, height: 320))
      return try XCTUnwrap(gCtx.makeImage())
    }
    let gray0 = try makeGrayFrame(0)
    let gray1 = try makeGrayFrame(140)
    let sGray = try Stripes(gray0)
    XCTAssertFalse(sGray.usedZeroCopy, "Grayscale 8bpp must fall back to CGContext")
    XCTAssertEqual(sGray.rgbaPixelsCopy(), try renderRGBA(gray0))
    var grayJoin = try ScrollJoin(gray0)
    XCTAssertEqual(try grayJoin.append(gray1), .appended(140))

    // 3. 16-bit RGBA (64bpp) -> falls back cleanly to CGContext and aligns accurately
    func make16BitFrame(_ top: Int) throws -> CGImage {
      let cropped = try XCTUnwrap(doc.cropping(to: CGRect(x: 0, y: top, width: 400, height: 320)))
      let ctx16 = try XCTUnwrap(
        CGContext(
          data: nil, width: 400, height: 320, bitsPerComponent: 16, bytesPerRow: 400 * 8,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGBitmapInfo.byteOrder16Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx16.draw(cropped, in: CGRect(x: 0, y: 0, width: 400, height: 320))
      return try XCTUnwrap(ctx16.makeImage())
    }
    let img16_0 = try make16BitFrame(0)
    let img16_1 = try make16BitFrame(135)
    let s16 = try Stripes(img16_0)
    XCTAssertFalse(s16.usedZeroCopy, "16-bit 64bpp must fall back to CGContext")
    XCTAssertEqual(s16.rgbaPixelsCopy(), try renderRGBA(img16_0))
    var join16 = try ScrollJoin(img16_0)
    XCTAssertEqual(try join16.append(img16_1), .appended(135))
  }

  func testAmbiguousPeriodicTableRejectedInBothExactAndSoftModes() throws {
    // 1. Exact periodic table
    let exactPeriodic = try makeScrollingDoc(width: 400, height: 1200, repeatEvery: 64)
    let ef0 = try XCTUnwrap(exactPeriodic.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 400)))
    let ef1 = try XCTUnwrap(
      exactPeriodic.cropping(to: CGRect(x: 0, y: 80, width: 400, height: 400)))
    XCTAssertNil(try Stripes(ef0).alignment(to: try Stripes(ef1)))

    // 2. Soft-gradient periodic table (forces softAlignment + quickEdgeProbe)
    func renderPeriodicSoft(scrollTop: Int) throws -> CGImage {
      let w = 480
      let h = 480
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
      let pitch = 72
      var docY = 0
      while docY < scrollTop + h + pitch {
        let localTop = docY - scrollTop
        if localTop + 44 > 0 && localTop < h {
          let t = max(0, min(1, CGFloat(localTop) / CGFloat(h)))
          // Smooth viewport gradient so exact match fails and softAlignment runs.
          ctx.setFillColor(
            CGColor(red: 0.20 - 0.08 * t, green: 0.62 - 0.10 * t, blue: 0.98 - 0.04 * t, alpha: 1))
          ctx.fill(CGRect(x: 40, y: h - localTop - 44, width: 360, height: 44))
          ctx.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1))
          ctx.fill(CGRect(x: 60, y: h - localTop - 28, width: 180, height: 12))
        }
        docY += pitch
      }
      return try XCTUnwrap(ctx.makeImage())
    }
    let sf0 = try renderPeriodicSoft(scrollTop: 0)
    let sf1 = try renderPeriodicSoft(scrollTop: 90)
    XCTAssertNil(
      try Stripes(sf0).alignment(to: try Stripes(sf1)),
      "Periodic soft-gradient content must be rejected as ambiguous")
  }

  // MARK: - Spotlight Bit-Exact Parity & Bad-Condition Tests

  func testSpotlightVImageBitExactAcrossOverlappingEdgeTinySemiTransparentAndLargeImages() throws {
    // 1. Rich opaque 400x200 image: single, overlapping, out-of-bounds, 1px, full-cover, cropped
    let base = makeRichImage(width: 400, height: 200)
    let cases: [(String, Artwork)] = [
      (
        "singleSpot",
        Artwork(marks: [
          Mark(kind: .spotlight, points: [.init(x: 0.25, y: 0.25), .init(x: 0.75, y: 0.75)])
        ])
      ),
      (
        "threeOverlappingSpots",
        Artwork(marks: [
          Mark(
            kind: .spotlight, points: [.init(x: 0.1, y: 0.1), .init(x: 0.5, y: 0.6)],
            rgb: [1, 0.3, 0.5]),
          Mark(
            kind: .spotlight, points: [.init(x: 0.35, y: 0.25), .init(x: 0.75, y: 0.8)],
            rgb: [0.2, 0.7, 1]),
          Mark(
            kind: .spotlight, points: [.init(x: 0.6, y: 0.4), .init(x: 0.9, y: 0.9)],
            rgb: [0.2, 0.9, 0.4]),
        ])
      ),
      (
        "outOfBoundsSpots",
        Artwork(marks: [
          Mark(kind: .spotlight, points: [.init(x: -0.25, y: -0.25), .init(x: 0.25, y: 0.5)]),
          Mark(kind: .spotlight, points: [.init(x: 0.75, y: 0.5), .init(x: 1.25, y: 1.25)]),
        ])
      ),
      (
        "tiny1pxSpot",
        Artwork(marks: [
          Mark(
            kind: .spotlight,
            points: [.init(x: 100.0 / 400.0, y: 50.0 / 200.0), .init(x: 101.0 / 400.0, y: 51.0 / 200.0)])
        ])
      ),
      (
        "fullCoverSpot",
        Artwork(marks: [
          Mark(kind: .spotlight, points: [.init(x: 0, y: 0), .init(x: 1, y: 1)])
        ])
      ),
      (
        "croppedIntegerVisible",
        Artwork(
          marks: [
            Mark(kind: .spotlight, points: [.init(x: 0.2, y: 0.2), .init(x: 0.8, y: 0.8)])
          ],
          crop: CGRect(x: 0.1, y: 0.1, width: 0.7, height: 0.8))
      ),
      (
        "fractionalSubpixelFallback",
        Artwork(marks: [
          Mark(
            kind: .spotlight,
            points: [.init(x: 0.12345, y: 0.23456), .init(x: 0.67891, y: 0.78912)])
        ])
      ),
    ]

    for (name, art) in cases {
      let actual = try art.render(base)
      let expected = try renderSpotlightsReference(art, base: base)
      try assertByteExact(actual, expected, name)
    }

    // 2. Semi-transparent image (alpha 0..255 premultiplied) must match CG source-over bit-for-bit
    let semiCtx = try XCTUnwrap(
      CGContext(
        data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 256 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let semiPtr = try XCTUnwrap(semiCtx.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<256 {
      for x in 0..<256 {
        let a = UInt8(y)
        let c = UInt8(min(x, y))
        let i = (y * 256 + x) * 4
        semiPtr[i + 0] = c
        semiPtr[i + 1] = UInt8((Int(c) * 3) % (Int(a) + 1))
        semiPtr[i + 2] = UInt8((Int(c) * 7) % (Int(a) + 1))
        semiPtr[i + 3] = a
      }
    }
    let semiImg = try XCTUnwrap(semiCtx.makeImage())
    let semiArt = Artwork(marks: [
      Mark(kind: .spotlight, points: [.init(x: 0.25, y: 0.25), .init(x: 0.75, y: 0.75)])
    ])
    try assertByteExact(
      try semiArt.render(semiImg), try renderSpotlightsReference(semiArt, base: semiImg),
      "semiTransparentAlphaRamp")

    // 3. Large parallel tiled path (> 262,144 pixels) with 3 overlapping spotlights
    let large = makeRichImage(width: 1024, height: 1024)
    let largeArt = Artwork(marks: [
      Mark(kind: .spotlight, points: [.init(x: 0.125, y: 0.125), .init(x: 0.5, y: 0.5)]),
      Mark(kind: .spotlight, points: [.init(x: 0.375, y: 0.25), .init(x: 0.75, y: 0.625)]),
      Mark(kind: .spotlight, points: [.init(x: 0.625, y: 0.5), .init(x: 0.875, y: 0.875)]),
    ])
    try assertByteExact(
      try largeArt.render(large), try renderSpotlightsReference(largeArt, base: large),
      "largeParallelTiled3Spots")
  }

  func testSpotlightFastPathPreconditionsFallBackCleanly() throws {
    let frame = CGRect(x: 0, y: 0, width: 400, height: 200)
    let intSpot = [Mark(kind: .spotlight, points: [.init(x: 0.25, y: 0.25), .init(x: 0.75, y: 0.75)])]
    let fracSpot = [
      Mark(kind: .spotlight, points: [.init(x: 0.1234, y: 0.25), .init(x: 0.75, y: 0.75)])
    ]

    func makeCtx() throws -> CGContext {
      try XCTUnwrap(
        CGContext(
          data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    // Integer-aligned identity context -> fast path taken
    let c1 = try makeCtx()
    XCTAssertTrue(Artwork.dimSpotlightsVImage(intSpot, in: frame, visible: frame, ctx: c1))

    // Fractional coordinates -> cleanly declines fast path
    let c2 = try makeCtx()
    XCTAssertFalse(Artwork.dimSpotlightsVImage(fracSpot, in: frame, visible: frame, ctx: c2))

    // Non-identity CTM -> cleanly declines fast path
    let c3 = try makeCtx()
    c3.translateBy(x: 10, y: 5)
    XCTAssertFalse(Artwork.dimSpotlightsVImage(intSpot, in: frame, visible: frame, ctx: c3))

    // Non-full custom clip path -> cleanly declines fast path
    let c4 = try makeCtx()
    c4.clip(to: CGRect(x: 20, y: 20, width: 200, height: 100))
    XCTAssertFalse(Artwork.dimSpotlightsVImage(intSpot, in: frame, visible: frame, ctx: c4))
  }
}
