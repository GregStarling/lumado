import Accelerate
import ScreenCaptureKit
import SwiftUI

/// Lightweight numeric-only diagnostic log for scrolling alignment (no images or text).
/// Disabled by default (zero syscalls in production). Set `LUMADO_SCROLL_DEBUG=1` to enable
/// asynchronous buffered logging off the main actor.
enum ScrollDiagnostics {
  private static let enabled = ProcessInfo.processInfo.environment["LUMADO_SCROLL_DEBUG"] == "1"
  private static let logURL: URL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Lumado-scroll.log")
  private static let queue = DispatchQueue(label: "app.lumado.scroll.diagnostics", qos: .utility)
  private static var handle: FileHandle?

  static func reset(_ line: @autoclosure () -> String) {
    guard enabled else { return }
    let text = "\(Date().ISO8601Format()) \(line())\n"
    queue.async {
      try? handle?.close()
      handle = nil
      try? FileManager.default.createDirectory(
        at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? text.write(to: logURL, atomically: true, encoding: .utf8)
      if let opened = try? FileHandle(forWritingTo: logURL) {
        _ = try? opened.seekToEnd()
        handle = opened
      }
    }
  }

  static func log(_ line: @autoclosure () -> String) {
    guard enabled else { return }
    let entry = "\(Date().ISO8601Format()) \(line())\n"
    queue.async {
      guard let data = entry.data(using: .utf8) else { return }
      if handle == nil {
        try? FileManager.default.createDirectory(
          at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logURL.path) {
          FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let opened = try? FileHandle(forWritingTo: logURL) {
          _ = try? opened.seekToEnd()
          handle = opened
        }
      }
      if let activeHandle = handle {
        try? activeHandle.write(contentsOf: data)
      } else {
        try? data.write(to: logURL)
      }
    }
  }
}

/// Match at native vertical resolution. Ignore the scrollbar and fixed headers.
/// Equal matches at distinct offsets are unsafe (tables of identical rows).
final class Stripes {
  private enum PixelBacking {
    case cfData(CFData)
    case context(CGContext)
  }

  private struct SoftData {
    // 5 SIMD8<Int16> vectors per row covering the 35 columns (4, 6, ..., 72); lanes 35..39 are 0.
    let vals: [SIMD8<Int16>]
    let dxs: [SIMD8<Int16>]
    let rowDetail: [Int]
  }

  private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  let rows: [UInt8]
  private let rowDetail: [Int]
  private let backing: PixelBacking
  private let pixelBase: UnsafeRawPointer
  let width: Int
  let height: Int
  let bytesPerRow: Int
  let isBGRA: Bool
  let usedZeroCopy: Bool
  private let colorSpace: CGColorSpace
  private let bitmapInfo: CGBitmapInfo
  private let alphaInfo: CGImageAlphaInfo
  private let isSRGB: Bool
  let stride = 80
  private var cachedSoftData: SoftData?

  init(_ image: CGImage) throws {
    let w = image.width
    let h = image.height
    guard w > 0, h > 0 else { throw Problem("Could not verify the overlap.") }
    width = w
    height = h

    let bpr = image.bytesPerRow
    let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
    let alpha = image.alphaInfo
    let isStandardRGBA =
      (byteOrder == [] || byteOrder == .byteOrder32Big)
      && (alpha == .premultipliedLast || alpha == .noneSkipLast)
    let isStandardBGRA =
      byteOrder == .byteOrder32Little
      && (alpha == .premultipliedFirst || alpha == .noneSkipFirst)
    let minRequiredBytes = (h - 1) * bpr + w * 4

    if image.bitsPerComponent == 8,
      image.bitsPerPixel == 32,
      !image.isMask,
      image.decode == nil,
      let space = image.colorSpace,
      space.model == .rgb,
      (isStandardRGBA || isStandardBGRA),
      bpr >= w * 4,
      bpr % 4 == 0,
      let cfData = image.dataProvider?.data,
      CFDataGetLength(cfData) >= minRequiredBytes,
      let rawPtr = CFDataGetBytePtr(cfData),
      (UInt(bitPattern: rawPtr) & 3) == 0
    {
      backing = .cfData(cfData)
      pixelBase = UnsafeRawPointer(rawPtr)
      bytesPerRow = bpr
      isBGRA = isStandardBGRA
      usedZeroCopy = true
      colorSpace = space
      bitmapInfo = image.bitmapInfo
      alphaInfo = alpha
      isSRGB = space.name == CGColorSpace.sRGB
    } else {
      guard
        let rgba = CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: Self.sRGBSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let ctxData = rgba.data
      else { throw Problem("Could not verify the overlap.") }
      rgba.interpolationQuality = .none
      rgba.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      backing = .context(rgba)
      pixelBase = UnsafeRawPointer(ctxData)
      bytesPerRow = rgba.bytesPerRow
      isBGRA = false
      usedZeroCopy = false
      colorSpace = Self.sRGBSpace
      bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      alphaInfo = .premultipliedLast
      isSRGB = true
    }

    // Build 80-column integer Rec.601 luma strip directly from native pixels (4 taps per bin).
    let stripWidth = 80
    var lumaRows = [UInt8](repeating: 0, count: stripWidth * h)
    var tapOffsets = [Int](repeating: 0, count: stripWidth * 4)
    for bin in 0..<stripWidth {
      let base = bin * 4
      for t in 0..<4 {
        let x = ((bin * 8 + t * 2 + 1) * w) / (stripWidth * 8)
        tapOffsets[base + t] = min(x, w - 1) * 4
      }
    }
    let srcBPR = bytesPerRow
    let bgra = isBGRA
    let basePtr = pixelBase
    withExtendedLifetime(backing) {
      lumaRows.withUnsafeMutableBufferPointer { dstBuf in
        tapOffsets.withUnsafeBufferPointer { tapBuf in
          guard let dst = dstBuf.baseAddress, let taps = tapBuf.baseAddress else { return }
          let src = basePtr.assumingMemoryBound(to: UInt8.self)
          if bgra {
            for y in 0..<h {
              let srcRow = src + y * srcBPR
              let dstRow = dst + y * stripWidth
              for bin in 0..<stripWidth {
                let ti = bin * 4
                let o0 = taps[ti]
                let o1 = taps[ti + 1]
                let o2 = taps[ti + 2]
                let o3 = taps[ti + 3]
                let sumB = Int(srcRow[o0]) + Int(srcRow[o1]) + Int(srcRow[o2]) + Int(srcRow[o3])
                let sumG =
                  Int(srcRow[o0 + 1]) + Int(srcRow[o1 + 1]) + Int(srcRow[o2 + 1])
                  + Int(srcRow[o3 + 1])
                let sumR =
                  Int(srcRow[o0 + 2]) + Int(srcRow[o1 + 2]) + Int(srcRow[o2 + 2])
                  + Int(srcRow[o3 + 2])
                dstRow[bin] = UInt8((77 * sumR + 150 * sumG + 29 * sumB + 512) >> 10)
              }
            }
          } else {
            for y in 0..<h {
              let srcRow = src + y * srcBPR
              let dstRow = dst + y * stripWidth
              for bin in 0..<stripWidth {
                let ti = bin * 4
                let o0 = taps[ti]
                let o1 = taps[ti + 1]
                let o2 = taps[ti + 2]
                let o3 = taps[ti + 3]
                let sumR = Int(srcRow[o0]) + Int(srcRow[o1]) + Int(srcRow[o2]) + Int(srcRow[o3])
                let sumG =
                  Int(srcRow[o0 + 1]) + Int(srcRow[o1 + 1]) + Int(srcRow[o2 + 1])
                  + Int(srcRow[o3 + 1])
                let sumB =
                  Int(srcRow[o0 + 2]) + Int(srcRow[o1 + 2]) + Int(srcRow[o2 + 2])
                  + Int(srcRow[o3 + 2])
                dstRow[bin] = UInt8((77 * sumR + 150 * sumG + 29 * sumB + 512) >> 10)
              }
            }
          }
        }
      }
    }
    rows = lumaRows

    // Precompute vertical edge detail per luma row for exact alignment.
    var details = [Int](repeating: 0, count: h)
    rows.withUnsafeBufferPointer { buf in
      guard let base = buf.baseAddress else { return }
      for y in 1..<h {
        let cur = base + y * stripWidth
        let prev = base + (y - 1) * stripWidth
        var edges = 0
        for col in 3..<(stripWidth - 5) {
          edges += abs(Int(cur[col]) - Int(prev[col]))
        }
        details[y] = edges
      }
    }
    rowDetail = details
  }

  private init(
    rows: [UInt8], rowDetail: [Int], backing: PixelBacking, pixelBase: UnsafeRawPointer,
    width: Int, height: Int, bytesPerRow: Int, isBGRA: Bool, usedZeroCopy: Bool,
    colorSpace: CGColorSpace, bitmapInfo: CGBitmapInfo, alphaInfo: CGImageAlphaInfo, isSRGB: Bool
  ) {
    self.rows = rows
    self.rowDetail = rowDetail
    self.backing = backing
    self.pixelBase = pixelBase
    self.width = width
    self.height = height
    self.bytesPerRow = bytesPerRow
    self.isBGRA = isBGRA
    self.usedZeroCopy = usedZeroCopy
    self.colorSpace = colorSpace
    self.bitmapInfo = bitmapInfo
    self.alphaInfo = alphaInfo
    self.isSRGB = isSRGB
  }

  /// Copy `count` rows starting at `localStart` into tightly-packed sRGB premultiplied RGBA8.
  /// - sRGB RGBA8: direct `memcpy` (zero color conversion).
  /// - sRGB BGRA8: hardware SIMD `vImagePermuteChannels_ARGB8888`.
  /// - Display P3 / other color spaces or `noneSkip*` alpha: exact CoreGraphics slice draw
  ///   over ONLY the `count` surviving rows (O(1) per output pixel, bit-exact to CGContext).
  func copyRowsToSRGBRGBA(
    localStart: Int, count: Int, into dst: UnsafeMutableRawPointer, dstRowBytes: Int
  ) {
    guard count > 0, localStart >= 0, localStart + count <= height else { return }
    let rowBytes = width * 4
    let srcPtr = pixelBase.advanced(by: localStart * bytesPerRow)

    withExtendedLifetime(backing) {
      if isSRGB && !isBGRA && alphaInfo == .premultipliedLast {
        if bytesPerRow == dstRowBytes && dstRowBytes == rowBytes {
          memcpy(dst, srcPtr, count * rowBytes)
        } else {
          for row in 0..<count {
            memcpy(
              dst.advanced(by: row * dstRowBytes),
              srcPtr.advanced(by: row * bytesPerRow),
              rowBytes)
          }
        }
        return
      }

      if isSRGB && isBGRA && alphaInfo == .premultipliedFirst {
        var srcBuf = vImage_Buffer(
          data: UnsafeMutableRawPointer(mutating: srcPtr),
          height: vImagePixelCount(count),
          width: vImagePixelCount(width),
          rowBytes: bytesPerRow)
        var dstBuf = vImage_Buffer(
          data: dst,
          height: vImagePixelCount(count),
          width: vImagePixelCount(width),
          rowBytes: dstRowBytes)
        var permuteMap: [UInt8] = [2, 1, 0, 3]
        if vImagePermuteChannels_ARGB8888(
          &srcBuf, &dstBuf, &permuteMap, vImage_Flags(kvImageNoFlags)
        ) == kvImageNoError {
          return
        }
      }

      // Color-managed exact conversion over ONLY the `count` surviving rows.
      let sliceSize = (count - 1) * bytesPerRow + rowBytes
      let retainedSelf = Unmanaged.passRetained(self).toOpaque()
      guard
        let provider = CGDataProvider(
          dataInfo: retainedSelf,
          data: srcPtr,
          size: sliceSize,
          releaseData: { info, _, _ in
            if let info { Unmanaged<Stripes>.fromOpaque(info).release() }
          }),
        let sliceImage = CGImage(
          width: width, height: count, bitsPerComponent: 8, bitsPerPixel: 32,
          bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo,
          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
        let ctx = CGContext(
          data: dst, width: width, height: count, bitsPerComponent: 8, bytesPerRow: dstRowBytes,
          space: Self.sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else {
        Unmanaged<Stripes>.fromOpaque(retainedSelf).release()
        return
      }
      ctx.interpolationQuality = .none
      ctx.draw(sliceImage, in: CGRect(x: 0, y: 0, width: width, height: count))
      ctx.flush()
    }
  }

  /// Convert a BGRA stripe to RGBA only when mixed RGBA/BGRA frames are compared directly.
  private func normalizedRGBA() -> Stripes? {
    guard isBGRA else { return self }
    guard
      let rgba = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: Self.sRGBSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let dstRaw = rgba.data
    else { return nil }
    copyRowsToSRGBRGBA(localStart: 0, count: height, into: dstRaw, dstRowBytes: rgba.bytesPerRow)
    return Stripes(
      rows: rows, rowDetail: rowDetail, backing: .context(rgba),
      pixelBase: UnsafeRawPointer(dstRaw), width: width, height: height,
      bytesPerRow: rgba.bytesPerRow, isBGRA: false, usedZeroCopy: false,
      colorSpace: Self.sRGBSpace,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      alphaInfo: .premultipliedLast, isSRGB: true)
  }

  /// Copy RGBA pixels out for unit-testing pixel parity against CGContext rendering.
  func rgbaPixelsCopy() -> Data {
    var out = Data(count: width * height * 4)
    out.withUnsafeMutableBytes { dstBuf in
      guard let dst = dstBuf.baseAddress else { return }
      copyRowsToSRGBRGBA(localStart: 0, count: height, into: dst, dstRowBytes: width * 4)
    }
    return out
  }

  private func softData() -> SoftData {
    if let cached = cachedSoftData { return cached }
    let chunksPerRow = 5
    var vals = [SIMD8<Int16>](repeating: .zero, count: height * chunksPerRow)
    var dxs = [SIMD8<Int16>](repeating: .zero, count: height * chunksPerRow)
    var details = [Int](repeating: 0, count: height)
    rows.withUnsafeBufferPointer { buf in
      guard let base = buf.baseAddress else { return }
      for y in 0..<height {
        let rowPtr = base + y * stride
        let prevPtr = y > 0 ? base + (y - 1) * stride : rowPtr
        let outBase = y * chunksPerRow
        var det = 0
        for chunk in 0..<chunksPerRow {
          var v = SIMD8<Int16>.zero
          var d = SIMD8<Int16>.zero
          for lane in 0..<8 {
            let col = 4 + (chunk * 8 + lane) * 2
            if col < stride - 6 {
              let cur = Int16(rowPtr[col])
              let left = Int16(rowPtr[col - 1])
              v[lane] = cur
              d[lane] = cur &- left
              if y > 0 {
                det += abs(Int(cur) - Int(prevPtr[col]))
              }
            }
          }
          vals[outBase + chunk] = v
          dxs[outBase + chunk] = d
        }
        details[y] = det
      }
    }
    let data = SoftData(vals: vals, dxs: dxs, rowDetail: details)
    cachedSoftData = data
    return data
  }

  // ScreenCaptureKit hides the system cursor, but a pointer drawn by an app
  // can still cover content. After alignment it can appear in two places.
  // Track compact patches, not an average error that could hide changed
  // digits in a whole column of otherwise identical table rows.
  private struct Patch {
    var left: Int
    var right: Int
    let top: Int
    var bottom: Int

    mutating func include(x: Int, y: Int, side: Int) -> Bool {
      guard y <= bottom + 3,
        y - top < side, max(right, x) - min(left, x) < side
      else { return false }
      left = min(left, x)
      right = max(right, x)
      bottom = y
      return true
    }
  }

  @inline(__always)
  private static func absU16(_ v: SIMD8<Int16>) -> SIMD8<UInt16> {
    let mask = v &>> 15
    return unsafeBitCast((v ^ mask) &- mask, to: SIMD8<UInt16>.self)
  }

  @inline(never)
  private static func computeSoftScores(
    aVals: UnsafePointer<SIMD8<Int16>>,
    aDxs: UnsafePointer<SIMD8<Int16>>,
    aDet: UnsafePointer<Int>,
    bVals: UnsafePointer<SIMD8<Int16>>,
    bDxs: UnsafePointer<SIMD8<Int16>>,
    height: Int,
    trim: Int,
    limit: Int,
    columns: Int
  ) -> [(delta: Int, score: Double)] {
    var scores = [(delta: Int, score: Double)]()
    scores.reserveCapacity(limit + 1)
    for delta in 0...limit {
      let end = height - trim - delta
      guard end > trim + 16 else { continue }
      let step = max(1, (end - trim) / 40)
      var samples = 0
      var detail = 0
      // Max samples <= 79, max |dv| = 255 -> 20,145 <= 65,535; max |de| = 510 -> 40,290 <= 65,535.
      var r0 = SIMD8<UInt16>.zero
      var r1 = SIMD8<UInt16>.zero
      var r2 = SIMD8<UInt16>.zero
      var r3 = SIMD8<UInt16>.zero
      var r4 = SIMD8<UInt16>.zero
      var e0 = SIMD8<UInt16>.zero
      var e1 = SIMD8<UInt16>.zero
      var e2 = SIMD8<UInt16>.zero
      var e3 = SIMD8<UInt16>.zero
      var e4 = SIMD8<UInt16>.zero
      var row = trim
      while row < end {
        let a = (row + delta) * 5
        let b = row * 5
        r0 &+= absU16(aVals[a + 0] &- bVals[b + 0])
        e0 &+= absU16(aDxs[a + 0] &- bDxs[b + 0])
        r1 &+= absU16(aVals[a + 1] &- bVals[b + 1])
        e1 &+= absU16(aDxs[a + 1] &- bDxs[b + 1])
        r2 &+= absU16(aVals[a + 2] &- bVals[b + 2])
        e2 &+= absU16(aDxs[a + 2] &- bDxs[b + 2])
        r3 &+= absU16(aVals[a + 3] &- bVals[b + 3])
        e3 &+= absU16(aDxs[a + 3] &- bDxs[b + 3])
        r4 &+= absU16(aVals[a + 4] &- bVals[b + 4])
        e4 &+= absU16(aDxs[a + 4] &- bDxs[b + 4])
        detail += aDet[row + delta]
        samples += 1
        row += step
      }
      guard samples > 0, detail > samples * columns / 10 else { continue }
      var sumRaw = 0
      var sumEdge = 0
      for lane in 0..<8 {
        sumRaw += Int(r0[lane]) + Int(r1[lane]) + Int(r2[lane]) + Int(r3[lane]) + Int(r4[lane])
        sumEdge += Int(e0[lane]) + Int(e1[lane]) + Int(e2[lane]) + Int(e3[lane]) + Int(e4[lane])
      }
      let denom = Double(samples * columns)
      let score = (Double(sumEdge) + 0.35 * Double(sumRaw)) / denom
      scores.append((delta, score))
    }
    return scores
  }

  @inline(never)
  private static func scanSoftRowSIMD(
    _ lhsBytes: UnsafePointer<UInt8>,
    _ rhsBytes: UnsafePointer<UInt8>,
    width: Int
  ) -> (channelDiff: Int64, edgeDiff: Int64, hasHard: Bool) {
    let rgbMask = SIMD16<UInt8>(
      0xFF, 0xFF, 0xFF, 0,
      0xFF, 0xFF, 0xFF, 0,
      0xFF, 0xFF, 0xFF, 0,
      0xFF, 0xFF, 0xFF, 0
    )
    let maskFF = SIMD4<UInt32>(repeating: 0xFF)
    var maxDiffVec = SIMD16<UInt8>.zero
    var chanAcc = SIMD4<Int32>.zero
    var edgeAcc = SIMD4<Int32>.zero

    var lastL1: Int32 = (Int32(lhsBytes[0]) + Int32(lhsBytes[1]) + Int32(lhsBytes[2])) / 3
    var lastL2: Int32 = (Int32(rhsBytes[0]) + Int32(rhsBytes[1]) + Int32(rhsBytes[2])) / 3

    let vecEnd = width & ~3
    var x = 0
    while x < vecEnd {
      let off = x * 4
      let b1 = UnsafeRawPointer(lhsBytes + off).loadUnaligned(as: SIMD16<UInt8>.self)
      let b2 = UnsafeRawPointer(rhsBytes + off).loadUnaligned(as: SIMD16<UInt8>.self)
      let hi = pointwiseMax(b1, b2)
      let lo = pointwiseMin(b1, b2)
      let rgbDiff = (hi &- lo) & rgbMask
      maxDiffVec = pointwiseMax(maxDiffVec, rgbDiff)

      let diff32 = unsafeBitCast(rgbDiff, to: SIMD4<UInt32>.self)
      chanAcc &+=
        unsafeBitCast(diff32 & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((diff32 &>> 8) & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((diff32 &>> 16) & maskFF, to: SIMD4<Int32>.self)

      let p1 = unsafeBitCast(b1, to: SIMD4<UInt32>.self)
      let p2 = unsafeBitCast(b2, to: SIMD4<UInt32>.self)
      let s1 =
        unsafeBitCast(p1 & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((p1 &>> 8) & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((p1 &>> 16) & maskFF, to: SIMD4<Int32>.self)
      let s2 =
        unsafeBitCast(p2 & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((p2 &>> 8) & maskFF, to: SIMD4<Int32>.self)
        &+ unsafeBitCast((p2 &>> 16) & maskFF, to: SIMD4<Int32>.self)

      // Exact integer division by 3 for 0...765: (s * 21846) >> 16 == s / 3.
      let l1 = (s1 &* 21846) &>> 16
      let l2 = (s2 &* 21846) &>> 16
      let prev1 = SIMD4<Int32>(lastL1, l1[0], l1[1], l1[2])
      let prev2 = SIMD4<Int32>(lastL2, l2[0], l2[1], l2[2])
      let d = (l1 &- prev1) &- (l2 &- prev2)
      let dm = d &>> 31
      edgeAcc &+= (d ^ dm) &- dm
      lastL1 = l1[3]
      lastL2 = l2[3]

      x += 4
    }

    var channelDiff =
      Int64(chanAcc[0]) + Int64(chanAcc[1]) + Int64(chanAcc[2]) + Int64(chanAcc[3])
    var edgeDiff =
      Int64(edgeAcc[0]) + Int64(edgeAcc[1]) + Int64(edgeAcc[2]) + Int64(edgeAcc[3])
    var hasHard = maxDiffVec.max() > 72

    while x < width {
      let off = x * 4
      let r1 = Int32(lhsBytes[off])
      let g1 = Int32(lhsBytes[off + 1])
      let b1 = Int32(lhsBytes[off + 2])
      let r2 = Int32(rhsBytes[off])
      let g2 = Int32(rhsBytes[off + 1])
      let b2 = Int32(rhsBytes[off + 2])
      let l1 = (r1 + g1 + b1) / 3
      let l2 = (r2 + g2 + b2) / 3
      if x > 0 {
        edgeDiff += Int64(abs((l1 - lastL1) - (l2 - lastL2)))
      }
      lastL1 = l1
      lastL2 = l2
      let dr = abs(r1 - r2)
      let dg = abs(g1 - g2)
      let db = abs(b1 - b2)
      channelDiff += Int64(dr + dg + db)
      if max(dr, max(dg, db)) > 72 { hasHard = true }
      x += 1
    }

    return (channelDiff, edgeDiff, hasHard)
  }

  private func seam(_ next: Stripes, shift: Int, trim: Int) -> Int? {
    let a = pixelBase
    let b = next.pixelBase
    // Exclude macOS Retina overlay scrollbars (up to ~24-28pt = 48-56px on 2x displays).
    let width = self.width - min(56, self.width / 16)
    let aBytes = self.bytesPerRow
    let bBytes = next.bytesPerRow
    let band = height - 2 * trim - shift
    let side = min(64, width / 10, height / 10)
    var patches = [Patch]()
    var oldEdges = 0
    var newEdges = 0
    var remainingPixels = width * band / 50
    var remainingRows = band / 4
    return withExtendedLifetime((backing, next.backing)) {
      for y in trim..<(trim + band) {
        let old = a.advanced(by: (y + shift) * aBytes)
        let new = b.advanced(by: y * bBytes)
        if memcmp(old, new, width * 4) == 0 { continue }
        remainingRows -= 1
        guard remainingRows >= 0 else { return nil }
        let lhs = old.assumingMemoryBound(to: UInt32.self)
        let rhs = new.assumingMemoryBound(to: UInt32.self)
        let oldAtNewRow = a.advanced(by: y * aBytes).assumingMemoryBound(to: UInt32.self)
        let newAtOldRow = b.advanced(by: (y + shift) * bBytes).assumingMemoryBound(to: UInt32.self)
        for x in 0..<width where lhs[x] != rhs[x] {
          // Edges that stay at the same screen position across both samples
          // suggest a fixed overlay. Prefer the other frame at those rows.
          if x > 0 && shift != 0 {
            if lhs[x] != lhs[x - 1], lhs[x] == newAtOldRow[x] { oldEdges += 1 }
            if rhs[x] != rhs[x - 1], rhs[x] == oldAtNewRow[x] { newEdges += 1 }
          }
          remainingPixels -= 1
          guard remainingPixels >= 0 else { return nil }
          if !patches.isEmpty, patches[0].include(x: x, y: y, side: side) { continue }
          if patches.count == 2 {
            guard patches[1].include(x: x, y: y, side: side) else { return nil }
          } else {
            patches.append(Patch(left: x, right: x, top: y, bottom: y))
          }
        }
      }
      // Cut wholly before or after the changes. Keep the middle seam when
      // the overlap is exact. Both choices stay inside the verified band.
      let middle = (height - shift + 1) / 2
      guard let first = patches.first else { return middle }
      let before = first.top
      let after = (patches.map { $0.bottom }.max() ?? first.bottom) + 1
      if oldEdges == newEdges { return middle - before < after - middle ? before : after }
      return oldEdges > newEdges ? before : after
    }
  }

  private func quickEdgeProbe(
    _ next: Stripes, shift: Int, trim: Int
  ) -> (meanDiff: Double, meanEdgeDiff: Double, hardRows: Int, sampled: Int)? {
    let width = self.width - min(56, self.width / 16)
    let band = height - 2 * trim - shift
    guard width > 4, band > 16 else { return nil }
    let a = pixelBase
    let b = next.pixelBase
    let aBytes = self.bytesPerRow
    let bBytes = next.bytesPerRow
    let sampleCount = min(24, band)
    var totalChan: Int64 = 0
    var totalEdge: Int64 = 0
    var hardRows = 0
    withExtendedLifetime((backing, next.backing)) {
      for i in 0..<sampleCount {
        let y = trim + (i * band) / sampleCount
        let old = a.advanced(by: (y + shift) * aBytes)
        let new = b.advanced(by: y * bBytes)
        if memcmp(old, new, width * 4) == 0 { continue }
        let res = Self.scanSoftRowSIMD(
          old.assumingMemoryBound(to: UInt8.self),
          new.assumingMemoryBound(to: UInt8.self),
          width: width
        )
        totalChan += res.channelDiff
        totalEdge += res.edgeDiff
        if res.hasHard { hardRows += 1 }
      }
    }
    let meanDiff = Double(totalChan) / Double(width * sampleCount * 3)
    let meanEdgeDiff = Double(totalEdge) / Double((width - 1) * sampleCount)
    return (meanDiff, meanEdgeDiff, hardRows, sampleCount)
  }

  private func softSeam(_ next: Stripes, shift: Int, trim: Int) -> (seam: Int, meanDiff: Double)? {
    let a = pixelBase
    let b = next.pixelBase
    // Exclude macOS Retina overlay scrollbars (standard & hover-expanded up to ~28pt).
    let width = self.width - min(56, self.width / 16)
    let aBytes = self.bytesPerRow
    let bBytes = next.bytesPerRow
    let band = height - 2 * trim - shift
    guard width > 4, band > 16 else { return nil }
    let side = min(64, width / 10, height / 10)
    var totalChannelDiff: Int64 = 0
    var totalEdgeDiff: Int64 = 0
    var hardRows = [Int]()

    return withExtendedLifetime((backing, next.backing)) {
      if band >= 128 && width >= 256 {
        let chunkCount = min(ProcessInfo.processInfo.activeProcessorCount, max(1, band / 64))
        var chunkChan = [Int64](repeating: 0, count: chunkCount)
        var chunkEdge = [Int64](repeating: 0, count: chunkCount)
        var chunkHard = [[Int]](repeating: [], count: chunkCount)
        chunkChan.withUnsafeMutableBufferPointer { chanBuf in
          chunkEdge.withUnsafeMutableBufferPointer { edgeBuf in
            chunkHard.withUnsafeMutableBufferPointer { hardBuf in
              guard let chanPtr = chanBuf.baseAddress,
                let edgePtr = edgeBuf.baseAddress,
                let hardPtr = hardBuf.baseAddress
              else { return }
              DispatchQueue.concurrentPerform(iterations: chunkCount) { c in
                let rowStart = trim + (band * c) / chunkCount
                let rowEnd = trim + (band * (c + 1)) / chunkCount
                var localChan: Int64 = 0
                var localEdge: Int64 = 0
                var localHard = [Int]()
                for y in rowStart..<rowEnd {
                  let old = a.advanced(by: (y + shift) * aBytes)
                  let new = b.advanced(by: y * bBytes)
                  if memcmp(old, new, width * 4) == 0 { continue }
                  let res = Self.scanSoftRowSIMD(
                    old.assumingMemoryBound(to: UInt8.self),
                    new.assumingMemoryBound(to: UInt8.self),
                    width: width
                  )
                  localChan += res.channelDiff
                  localEdge += res.edgeDiff
                  if res.hasHard { localHard.append(y) }
                }
                chanPtr[c] = localChan
                edgePtr[c] = localEdge
                hardPtr[c] = localHard
              }
            }
          }
        }
        for c in 0..<chunkCount {
          totalChannelDiff += chunkChan[c]
          totalEdgeDiff += chunkEdge[c]
          if !chunkHard[c].isEmpty {
            hardRows.append(contentsOf: chunkHard[c])
          }
        }
      } else {
        for y in trim..<(trim + band) {
          let old = a.advanced(by: (y + shift) * aBytes)
          let new = b.advanced(by: y * bBytes)
          if memcmp(old, new, width * 4) == 0 { continue }
          let res = Self.scanSoftRowSIMD(
            old.assumingMemoryBound(to: UInt8.self),
            new.assumingMemoryBound(to: UInt8.self),
            width: width
          )
          totalChannelDiff += res.channelDiff
          totalEdgeDiff += res.edgeDiff
          if res.hasHard { hardRows.append(y) }
        }
      }

      let meanDiff = Double(totalChannelDiff) / Double(width * band * 3)
      let meanEdgeDiff = Double(totalEdgeDiff) / Double((width - 1) * band)
      guard meanDiff <= 14.0, meanEdgeDiff <= 4.0 else {
        ScrollDiagnostics.log(
          String(
            format: "softSeam shift=%d reject=mean meanDiff=%.2f edgeDiff=%.2f", shift, meanDiff,
            meanEdgeDiff))
        return nil
      }

      var patches = [Patch]()
      var oldEdges = 0
      var newEdges = 0
      var remainingHardPixels = width * band / 80
      var remainingHardRows = max(8, band / 6)

      @inline(__always) func maxRGBDiff(_ p1: UInt32, _ p2: UInt32) -> Int {
        let dr = abs(Int(p1 & 0xFF) - Int(p2 & 0xFF))
        let dg = abs(Int((p1 >> 8) & 0xFF) - Int((p2 >> 8) & 0xFF))
        let db = abs(Int((p1 >> 16) & 0xFF) - Int((p2 >> 16) & 0xFF))
        return max(dr, max(dg, db))
      }

      // Run exact scalar neighbor/patch verification ONLY on rows flagged with maxDiff > 72.
      for y in hardRows {
        let lhs = a.advanced(by: (y + shift) * aBytes).assumingMemoryBound(to: UInt32.self)
        let rhs = b.advanced(by: y * bBytes).assumingMemoryBound(to: UInt32.self)
        let rhsUp = y > 0 ? b.advanced(by: (y - 1) * bBytes).assumingMemoryBound(to: UInt32.self) : rhs
        let rhsDown =
          y + 1 < height
          ? b.advanced(by: (y + 1) * bBytes).assumingMemoryBound(to: UInt32.self) : rhs
        let oldAtNewRow = a.advanced(by: y * aBytes).assumingMemoryBound(to: UInt32.self)
        let newAtOldRow = b.advanced(by: (y + shift) * bBytes).assumingMemoryBound(to: UInt32.self)
        var rowHasHard = false
        for x in 0..<width {
          let p1 = lhs[x]
          let p2 = rhs[x]
          guard p1 != p2 else { continue }
          let maxDiff = maxRGBDiff(p1, p2)
          guard maxDiff > 72 else { continue }
          // Tolerate 1px subpixel text anti-aliasing jitter on fractional Retina scrolls,
          // while solid mismatched characters/bars/overlays remain > 72 across all neighbors.
          var neighborMin = maxDiff
          if x > 0 { neighborMin = min(neighborMin, maxRGBDiff(p1, rhs[x - 1])) }
          if x + 1 < width { neighborMin = min(neighborMin, maxRGBDiff(p1, rhs[x + 1])) }
          neighborMin = min(neighborMin, maxRGBDiff(p1, rhsUp[x]))
          neighborMin = min(neighborMin, maxRGBDiff(p1, rhsDown[x]))
          guard neighborMin > 72 else { continue }
          if !rowHasHard {
            rowHasHard = true
            remainingHardRows -= 1
            guard remainingHardRows >= 0 else {
              ScrollDiagnostics.log("softSeam shift=\(shift) reject=hardRows y=\(y)")
              return nil
            }
          }
          if x > 0 && shift != 0 {
            if lhs[x] != lhs[x - 1], lhs[x] == newAtOldRow[x] { oldEdges += 1 }
            if rhs[x] != rhs[x - 1], rhs[x] == oldAtNewRow[x] { newEdges += 1 }
          }
          remainingHardPixels -= 1
          guard remainingHardPixels >= 0 else {
            ScrollDiagnostics.log("softSeam shift=\(shift) reject=hardPixels y=\(y)")
            return nil
          }
          if !patches.isEmpty, patches[0].include(x: x, y: y, side: side) { continue }
          if patches.count == 2 {
            guard patches[1].include(x: x, y: y, side: side) else {
              ScrollDiagnostics.log("softSeam shift=\(shift) reject=patches>2 x=\(x) y=\(y)")
              return nil
            }
          } else {
            patches.append(Patch(left: x, right: x, top: y, bottom: y))
          }
        }
      }

      let middle = (height - shift + 1) / 2
      guard let first = patches.first else { return (middle, meanEdgeDiff) }
      let before = first.top
      let after = (patches.map { $0.bottom }.max() ?? first.bottom) + 1
      let cut: Int
      if oldEdges == newEdges {
        cut = middle - before < after - middle ? before : after
      } else {
        cut = oldEdges > newEdges ? before : after
      }
      return (cut, meanEdgeDiff)
    }
  }

  private func softAlignment(to next: Stripes, trim: Int, limit: Int) -> (shift: Int, seam: Int)? {
    let columns = (stride - 10) / 2
    let aSoft = softData()
    let bSoft = next.softData()
    var scores = aSoft.vals.withUnsafeBufferPointer { aValsBuf in
      aSoft.dxs.withUnsafeBufferPointer { aDxsBuf in
        aSoft.rowDetail.withUnsafeBufferPointer { aDetBuf in
          bSoft.vals.withUnsafeBufferPointer { bValsBuf in
            bSoft.dxs.withUnsafeBufferPointer { bDxsBuf -> [(delta: Int, score: Double)] in
              guard let aVals = aValsBuf.baseAddress,
                let aDxs = aDxsBuf.baseAddress,
                let aDet = aDetBuf.baseAddress,
                let bVals = bValsBuf.baseAddress,
                let bDxs = bDxsBuf.baseAddress
              else { return [] }
              return Self.computeSoftScores(
                aVals: aVals, aDxs: aDxs, aDet: aDet, bVals: bVals, bDxs: bDxs,
                height: height, trim: trim, limit: limit, columns: columns)
            }
          }
        }
      }
    }
    guard !scores.isEmpty else {
      ScrollDiagnostics.log("softAlign reject=noDetail")
      return nil
    }
    // Collect up to 6 best non-adjacent candidate offsets (separated by >6px)
    // and verify them at full native pixel resolution with softSeam.
    // This prevents blurry 80-column thumbnails from falsely rejecting chat
    // threads with similar bubble shapes while still catching repeated content.
    scores.sort { $0.score < $1.score }
    var peaks = [(delta: Int, score: Double)]()
    let bestScore = scores[0].score
    guard bestScore <= 8.0 else {
      ScrollDiagnostics.log(
        String(
          format: "softAlign reject=bestScore bestDelta=%d bestScore=%.2f", scores[0].delta,
          bestScore))
      return nil
    }
    let cutoff = min(10.0, max(bestScore * 2.8, bestScore + 4.0))
    for entry in scores where entry.score <= cutoff {
      if peaks.allSatisfy({ abs($0.delta - entry.delta) > 6 }) {
        peaks.append(entry)
        if peaks.count >= 6 { break }
      }
    }

    var uniqueMatch: (shift: Int, seam: Int, meanDiff: Double)?
    for peak in peaks {
      var bestForPeak: (shift: Int, seam: Int, meanDiff: Double)?
      let lo = peak.delta == 0 ? 0 : max(1, peak.delta - 1)
      let hi = peak.delta == 0 ? 0 : min(limit, peak.delta + 1)
      if lo == hi {
        if let result = softSeam(next, shift: lo, trim: trim) {
          bestForPeak = (lo, result.seam, result.meanDiff)
        }
      } else {
        var probed = [(candidate: Int, edge: Double, mean: Double, hardRows: Int, sampled: Int)]()
        probed.reserveCapacity(hi - lo + 1)
        for candidate in lo...hi {
          if let p = quickEdgeProbe(next, shift: candidate, trim: trim) {
            probed.append((candidate, p.meanEdgeDiff, p.meanDiff, p.hardRows, p.sampled))
          }
        }
        probed.sort { $0.edge < $1.edge }
        for (idx, item) in probed.enumerated() {
          if let best = bestForPeak {
            let topEdge = probed[0].edge
            if item.edge > topEdge * 2.0 + 0.4
              || (best.meanDiff < 0.05 && item.edge > 0.35)
            {
              continue
            }
          } else if idx > 0 {
            if item.sampled >= 16 && (item.hardRows * 3 >= item.sampled * 2 || item.edge > 12.0) {
              continue
            }
          }
          if bestForPeak == nil && idx == 0 && peak.delta != peaks[0].delta
            && item.sampled >= 16 && item.hardRows * 3 >= item.sampled * 2 && item.edge > 10.0
          {
            break
          }
          if let result = softSeam(next, shift: item.candidate, trim: trim) {
            if bestForPeak == nil || result.meanDiff < bestForPeak!.meanDiff {
              bestForPeak = (item.candidate, result.seam, result.meanDiff)
            }
          }
        }
      }
      if let found = bestForPeak {
        if uniqueMatch != nil {
          // Two distinct non-adjacent offsets verified cleanly => ambiguous periodic content.
          ScrollDiagnostics.log(
            "softAlign reject=ambiguous first=\(uniqueMatch!.shift) second=\(found.shift)")
          return nil
        }
        uniqueMatch = found
      }
    }
    guard let verified = uniqueMatch else {
      ScrollDiagnostics.log(
        String(
          format: "softAlign reject=noSeam bestDelta=%d bestScore=%.2f peaks=%d", scores[0].delta,
          bestScore, peaks.count))
      return nil
    }
    return (verified.shift, verified.shift == 0 ? 0 : verified.seam)
  }

  func alignment(to next: Stripes) -> (shift: Int, seam: Int)? {
    if isBGRA != next.isBGRA {
      guard let a = isBGRA ? normalizedRGBA() : self,
        let b = next.isBGRA ? next.normalizedRGBA() : next
      else { return nil }
      return a.alignment(to: b)
    }
    let trim = height / 10
    let limit = height * 3 / 5
    let columns = stride - 8
    var match: (shift: Int, seam: Int)?
    if seam(next, shift: 0, trim: 0) != nil { return (0, 0) }
    // A pointer can spoil several samples. Require matching detail in
    // unaffected rows, then verify every native row in the common band.
    var ambiguous = false
    rows.withUnsafeBufferPointer { lhsBuf in
      next.rows.withUnsafeBufferPointer { rhsBuf in
        rowDetail.withUnsafeBufferPointer { detBuf in
          guard let aBase = lhsBuf.baseAddress,
            let bBase = rhsBuf.baseAddress,
            let detailBase = detBuf.baseAddress
          else { return }
          for delta in 1...limit {
            let end = height - trim - delta
            let step = max(1, (end - trim) / 88)
            let samples = (end - trim + step - 1) / step
            var remaining = (samples + 3) / 4
            var detail = 0
            var row = trim
            while row < end && remaining >= 0 {
              let a = (row + delta) * stride
              let b = row * stride
              if memcmp(aBase + a + 3, bBase + b + 3, columns) != 0 {
                remaining -= 1
              } else {
                detail += detailBase[row + delta]
              }
              row += step
            }
            guard remaining >= 0, detail > samples * columns / 10,
              let cut = seam(next, shift: delta, trim: trim)
            else { continue }
            if match != nil {
              ambiguous = true
              return
            }
            match = (delta, cut)
          }
        }
      }
    }
    if ambiguous { return nil }
    if let match { return match }
    return softAlignment(to: next, trim: trim, limit: limit)
  }
}

struct ScrollJoin {
  enum Change: Equatable {
    case appended(Int)
    case unchanged, unmatched, full
  }

  private struct Segment {
    let top: Int
    var rowCount: Int
    var pixels: Data
  }

  private let firstFrame: CGImage
  private var last: Stripes
  private var lastOffset = 0
  private var pendingTop = 0
  private var segments: [Segment] = []
  let width: Int
  let frameHeight: Int
  private(set) var height: Int
  let limit: Int
  private(set) var count = 1

  private static func makeOwnedCGImage(
    width: Int, height: Int, rowBytes: Int, fill: (UnsafeMutableRawPointer) -> Void
  ) -> CGImage? {
    let totalBytes = height * rowBytes
    let dst = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: 4096)
    fill(dst)
    guard
      let provider = CGDataProvider(
        dataInfo: nil, data: dst, size: totalBytes,
        releaseData: { _, ptr, _ in ptr.deallocate() })
    else {
      dst.deallocate()
      return nil
    }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  var output: CGImage {
    guard count > 1 else { return firstFrame }
    let rowBytes = width * 4
    return Self.makeOwnedCGImage(width: width, height: height, rowBytes: rowBytes) { dst in
      for seg in segments {
        let byteCount = seg.rowCount * rowBytes
        seg.pixels.withUnsafeBytes { srcRaw in
          guard let src = srcRaw.baseAddress else { return }
          memcpy(dst.advanced(by: seg.top * rowBytes), src, byteCount)
        }
      }
      let localStart = pendingTop - lastOffset
      let trailingRows = (lastOffset + frameHeight) - pendingTop
      if trailingRows > 0 {
        last.copyRowsToSRGBRGBA(
          localStart: localStart, count: trailingRows,
          into: dst.advanced(by: pendingTop * rowBytes), dstRowBytes: rowBytes)
      }
    } ?? firstFrame
  }

  /// Consumes and frees segment buffers incrementally while assembling the final CGImage,
  /// avoiding a 2× peak memory spike on large captures (e.g. 24,000px).
  mutating func takeOutput() -> CGImage {
    guard count > 1 else { return firstFrame }
    let rowBytes = width * 4
    let currentHeight = height
    let currentLast = last
    let currentPendingTop = pendingTop
    let currentLastOffset = lastOffset
    let currentFrameHeight = frameHeight
    return Self.makeOwnedCGImage(width: width, height: currentHeight, rowBytes: rowBytes) { dst in
      for i in segments.indices {
        let byteCount = segments[i].rowCount * rowBytes
        let top = segments[i].top
        segments[i].pixels.withUnsafeBytes { srcRaw in
          guard let src = srcRaw.baseAddress else { return }
          memcpy(dst.advanced(by: top * rowBytes), src, byteCount)
        }
        // Release each segment's backing store as soon as its rows are copied so
        // demand-paged writes into `dst` replace freed segment pages 1:1.
        segments[i].pixels = Data()
      }
      segments.removeAll(keepingCapacity: false)
      let localStart = currentPendingTop - currentLastOffset
      let trailingRows = (currentLastOffset + currentFrameHeight) - currentPendingTop
      if trailingRows > 0 {
        currentLast.copyRowsToSRGBRGBA(
          localStart: localStart, count: trailingRows,
          into: dst.advanced(by: currentPendingTop * rowBytes), dstRowBytes: rowBytes)
      }
    } ?? firstFrame
  }

  init(_ frame: CGImage, pixelBudget: Int = 36_000_000) throws {
    limit = min(24000, pixelBudget / frame.width)
    guard frame.width >= 96, frame.height >= 120, frame.height < limit else {
      throw Problem("Select a scrolling area at least 96 × 120 pixels and under 36 megapixels.")
    }
    firstFrame = frame
    width = frame.width
    frameHeight = frame.height
    height = frame.height
    last = try Stripes(frame)
  }

  mutating func append(_ frame: CGImage) throws -> Change {
    guard width == frame.width, frameHeight == frame.height else { return .unmatched }
    let next = try Stripes(frame)
    guard let (shift, cut) = last.alignment(to: next) else { return .unmatched }
    guard shift > 0 else { return .unchanged }
    let newHeight = height + shift
    guard newHeight <= limit else { return .full }

    let newOffset = lastOffset + shift
    let newTop = newOffset + cut
    let rowBytes = width * 4

    // Finalize surviving rows from `last` into an O(1) disjoint strip before advancing.
    let survivingEnd = min(lastOffset + frameHeight, newTop)
    if survivingEnd > pendingTop {
      let localStart = pendingTop - lastOffset
      let rows = survivingEnd - pendingTop
      var pixels = Data(count: rows * rowBytes)
      pixels.withUnsafeMutableBytes { dstRaw in
        guard let dst = dstRaw.baseAddress else { return }
        last.copyRowsToSRGBRGBA(
          localStart: localStart, count: rows, into: dst, dstRowBytes: rowBytes)
      }
      segments.append(Segment(top: pendingTop, rowCount: rows, pixels: pixels))
    } else if newTop < pendingTop {
      while let tail = segments.last {
        if tail.top >= newTop {
          segments.removeLast()
        } else if tail.top + tail.rowCount > newTop {
          let keep = newTop - tail.top
          segments[segments.count - 1].rowCount = keep
          segments[segments.count - 1].pixels = Data(tail.pixels.prefix(keep * rowBytes))
          break
        } else {
          break
        }
      }
    }

    last = next
    lastOffset = newOffset
    pendingTop = newTop
    height = newHeight
    count += 1
    return .appended(shift)
  }

  /// Renders only the bottom ~1.14×-width window into a compact copied thumbnail (<= maxWidth),
  /// avoiding full-canvas assembly and preventing any reference pin to a large backing image.
  func bottomStrip(aspectRatio: CGFloat = 84.0 / 96.0, maxWidth: Int = 240) -> CGImage {
    if count == 1 {
      return ScrollSession.previewStrip(
        from: firstFrame, aspectRatio: aspectRatio, maxWidth: maxWidth)
    }
    let stripHeight = min(height, max(1, Int((CGFloat(width) / aspectRatio).rounded())))
    let startRow = height - stripHeight
    let rowBytes = width * 4
    guard
      let strip = Self.makeOwnedCGImage(
        width: width, height: stripHeight, rowBytes: rowBytes,
        fill: { dst in
          for seg in segments {
            let segEnd = seg.top + seg.rowCount
            guard segEnd > startRow else { continue }
            let copyStart = max(seg.top, startRow)
            let copyEnd = min(segEnd, height)
            let rows = copyEnd - copyStart
            guard rows > 0 else { continue }
            let srcRow = copyStart - seg.top
            let dstRow = copyStart - startRow
            seg.pixels.withUnsafeBytes { srcRaw in
              guard let src = srcRaw.baseAddress else { return }
              memcpy(
                dst.advanced(by: dstRow * rowBytes),
                src.advanced(by: srcRow * rowBytes),
                rows * rowBytes)
            }
          }
          let lastEnd = lastOffset + frameHeight
          let copyStart = max(pendingTop, startRow)
          let rows = lastEnd - copyStart
          if rows > 0 {
            let srcRow = copyStart - lastOffset
            let dstRow = copyStart - startRow
            last.copyRowsToSRGBRGBA(
              localStart: srcRow, count: rows,
              into: dst.advanced(by: dstRow * rowBytes), dstRowBytes: rowBytes)
          }
        })
    else {
      return firstFrame
    }
    return ScrollSession.scalePreviewThumbnail(strip, maxWidth: maxWidth)
  }
}

private final class ScrollJoinWorker: @unchecked Sendable {
  struct Outcome: @unchecked Sendable {
    let change: ScrollJoin.Change
    let height: Int
    let count: Int
    let rebaselined: Bool
    let liveStrip: CGImage?
  }

  private let lock = NSLock()
  private var join: ScrollJoin
  private let queue = DispatchQueue(label: "app.lumado.scroll.join", qos: .userInitiated)

  init(join: ScrollJoin) {
    self.join = join
  }

  func step(_ frame: CGImage, allowRebaseline: Bool) throws -> Outcome {
    try lock.withLock {
      var change = try join.append(frame)
      var rebaselined = false
      if change == .unmatched, allowRebaseline, join.count == 1,
        let refreshed = try? ScrollJoin(frame)
      {
        ScrollDiagnostics.log("rebaseline first live active frame \(frame.width)x\(frame.height)")
        join = refreshed
        change = .unchanged
        rebaselined = true
      }
      let strip: CGImage?
      if rebaselined {
        strip = join.bottomStrip()
      } else if case .appended = change {
        strip = join.bottomStrip()
      } else {
        strip = nil
      }
      return Outcome(
        change: change, height: join.height, count: join.count,
        rebaselined: rebaselined, liveStrip: strip)
    }
  }

  func stepAsync(_ frame: CGImage, allowRebaseline: Bool) async throws -> Outcome {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          let outcome = try self.step(frame, allowRebaseline: allowRebaseline)
          continuation.resume(returning: outcome)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  func renderOutput() -> CGImage {
    lock.withLock { join.output }
  }

  func takeOutput() -> CGImage {
    lock.withLock { join.takeOutput() }
  }

  func initialLiveStrip() -> CGImage {
    lock.withLock { join.bottomStrip() }
  }
}

@MainActor final class ScrollSession: ObservableObject {
  private let worker: ScrollJoinWorker
  private var task: Task<Void, Never>?
  private var panel: NSPanel?
  private var regionOverlay: NSPanel?
  private var escape: ScrollEscape?
  private var driver: ScrollDriver?
  private var waitingForMotion = false
  private var madeProgress = false
  private var stationaryReads = 0
  private var syncedInitialFrame = false
  private var active = true
  @Published private(set) var automatic = false
  @Published private(set) var needsAccessibility = false
  var canAutoScroll: Bool { active && driver != nil && !warning && !finishing }
  @Published private(set) var finishing = false
  @Published var status = "Scroll down slowly, half a page at a time."
  @Published var height: Int
  var preview: CGImage { worker.renderOutput() }
  @Published private(set) var liveStrip: CGImage
  @Published private(set) var sectionCount = 1
  @Published private(set) var scrollPulse = 0
  @Published var warning = false
  private let complete: (CGImage?) -> Void

  nonisolated static func scalePreviewThumbnail(_ strip: CGImage, maxWidth: Int = 240) -> CGImage {
    let targetWidth = min(strip.width, max(1, maxWidth))
    let targetHeight = max(
      1, Int((CGFloat(strip.height) * CGFloat(targetWidth) / CGFloat(strip.width)).rounded()))
    guard
      let ctx = CGContext(
        data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8,
        bytesPerRow: targetWidth * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return strip }
    ctx.interpolationQuality = .medium
    ctx.draw(strip, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    return ctx.makeImage() ?? strip
  }

  nonisolated static func previewStrip(
    from image: CGImage, aspectRatio: CGFloat = 84.0 / 96.0, maxWidth: Int = 240
  ) -> CGImage {
    let targetHeight = max(1, Int((CGFloat(image.width) / aspectRatio).rounded()))
    let cropped: CGImage
    if image.height > targetHeight {
      let crop = CGRect(
        x: 0, y: image.height - targetHeight, width: image.width, height: targetHeight)
      cropped = image.croppedDetached(to: crop) ?? image
    } else {
      cropped = image
    }
    return scalePreviewThumbnail(cropped, maxWidth: maxWidth)
  }

  static func overlayFrame(selection: CGRect, screen: CGRect, outset: CGFloat = 6) -> CGRect {
    CGRect(
      x: screen.minX + selection.minX * screen.width,
      y: screen.minY + selection.minY * screen.height,
      width: selection.width * screen.width,
      height: selection.height * screen.height
    ).insetBy(dx: -outset, dy: -outset)
  }

  init(first: CGImage, complete: @escaping (CGImage?) -> Void) throws {
    let join = try ScrollJoin(first)
    worker = ScrollJoinWorker(join: join)
    height = first.height
    liveStrip = worker.initialLiveStrip()
    self.complete = complete
    ScrollDiagnostics.reset("session start first=\(first.width)x\(first.height)")
  }
  func show(
    on screen: NSScreen, region: Region, driver: ScrollDriver?,
    read: @escaping () async throws -> CGImage
  ) {
    let frameRect = Self.overlayFrame(selection: region.rect, screen: screen.frame)
    let framePanel = NSPanel(
      contentRect: frameRect, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    framePanel.isOpaque = false
    framePanel.backgroundColor = .clear
    framePanel.hasShadow = false
    framePanel.ignoresMouseEvents = true
    framePanel.hidesOnDeactivate = false
    framePanel.isReleasedWhenClosed = false
    framePanel.level = .floating
    framePanel.collectionBehavior = [.fullScreenAuxiliary]
    framePanel.contentView = NSHostingView(rootView: ScrollRegionFrame(session: self, outset: 6))
    regionOverlay = framePanel
    framePanel.orderFrontRegardless()

    let p = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
      backing: .buffered, defer: false)
    p.appearance = NSAppearance(named: .aqua)
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.isMovableByWindowBackground = true
    p.level = .floating
    p.collectionBehavior = [.fullScreenAuxiliary]
    let host = NSHostingView(rootView: ScrollBar(session: self))
    p.contentView = host
    p.setContentSize(host.fittingSize)
    let area = screen.visibleFrame
    let x = region.rect.midX < 0.5 ? area.maxX - p.frame.width - 12 : area.minX + 12
    p.setFrameOrigin(CGPoint(x: x, y: area.minY + 12))
    panel = p
    p.orderFrontRegardless()
    escape = ScrollEscape { [weak self] in self?.finish(false) }
    if let driver { configure(driver) }
    start(read)
  }
  func bringForward() {
    regionOverlay?.orderFrontRegardless()
    panel?.orderFrontRegardless()
  }

  func configure(_ driver: ScrollDriver) {
    self.driver = driver
    if driver.allowed() {
      needsAccessibility = false
      beginAutomatic()
    } else {
      needsAccessibility = true
      status = "Allow Accessibility once so Lumado can auto-scroll."
    }
  }

  func toggleAutomatic() {
    guard canAutoScroll, let driver else { return }
    if automatic {
      automatic = false
      driver.cancel()
      status = "Paused. Scroll by hand or resume auto-scroll."
    } else if driver.allowed() {
      needsAccessibility = false
      beginAutomatic()
    } else {
      needsAccessibility = true
      status = "Allow Lumado in Accessibility — auto-scroll starts automatically."
      driver.requestAccess()
    }
  }

  private func beginAutomatic() {
    automatic = true
    needsAccessibility = false
    waitingForMotion = false
    madeProgress = false
    stationaryReads = 0
    driver?.activateTarget()
    status = "Auto-scrolling… Done stops here. Esc cancels."
  }

  // Each wheel event must produce a verified join before another is sent.
  // Allow slow pages time to draw. A page that never moved could be blocked.
  private func advance(after change: ScrollJoin.Change) {
    guard automatic, let driver else { return }
    guard driver.allowed(), driver.onTarget() else {
      automatic = false
      driver.cancel()
      status = "Auto-scroll paused. Check the window or scroll by hand."
      return
    }
    if waitingForMotion {
      if change == .unchanged {
        stationaryReads += 1
        guard stationaryReads >= 3 else { return }
        if madeProgress {
          finish(true)
        } else {
          automatic = false
          status = "No movement. Scroll by hand or choose Done."
        }
        return
      }
      madeProgress = true
      waitingForMotion = false
    }
    // Don't send a wheel event or change the Pause button under a held click.
    guard !driver.inputBusy() else { return }
    stationaryReads = 0
    waitingForMotion = driver.advance()
    if waitingForMotion {
      scrollPulse += 1
    } else {
      automatic = false
      status = "Auto-scroll unavailable. Scroll by hand."
    }
  }

  // Wait for the next scheduled sample so a last scroll just before the
  // click is included. Never commit an unmatched section silently.
  func requestFinish() {
    guard active, !finishing else { return }
    automatic = false
    driver?.cancel()
    if warning || task == nil {
      finish(true)
      return
    }
    finishing = true
    status = "Checking the last section…"
  }
  func start(_ read: @escaping () async throws -> CGImage) {
    guard active, task == nil else { return }
    task = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .milliseconds(350))
          // A read already in flight when Done was pressed can predate
          // the final scroll. Require a fresh read before committing.
          let finalRead = self?.finishing == true
          let frame = try await read()
          try Task.checkCancellation()
          guard let self, active else { return }
          if needsAccessibility, let driver, driver.allowed() {
            beginAutomatic()
            // Give the activated target app one beat to come forward before checking onTarget().
            continue
          }
          let more = await acceptOffMain(frame)
          try Task.checkCancellation()
          guard active else { return }
          if finishing && (finalRead || warning) {
            finishing = false
            if !warning {
              finish(true)
              return
            }
          }
          if !more { return }
        } catch {
          // Explicit cancellation deactivates the session. An interrupted
          // capture while still active must offer the same recovery as any error.
          guard let self, active else { return }
          self.automatic = false
          self.driver?.cancel()
          self.finishing = false
          self.warning = true
          self.status = "Capture stopped. Done keeps the last match."
          return
        }
      }
    }
  }

  private func acceptOffMain(_ frame: CGImage) async -> Bool {
    guard active else { return false }
    let allowRebaseline = !syncedInitialFrame && automatic && sectionCount == 1 && !waitingForMotion
    syncedInitialFrame = true
    do {
      let outcome = try await worker.stepAsync(frame, allowRebaseline: allowRebaseline)
      guard active else { return false }
      return apply(outcome, frame: frame)
    } catch {
      guard active else { return false }
      automatic = false
      driver?.cancel()
      status = error.localizedDescription
      warning = true
      return false
    }
  }

  @discardableResult func accept(_ frame: CGImage) -> Bool {
    guard active else { return false }
    let allowRebaseline = !syncedInitialFrame && automatic && sectionCount == 1 && !waitingForMotion
    syncedInitialFrame = true
    do {
      let outcome = try worker.step(frame, allowRebaseline: allowRebaseline)
      return apply(outcome, frame: frame)
    } catch {
      automatic = false
      driver?.cancel()
      status = error.localizedDescription
      warning = true
      return false
    }
  }

  private func apply(_ outcome: ScrollJoinWorker.Outcome, frame: CGImage) -> Bool {
    if outcome.rebaselined {
      height = outcome.height
      if let strip = outcome.liveStrip { liveStrip = strip }
    }
    ScrollDiagnostics.log(
      "accept frame=\(frame.width)x\(frame.height) change=\(outcome.change) count=\(outcome.count) auto=\(automatic) wait=\(waitingForMotion)"
    )
    switch outcome.change {
    case .appended:
      height = outcome.height
      if let strip = outcome.liveStrip { liveStrip = strip }
      sectionCount = outcome.count
      scrollPulse += 1
      status =
        automatic
        ? "Auto-scrolling… \(outcome.count) sections joined."
        : "\(outcome.count) sections joined. Scroll or choose Done."
      warning = false
    case .unchanged:
      if warning {
        status = "Back in place. Scroll down a little."
        warning = false
      }
    case .unmatched:
      automatic = false
      driver?.cancel()
      status = "Scroll back up to match. Done keeps the last match."
      warning = true
    case .full:
      automatic = false
      driver?.cancel()
      status = "Size limit reached. Done keeps the last match."
      warning = true
      return false
    }
    advance(after: outcome.change)
    return active
  }
  func finish(_ save: Bool) {
    guard active else { return }
    active = false
    automatic = false
    driver?.cancel()
    escape = nil
    task?.cancel()
    task = nil
    regionOverlay?.orderOut(nil)
    regionOverlay?.contentView = nil
    regionOverlay = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    complete(save ? worker.takeOutput() : nil)
  }
}

struct ScrollRegionFrame: View {
  @ObservedObject var session: ScrollSession
  let outset: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pulseActive = false

  private var accent: Color { session.warning ? Color.reviewInk : Color.sapphire }

  var body: some View {
    ZStack {
      // Outer crisp capture boundary positioned around the captured pixels.
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .strokeBorder(.white.opacity(0.92), lineWidth: 1)
        .padding(outset - 1)
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .strokeBorder(accent, lineWidth: pulseActive ? 3 : 2)
        .padding(outset - 3)
        .shadow(color: accent.opacity(pulseActive ? 0.55 : 0.25), radius: pulseActive ? 5 : 2)

      // Bottom directional scroll indicator so active downward scrolling is unmistakable.
      VStack {
        Spacer()
        if session.automatic && !session.warning {
          HStack(spacing: 4) {
            Image(systemName: "arrow.down")
              .font(.system(size: 10, weight: .bold))
              .offset(y: pulseActive && !reduceMotion ? 2 : -1)
            Text("Scrolling • \(session.sectionCount)")
              .font(.system(size: 10.5, weight: .semibold))
              .monospacedDigit()
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Color.sapphire.opacity(0.92), in: Capsule())
          .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
          .padding(.bottom, outset + 6)
        }
      }
    }
    .allowsHitTesting(false)
    .onChange(of: session.scrollPulse) { _, _ in
      guard !reduceMotion else { return }
      withAnimation(.easeOut(duration: 0.14)) { pulseActive = true }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(160))
        withAnimation(.easeInOut(duration: 0.22)) { pulseActive = false }
      }
    }
  }
}

struct ScrollBar: View {
  @ObservedObject var session: ScrollSession
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var badgePulse = false

  private var stateLabel: String {
    if session.warning { return "Needs alignment" }
    if session.finishing { return "Finishing" }
    if session.needsAccessibility { return "Needs access" }
    return session.automatic ? "Scrolling" : "Manual"
  }

  private var stateColor: Color {
    if session.warning { return Color.reviewInk }
    if session.needsAccessibility { return Color.actionBlue }
    return session.automatic ? Color.sapphire : Color.secondaryInk
  }

  var body: some View {
    HStack(spacing: 12) {
      ZStack(alignment: .bottomTrailing) {
        Image(decorative: session.liveStrip, scale: 1)
          .resizable()
          .scaledToFit()
          .frame(width: 84, height: 96, alignment: .bottom)
          .background(.white.opacity(0.9))
          .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
          .captureEdge(radius: 7)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: session.height)
        Text("\(session.sectionCount)×")
          .font(.system(size: 10, weight: .bold))
          .monospacedDigit()
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(stateColor.opacity(0.92), in: Capsule())
          .padding(4)
      }
      .frame(width: 84, height: 96)

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text("Scrolling screenshot").font(.headline)
          Spacer(minLength: 4)
          HStack(spacing: 4) {
            if session.automatic && !session.warning {
              Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.sapphire)
                .scaleEffect(badgePulse && !reduceMotion ? 1.18 : 1.0)
            } else if session.warning {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.reviewInk)
            } else {
              Circle()
                .fill(Color.secondaryInk.opacity(0.55))
                .frame(width: 6, height: 6)
            }
            Text(stateLabel)
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(stateColor)
          }
          .padding(.horizontal, 7)
          .padding(.vertical, 2.5)
          .background(stateColor.opacity(0.11), in: Capsule())
        }
        HStack(spacing: 6) {
          Text(session.status).font(.callout).foregroundStyle(
            session.warning ? Color.reviewInk : Color.secondaryInk
          )
          .frame(maxWidth: .infinity, alignment: .leading)
          Text("\(session.height) px").font(.caption).foregroundStyle(Color.secondaryInk)
            .monospacedDigit()
        }
        .frame(height: 32, alignment: .topLeading)
        HStack(spacing: 4) {
          Button("Cancel (Esc)") { session.finish(false) }.buttonStyle(QuietAction())
          Spacer()
          if session.canAutoScroll {
            Button(
              session.automatic
                ? "Pause"
                : (session.needsAccessibility ? "Enable Auto-scroll" : "Auto-scroll")
            ) { session.toggleAutomatic() }
              .buttonStyle(QuietAction())
          }
          Button("Done") { session.requestFinish() }
            .disabled(session.finishing)
            .buttonStyle(PrimaryAction())
        }
      }
    }.padding(14).frame(width: 430).lumadoStage()
      .onChange(of: session.scrollPulse) { _, _ in
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.12)) { badgePulse = true }
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(160))
          withAnimation(.easeInOut(duration: 0.22)) { badgePulse = false }
        }
      }
  }
}
