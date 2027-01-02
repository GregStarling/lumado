import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Lumado

final class ParallelPNGEncoderTests: XCTestCase {
  // MARK: - Helpers

  private func encodeWithImageIO(_ img: CGImage) throws -> Data {
    let data = NSMutableData()
    let dest = try XCTUnwrap(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, img, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return data as Data
  }

  private func decodePremultipliedRGBA(_ pngData: Data, colorSpace: CGColorSpace) throws -> [UInt8] {
    let src = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
    let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    let w = img.width
    let h = img.height
    var out = [UInt8](repeating: 0, count: w * h * 4)
    try out.withUnsafeMutableBytes { buf in
      let ctx = try XCTUnwrap(
        CGContext(
          data: buf.baseAddress, width: w, height: h,
          bitsPerComponent: 8, bytesPerRow: w * 4,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setBlendMode(.copy)
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return out
  }

  private func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
    XCTAssertEqual(a.count, b.count)
    if a == b { return 0 }
    var worst = 0
    for i in 0..<min(a.count, b.count) {
      let d = abs(Int(a[i]) - Int(b[i]))
      if d > worst { worst = d }
    }
    return worst
  }

  private func pngHeaderInfo(_ data: Data) -> (width: Int, height: Int, colorType: UInt8, chunks: [String]) {
    let bytes = [UInt8](data)
    XCTAssertGreaterThanOrEqual(bytes.count, 33)
    XCTAssertEqual(Array(bytes[0..<8]), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let width = (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
    let height = (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
    let colorType = bytes[25]
    var chunks = [String]()
    var offset = 8
    while offset + 12 <= bytes.count {
      let len =
        (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16)
        | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
      let type = String(bytes: bytes[(offset + 4)..<(offset + 8)], encoding: .ascii) ?? "?"
      chunks.append(type)
      offset += 12 + len
    }
    XCTAssertEqual(offset, bytes.count, "PNG chunk framing must end at exact byte count")
    return (width, height, colorType, chunks)
  }

  private func makeTestImage(
    width: Int,
    height: Int,
    colorSpace: CGColorSpace,
    bitmapInfo: CGBitmapInfo,
    draw: (CGContext) -> Void
  ) throws -> CGImage {
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: bitmapInfo.rawValue))
    draw(ctx)
    return try XCTUnwrap(ctx.makeImage())
  }

  // MARK: - Core Lossless Round-Trip Tests

  func testOpaqueSRGBPremultipliedLastEmitsRGB24AndMatchesImageIO() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let base = Fixture.card(width: 1024, height: 640)
    let art = Artwork(marks: [
      Mark(kind: .arrow, points: [.init(x: 0.1, y: 0.2), .init(x: 0.8, y: 0.7)]),
      Mark(kind: .rectangle, points: [.init(x: 0.3, y: 0.3), .init(x: 0.6, y: 0.6)]),
      Mark(kind: .text, points: [.init(x: 0.2, y: 0.5)], label: "Lossless ✓"),
    ])
    let img = try art.render(base)

    let fast = try XCTUnwrap(FastPNG.encode(img))
    let ref = try encodeWithImageIO(img)

    let info = pngHeaderInfo(fast)
    XCTAssertEqual(info.width, 1024)
    XCTAssertEqual(info.height, 640)
    XCTAssertEqual(info.colorType, 2, "Opaque image must emit RGB24 (colorType = 2)")
    XCTAssertEqual(info.chunks, ["IHDR", "sRGB", "IDAT", "IEND"])

    // Verify zero diff via CGImageSource, Raster.load, and NSImage
    XCTAssertEqual(
      maxDiff(
        try decodePremultipliedRGBA(fast, colorSpace: srgb),
        try decodePremultipliedRGBA(ref, colorSpace: srgb)),
      0)

    let tmpURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: tmpURL) }
    try fast.write(to: tmpURL)
    let loaded = try Raster.load(tmpURL)
    XCTAssertEqual(loaded.width, 1024)
    XCTAssertEqual(loaded.height, 640)
    XCTAssertEqual(loaded.colorSpace?.name, CGColorSpace.sRGB)
    XCTAssertNotNil(NSImage(data: fast))

    // Deterministic output across repeated invocations
    XCTAssertEqual(fast, try Raster.encode(img))
  }

  func testDisplayP3BGRAPremultipliedFirstPreservesICCPAndMatchesImageIO() throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let img = try makeTestImage(width: 960, height: 600, colorSpace: p3, bitmapInfo: bitmapInfo) { ctx in
      ctx.setFillColor(CGColor(colorSpace: p3, components: [0.95, 0.12, 0.38, 1.0])!)
      ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 600))
      ctx.setFillColor(CGColor(colorSpace: p3, components: [0.05, 0.92, 0.45, 1.0])!)
      ctx.fill(CGRect(x: 100, y: 80, width: 760, height: 440))
    }

    let fast = try XCTUnwrap(FastPNG.encode(img))
    let ref = try encodeWithImageIO(img)

    let info = pngHeaderInfo(fast)
    XCTAssertEqual(info.colorType, 2)
    XCTAssertEqual(info.chunks, ["IHDR", "iCCP", "IDAT", "IEND"])

    XCTAssertEqual(
      maxDiff(
        try decodePremultipliedRGBA(fast, colorSpace: p3),
        try decodePremultipliedRGBA(ref, colorSpace: p3)),
      0)

    let src = try XCTUnwrap(CGImageSourceCreateWithData(fast as CFData, nil))
    let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    XCTAssertEqual(decoded.colorSpace?.name, CGColorSpace.displayP3)
  }

  func testWindowCaptureWithFullAlphaRangeAndDropShadowExactZeroDiff() throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let w = 768
    let h = 512
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: p3, bitmapInfo: bitmapInfo.rawValue))
    ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))

    // Draw rounded window with real drop shadow
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -14), blur: 28,
      color: CGColor(colorSpace: p3, components: [0, 0, 0, 0.55])!)
    let rounded = CGPath(
      roundedRect: CGRect(x: 80, y: 80, width: w - 160, height: h - 160),
      cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.addPath(rounded)
    ctx.setFillColor(CGColor(colorSpace: p3, components: [0.96, 0.97, 0.99, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Also stamp exhaustive (alpha, channel) premultiplied pairs: alpha in {0, 1, 2, ..., 255}
    let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    let bpr = ctx.bytesPerRow
    for a in 0..<256 {
      for c in 0..<256 {
        let o = a * bpr + c * 4
        let v = UInt8(min(c, a))
        // BGRA premultiplied
        ptr[o] = v
        ptr[o + 1] = UInt8(min((c * 3) % 256, a))
        ptr[o + 2] = UInt8(min(255 - c, a))
        ptr[o + 3] = UInt8(a)
      }
    }

    let img = try XCTUnwrap(ctx.makeImage())
    let fast = try XCTUnwrap(FastPNG.encode(img))
    let ref = try encodeWithImageIO(img)

    let info = pngHeaderInfo(fast)
    XCTAssertEqual(info.colorType, 6, "Image with alpha < 255 must emit RGBA32 (colorType = 6)")
    XCTAssertEqual(info.chunks, ["IHDR", "iCCP", "IDAT", "IEND"])

    // Verify both premultiplied roundtrip AND raw straight RGBA match ImageIO with maxDiff == 0
    XCTAssertEqual(
      maxDiff(
        try decodePremultipliedRGBA(fast, colorSpace: p3),
        try decodePremultipliedRGBA(ref, colorSpace: p3)),
      0)

    let fastSrc = try XCTUnwrap(CGImageSourceCreateWithData(fast as CFData, nil))
    let refSrc = try XCTUnwrap(CGImageSourceCreateWithData(ref as CFData, nil))
    let fastDec = try XCTUnwrap(CGImageSourceCreateImageAtIndex(fastSrc, 0, nil))
    let refDec = try XCTUnwrap(CGImageSourceCreateImageAtIndex(refSrc, 0, nil))
    let fastRaw = [UInt8](try XCTUnwrap(fastDec.dataProvider?.data) as Data)
    let refRaw = [UInt8](try XCTUnwrap(refDec.dataProvider?.data) as Data)
    XCTAssertEqual(maxDiff(fastRaw, refRaw), 0, "Straight unpremultiplied RGBA must match ImageIO identically")
  }

  func testAll32BitPixelLayoutsMatchImageIO() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let w = 520
    let h = 520 // 270,400 px >= 262,144

    // Build all 12 supported 32bpp layouts (6 big/default + 6 little) via raw CGDataProvider
    let layouts: [(String, CGBitmapInfo, Bool)] = [
      ("RGBA premult default", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), true),
      ("RGBA straight default", CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), false),
      ("RGBX skipLast default", CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), false),
      ("ARGB premult big", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), true),
      ("ARGB straight big", CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), false),
      ("XRGB skipFirst big", CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), false),
      ("BGRA premult little", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), true),
      ("BGRA straight little", CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), false),
      ("BGRX skipFirst little", CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), false),
      ("ABGR premult little", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), true),
      ("ABGR straight little", CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), false),
      ("XBGR skipLast little", CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), false),
    ]

    for (label, bitmapInfo, isPremult) in layouts {
      let bpr = w * 4 + 16 // non-trivial row padding
      var raw = Data(count: h * bpr)
      raw.withUnsafeMutableBytes { buf in
        let p = buf.bindMemory(to: UInt8.self).baseAddress!
        for y in 0..<h {
          for x in 0..<w {
            let a: UInt8 = (x < 64 && y < 64) ? UInt8((x * 4) & 0xFF) : 255
            let rawR = UInt8((x * 3 + y) & 0xFF)
            let rawG = UInt8((y * 5 + 37) & 0xFF)
            let rawB = UInt8(((x ^ y) * 7) & 0xFF)
            let c0 = isPremult ? UInt8((Int(rawR) * Int(a) + 127) / 255) : rawR
            let c1 = isPremult ? UInt8((Int(rawG) * Int(a) + 127) / 255) : rawG
            let c2 = isPremult ? UInt8((Int(rawB) * Int(a) + 127) / 255) : rawB
            let o = y * bpr + x * 4
            let alphaInfo = CGImageAlphaInfo(rawValue: bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue)!
            let isLittle = bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little
            let alphaFirstInMemory =
              (!isLittle && (alphaInfo == .premultipliedFirst || alphaInfo == .first || alphaInfo == .noneSkipFirst))
              || (isLittle && (alphaInfo == .premultipliedLast || alphaInfo == .last || alphaInfo == .noneSkipLast))
            if alphaFirstInMemory {
              p[o] = a; p[o + 1] = c0; p[o + 2] = c1; p[o + 3] = c2
            } else {
              p[o] = c0; p[o + 1] = c1; p[o + 2] = c2; p[o + 3] = a
            }
          }
        }
      }

      let provider = try XCTUnwrap(CGDataProvider(data: raw as CFData))
      let img = try XCTUnwrap(
        CGImage(
          width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
          bytesPerRow: bpr, space: srgb, bitmapInfo: bitmapInfo,
          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))

      let fast = try XCTUnwrap(FastPNG.encode(img), "Layout \(label) should use fast path")
      let ref = try encodeWithImageIO(img)
      let diff = maxDiff(
        try decodePremultipliedRGBA(fast, colorSpace: srgb),
        try decodePremultipliedRGBA(ref, colorSpace: srgb))
      XCTAssertEqual(diff, 0, "Layout \(label) had maxDiff=\(diff)")
    }
  }

  func testCroppedImageFromNonZeroOriginWithStrideGreaterThanWidth() throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let full = try makeTestImage(width: 1600, height: 1200, colorSpace: p3, bitmapInfo: bitmapInfo) { ctx in
      for y in stride(from: 0, to: 1200, by: 40) {
        for x in stride(from: 0, to: 1600, by: 40) {
          ctx.setFillColor(
            CGColor(
              colorSpace: p3,
              components: [CGFloat(x) / 1600, CGFloat(y) / 1200, 0.4, 1.0])!)
          ctx.fill(CGRect(x: x, y: y, width: 40, height: 40))
        }
      }
    }

    // Crop from odd non-zero (x, y) origin so dataProvider is unaligned and bytesPerRow > width * 4
    let cropped = try XCTUnwrap(full.cropping(to: CGRect(x: 137, y: 211, width: 703, height: 509)))
    XCTAssertGreaterThan(cropped.bytesPerRow, cropped.width * 4)

    let fast = try XCTUnwrap(FastPNG.encode(cropped))
    let ref = try encodeWithImageIO(cropped)

    let info = pngHeaderInfo(fast)
    XCTAssertEqual(info.width, 703)
    XCTAssertEqual(info.height, 509)
    XCTAssertEqual(info.colorType, 2)
    XCTAssertEqual(
      maxDiff(
        try decodePremultipliedRGBA(fast, colorSpace: p3),
        try decodePremultipliedRGBA(ref, colorSpace: p3)),
      0)
  }

  func testOpacityScanDetectsSingleTransparentPixelAtEveryEdgeAndOddWidth() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    // Odd width (519 = 64*8 + 7) exercises unrolled 8-px, 2-px pair, and 1-px tail loops!
    let w = 519
    let h = 512
    let positions = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w - 2, h / 2)]

    for (tx, ty) in positions {
      let ctx = try XCTUnwrap(
        CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let p = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
      for i in stride(from: 0, to: w * h * 4, by: 4) {
        p[i] = 100; p[i + 1] = 150; p[i + 2] = 200; p[i + 3] = 255
      }
      // Stamp single pixel with alpha = 254
      let o = (ty * w + tx) * 4
      p[o] = 100; p[o + 1] = 150; p[o + 2] = 200; p[o + 3] = 254

      let img = try XCTUnwrap(ctx.makeImage())
      let fast = try XCTUnwrap(FastPNG.encode(img))
      let info = pngHeaderInfo(fast)
      XCTAssertEqual(info.colorType, 6, "Failed to detect alpha=254 at (\(tx), \(ty))")

      let ref = try encodeWithImageIO(img)
      XCTAssertEqual(
        maxDiff(
          try decodePremultipliedRGBA(fast, colorSpace: srgb),
          try decodePremultipliedRGBA(ref, colorSpace: srgb)),
        0)
    }
  }

  func test36MPScrollingImageAndStripConcurrencyVariants() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let w = 1800
    let h = 20000 // 36 MP!
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for band in stride(from: 0, to: h, by: 250) {
      let t = CGFloat(band) / CGFloat(h)
      ctx.setFillColor(red: 0.15 + 0.7 * t, green: 0.35 + 0.4 * (1 - t), blue: 0.65, alpha: 1)
      ctx.fill(CGRect(x: 60, y: band + 20, width: w - 120, height: 180))
    }
    let img = try XCTUnwrap(ctx.makeImage())

    // Encode with 12 strips (default) and 4 strips (constrained core simulation)
    let fast12 = try XCTUnwrap(FastPNG.encode(img, maxStrips: 12))
    let fast4 = try XCTUnwrap(FastPNG.encode(img, maxStrips: 4))
    let info12 = pngHeaderInfo(fast12)
    let info4 = pngHeaderInfo(fast4)
    XCTAssertEqual(info12.width, w)
    XCTAssertEqual(info12.height, h)
    XCTAssertEqual(info12.colorType, 2)
    XCTAssertEqual(info4.colorType, 2)

    let src12 = try XCTUnwrap(CGImageSourceCreateWithData(fast12 as CFData, nil))
    let dec12 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src12, 0, nil))
    XCTAssertEqual(dec12.width, w)
    XCTAssertEqual(dec12.height, h)

    XCTAssertEqual(
      maxDiff(
        try decodePremultipliedRGBA(fast12, colorSpace: srgb),
        try decodePremultipliedRGBA(fast4, colorSpace: srgb)),
      0)
  }

  func testExtremeAspectRatiosNarrowAndShort() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    for (w, h) in [(32_768, 8), (8, 32_768), (4096, 64), (64, 4096), (512, 512)] {
      let img = try makeTestImage(
        width: w, height: h, colorSpace: srgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      ) { ctx in
        ctx.setFillColor(red: 0.25, green: 0.6, blue: 0.85, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
      }
      let fast = try XCTUnwrap(FastPNG.encode(img), "(\(w)x\(h)) should use fast path")
      let ref = try encodeWithImageIO(img)
      XCTAssertEqual(
        maxDiff(
          try decodePremultipliedRGBA(fast, colorSpace: srgb),
          try decodePremultipliedRGBA(ref, colorSpace: srgb)),
        0, "Mismatch on \(w)x\(h)")
    }
  }

  // MARK: - Fallback & Safety Tests

  func testFallbacksForTiny16BitGrayscaleCMYKFloatAndJPEG() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))

    // 1. Tiny thumbnail (160x100 < 262,144) -> FastPNG returns nil, Raster.encode succeeds via ImageIO
    let tiny = Fixture.card(width: 160, height: 100)
    XCTAssertNil(FastPNG.encode(tiny))
    let tinyPNG = try Raster.encode(tiny)
    let tinyInfo = pngHeaderInfo(tinyPNG)
    XCTAssertEqual(tinyInfo.width, 160)
    XCTAssertEqual(tinyInfo.height, 100)

    // 2. 16-bit per component RGB image -> FastPNG returns nil, Raster.encode succeeds via ImageIO
    let ctx16 = try XCTUnwrap(
      CGContext(
        data: nil, width: 600, height: 600, bitsPerComponent: 16, bytesPerRow: 0,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
    ctx16.setFillColor(red: 0.3, green: 0.7, blue: 0.5, alpha: 1)
    ctx16.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
    let img16 = try XCTUnwrap(ctx16.makeImage())
    XCTAssertNil(FastPNG.encode(img16))
    let png16 = try Raster.encode(img16)
    XCTAssertEqual(pngHeaderInfo(png16).width, 600)

    // 3. Grayscale CGImage -> FastPNG returns nil, Raster.encode succeeds via ImageIO
    let gray = CGColorSpaceCreateDeviceGray()
    let ctxGray = try XCTUnwrap(
      CGContext(
        data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
        space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
    ctxGray.setFillColor(gray: 0.5, alpha: 1)
    ctxGray.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
    let imgGray = try XCTUnwrap(ctxGray.makeImage())
    XCTAssertNil(FastPNG.encode(imgGray))
    let pngGray = try Raster.encode(imgGray)
    XCTAssertEqual(pngHeaderInfo(pngGray).width, 600)

    // 4. CMYK CGImage -> FastPNG returns nil, Raster.encode succeeds via ImageIO
    let cmyk = CGColorSpaceCreateDeviceCMYK()
    let ctxCMYK = try XCTUnwrap(
      CGContext(
        data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
        space: cmyk, bitmapInfo: CGImageAlphaInfo.none.rawValue))
    ctxCMYK.setFillColor(cyan: 0.2, magenta: 0.4, yellow: 0.1, black: 0.0, alpha: 1)
    ctxCMYK.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
    let imgCMYK = try XCTUnwrap(ctxCMYK.makeImage())
    XCTAssertNil(FastPNG.encode(imgCMYK))
    let pngCMYK = try Raster.encode(imgCMYK)
    XCTAssertEqual(pngHeaderInfo(pngCMYK).width, 600)

    // 5. 32-bit float HDR RGB image -> FastPNG returns nil, Raster.encode succeeds via ImageIO
    let linearSRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
    let ctxFloat = try XCTUnwrap(
      CGContext(
        data: nil, width: 600, height: 600, bitsPerComponent: 32, bytesPerRow: 0,
        space: linearSRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    ctxFloat.setFillColor(red: 0.5, green: 0.25, blue: 0.75, alpha: 1)
    ctxFloat.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
    let imgFloat = try XCTUnwrap(ctxFloat.makeImage())
    XCTAssertNil(FastPNG.encode(imgFloat))
    let pngFloat = try Raster.encode(imgFloat)
    XCTAssertEqual(pngHeaderInfo(pngFloat).width, 600)

    // 6. JPEG path untouched
    let card = Fixture.card(width: 1024, height: 640)
    let jpeg = try Raster.encode(card, jpeg: 0.9)
    XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
  }

  func testConcurrentBurstEncodingThreadSafetyAndDeterminism() throws {
    let img = Fixture.card(width: 1440, height: 720)
    let expected = try Raster.encode(img)
    let count = 8
    var outputs = [Data?](repeating: nil, count: count)
    let lock = NSLock()
    let group = DispatchGroup()

    for i in 0..<count {
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        let encoded = try? Raster.encode(img)
        lock.lock()
        outputs[i] = encoded
        lock.unlock()
        group.leave()
      }
    }
    group.wait()

    for i in 0..<count {
      XCTAssertEqual(outputs[i], expected, "Concurrent burst output \(i) differed from expected")
    }
  }
}
