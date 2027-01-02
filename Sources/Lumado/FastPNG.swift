import CoreGraphics
import Foundation
import zlib

enum FastPNG {
  static let minimumPixelCount = 262_144
  static let defaultMaxStrips = 12

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let iendChunk: [UInt8] = [
    0x00, 0x00, 0x00, 0x00,
    0x49, 0x45, 0x4E, 0x44,
    0xAE, 0x42, 0x60, 0x82,
  ]

  /// Exact integer unpremultiply table matching ImageIO's `(c * 255 + a/2) / a` rounding.
  /// Indexed by `(Int(alpha) << 8) | Int(channel)`.
  private static let unpremultiplyLUT: [UInt8] = {
    var table = [UInt8](repeating: 0, count: 256 * 256)
    for a in 1..<256 {
      let base = a << 8
      let half = a >> 1
      for c in 0..<256 {
        table[base | c] = c >= a ? 255 : UInt8((c * 255 + half) / a)
      }
    }
    return table
  }()

  private enum AlphaMode {
    case opaque
    case premultiplied
    case straight
  }

  private struct PixelLayout {
    let r: Int
    let g: Int
    let b: Int
    let a: Int
    let alphaMode: AlphaMode

    var isRGBA: Bool { r == 0 && g == 1 && b == 2 && a == 3 }
    var isBGRA: Bool { b == 0 && g == 1 && r == 2 && a == 3 }

    init?(bitmapInfo: CGBitmapInfo) {
      if bitmapInfo.contains(.floatComponents) { return nil }
      let byteOrder = bitmapInfo.intersection(.byteOrderMask)
      let alphaInfo = CGImageAlphaInfo(rawValue: bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue)
      guard let alphaInfo else { return nil }

      let isLittle32: Bool
      if byteOrder == .byteOrder32Little {
        isLittle32 = true
      } else if byteOrder == .byteOrder32Big || byteOrder.rawValue == 0 {
        isLittle32 = false
      } else {
        return nil
      }

      if isLittle32 {
        switch alphaInfo {
        case .premultipliedFirst:
          r = 2; g = 1; b = 0; a = 3; alphaMode = .premultiplied
        case .first:
          r = 2; g = 1; b = 0; a = 3; alphaMode = .straight
        case .noneSkipFirst:
          r = 2; g = 1; b = 0; a = 3; alphaMode = .opaque
        case .premultipliedLast:
          r = 3; g = 2; b = 1; a = 0; alphaMode = .premultiplied
        case .last:
          r = 3; g = 2; b = 1; a = 0; alphaMode = .straight
        case .noneSkipLast:
          r = 3; g = 2; b = 1; a = 0; alphaMode = .opaque
        default:
          return nil
        }
      } else {
        switch alphaInfo {
        case .premultipliedLast:
          r = 0; g = 1; b = 2; a = 3; alphaMode = .premultiplied
        case .last:
          r = 0; g = 1; b = 2; a = 3; alphaMode = .straight
        case .noneSkipLast:
          r = 0; g = 1; b = 2; a = 3; alphaMode = .opaque
        case .premultipliedFirst:
          r = 1; g = 2; b = 3; a = 0; alphaMode = .premultiplied
        case .first:
          r = 1; g = 2; b = 3; a = 0; alphaMode = .straight
        case .noneSkipFirst:
          r = 1; g = 2; b = 3; a = 0; alphaMode = .opaque
        default:
          return nil
        }
      }
    }
  }

  private struct RawByteBuffer {
    var pointer: UnsafeMutablePointer<UInt8>?
    var count: Int = 0
    var capacity: Int = 0

    init() {}

    init(initialCapacity: Int) {
      let cap = max(4096, initialCapacity)
      pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
      capacity = cap
    }

    mutating func ensureFree(_ needed: Int) -> Bool {
      let (required, ov) = count.addingReportingOverflow(needed)
      if ov { return false }
      if required <= capacity { return true }
      var newCap = max(capacity, 4096)
      while newCap < required {
        let (doubled, ov2) = newCap.multipliedReportingOverflow(by: 2)
        newCap = ov2 ? required : doubled
      }
      let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
      if let oldPtr = pointer {
        if count > 0 { newPtr.initialize(from: oldPtr, count: count) }
        oldPtr.deallocate()
      }
      pointer = newPtr
      capacity = newCap
      return true
    }

    mutating func deallocate() {
      pointer?.deallocate()
      pointer = nil
      count = 0
      capacity = 0
    }
  }

  private struct StripResult {
    var buffer = RawByteBuffer()
    var adler: uLong = 0
    var crc: uLong = 0
    var rawLength: Int = 0
    var failed: Bool = false
  }

  /// Zero-copy parallel lossless PNG encoder.
  /// Returns `nil` when ineligible or if zlib reports an error so the caller falls back to ImageIO.
  static func encode(_ img: CGImage, maxStrips: Int? = nil) -> Data? {
    let width = img.width
    let height = img.height
    guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max) else {
      return nil
    }
    let (pixelCount, pixelOv) = width.multipliedReportingOverflow(by: height)
    guard !pixelOv, pixelCount >= minimumPixelCount else { return nil }

    guard !img.isMask, img.decode == nil else { return nil }
    guard img.bitsPerComponent == 8, img.bitsPerPixel == 32 else { return nil }
    guard let colorSpace = img.colorSpace, colorSpace.model == .rgb else { return nil }
    guard let layout = PixelLayout(bitmapInfo: img.bitmapInfo) else { return nil }
    guard let colorChunk = makeColorChunk(for: colorSpace) else { return nil }

    let (rowBytes, rowOv) = width.multipliedReportingOverflow(by: 4)
    guard !rowOv else { return nil }
    let bytesPerRow = img.bytesPerRow
    guard bytesPerRow >= rowBytes else { return nil }

    guard let provider = img.dataProvider, let cfData = provider.data else { return nil }
    guard let basePtr = CFDataGetBytePtr(cfData) else { return nil }
    let dataLength = CFDataGetLength(cfData)
    let (lastRowOffset, offOv1) = (height - 1).multipliedReportingOverflow(by: bytesPerRow)
    guard !offOv1 else { return nil }
    let (requiredBytes, offOv2) = lastRowOffset.addingReportingOverflow(rowBytes)
    guard !offOv2, dataLength >= requiredBytes else { return nil }

    let maxWorkers = max(1, maxStrips ?? min(ProcessInfo.processInfo.activeProcessorCount, defaultMaxStrips))

    return withExtendedLifetime(cfData) { () -> Data? in
      let isOpaque: Bool
      if layout.alphaMode == .opaque {
        isOpaque = true
      } else {
        isOpaque = !hasTransparency(
          basePtr: basePtr, height: height, rowBytes: rowBytes,
          bytesPerRow: bytesPerRow, alphaOffset: layout.a, maxWorkers: maxWorkers)
      }

      let channels = isOpaque ? 3 : 4
      let colorType: UInt8 = isOpaque ? 2 : 6
      let (pixelRowOut, outOv1) = width.multipliedReportingOverflow(by: channels)
      guard !outOv1 else { return nil }
      let (scanlineBytes, outOv2) = pixelRowOut.addingReportingOverflow(1)
      guard !outOv2 else { return nil }
      let (totalRawBytes, outOv3) = scanlineBytes.multipliedReportingOverflow(by: height)
      guard !outOv3 else { return nil }

      let maxByHeight = max(1, height / 16)
      let maxBySize = max(1, totalRawBytes / 131_072)
      let stripCount = min(maxWorkers, maxByHeight, maxBySize)

      let results = UnsafeMutablePointer<StripResult>.allocate(capacity: stripCount)
      for i in 0..<stripCount {
        results.advanced(by: i).initialize(to: StripResult())
      }
      defer {
        for i in 0..<stripCount {
          results[i].buffer.deallocate()
        }
        results.deinitialize(count: stripCount)
        results.deallocate()
      }

      // Ensure LUT is initialized before entering parallel workers if needed.
      if !isOpaque && layout.alphaMode == .premultiplied {
        _ = unpremultiplyLUT
      }

      DispatchQueue.concurrentPerform(iterations: stripCount) { stripIndex in
        let yStart = (stripIndex * height) / stripCount
        let yEnd = ((stripIndex + 1) * height) / stripCount
        let isLastStrip = stripIndex == stripCount - 1
        results[stripIndex] = compressStrip(
          basePtr: basePtr,
          width: width,
          yStart: yStart,
          yEnd: yEnd,
          bytesPerRow: bytesPerRow,
          scanlineBytes: scanlineBytes,
          layout: layout,
          isOpaque: isOpaque,
          isLastStrip: isLastStrip)
      }

      var totalCompressedBytes = 0
      var totalAdler: uLong = 0
      for i in 0..<stripCount {
        if results[i].failed { return nil }
        let (sum, ov) = totalCompressedBytes.addingReportingOverflow(results[i].buffer.count)
        guard !ov else { return nil }
        totalCompressedBytes = sum
        if i == 0 {
          totalAdler = results[i].adler
        } else {
          totalAdler = adler32_combine(totalAdler, results[i].adler, results[i].rawLength)
        }
      }

      // Zlib stream: 2-byte header + compressed deflate blocks + 4-byte Adler-32
      let (totalZlibBytes, zOv) = totalCompressedBytes.addingReportingOverflow(6)
      guard !zOv, totalZlibBytes <= Int(Int32.max) else { return nil }

      // Combine parallel strip CRCs for the single IDAT chunk: "IDAT" + 0x78 0x01 + strips + Adler-32
      var idatCRC: uLong = crc32(0, nil, 0)
      let idatPrefix: [UInt8] = [0x49, 0x44, 0x41, 0x54, 0x78, 0x01]
      idatCRC = idatPrefix.withUnsafeBufferPointer {
        crc32(idatCRC, $0.baseAddress, uInt($0.count))
      }
      for i in 0..<stripCount {
        idatCRC = crc32_combine(idatCRC, results[i].crc, results[i].buffer.count)
      }
      var adlerBE = UInt32(truncatingIfNeeded: totalAdler).bigEndian
      idatCRC = withUnsafeBytes(of: &adlerBE) {
        crc32(idatCRC, $0.bindMemory(to: UInt8.self).baseAddress, 4)
      }

      // Exact final PNG byte size:
      // 8 (sig) + 25 (IHDR) + colorChunk + (12 + totalZlibBytes) (IDAT) + 12 (IEND)
      let headerAndTrailer = 8 + 25 + colorChunk.count + 12 + 12
      let (finalSize, sizeOv) = headerAndTrailer.addingReportingOverflow(totalZlibBytes)
      guard !sizeOv else { return nil }

      let outPtr = UnsafeMutableRawPointer.allocate(byteCount: finalSize, alignment: 1)
      let bytes = outPtr.assumingMemoryBound(to: UInt8.self)
      var cursor = 0

      // 1. PNG signature
      pngSignature.withUnsafeBufferPointer {
        bytes.advanced(by: cursor).initialize(from: $0.baseAddress!, count: $0.count)
        cursor += $0.count
      }

      // 2. IHDR chunk
      var ihdrPayload = [UInt8](repeating: 0, count: 13)
      writeBE32(UInt32(width), to: &ihdrPayload, offset: 0)
      writeBE32(UInt32(height), to: &ihdrPayload, offset: 4)
      ihdrPayload[8] = 8          // bitDepth
      ihdrPayload[9] = colorType  // 2 = RGB24, 6 = RGBA32
      ihdrPayload[10] = 0         // compression
      ihdrPayload[11] = 0         // filter
      ihdrPayload[12] = 0         // interlace
      cursor = writeChunk(
        type: (0x49, 0x48, 0x44, 0x52), // "IHDR"
        payload: ihdrPayload, to: bytes, offset: cursor)

      // 3. Color space chunk (sRGB or iCCP)
      colorChunk.withUnsafeBytes { raw in
        if let src = raw.bindMemory(to: UInt8.self).baseAddress {
          bytes.advanced(by: cursor).initialize(from: src, count: colorChunk.count)
          cursor += colorChunk.count
        }
      }

      // 4. IDAT chunk
      writeBE32(UInt32(totalZlibBytes), to: bytes, offset: cursor)
      cursor += 4
      idatPrefix.withUnsafeBufferPointer {
        bytes.advanced(by: cursor).initialize(from: $0.baseAddress!, count: $0.count)
        cursor += $0.count
      }
      for i in 0..<stripCount {
        let len = results[i].buffer.count
        if len > 0, let src = results[i].buffer.pointer {
          bytes.advanced(by: cursor).initialize(from: src, count: len)
          cursor += len
        }
      }
      writeBE32(UInt32(truncatingIfNeeded: totalAdler), to: bytes, offset: cursor)
      cursor += 4
      writeBE32(UInt32(truncatingIfNeeded: idatCRC), to: bytes, offset: cursor)
      cursor += 4

      // 5. IEND chunk
      iendChunk.withUnsafeBufferPointer {
        bytes.advanced(by: cursor).initialize(from: $0.baseAddress!, count: $0.count)
        cursor += $0.count
      }

      return Data(
        bytesNoCopy: outPtr, count: finalSize,
        deallocator: .custom { ptr, _ in ptr.deallocate() })
    }
  }

  private static func hasTransparency(
    basePtr: UnsafePointer<UInt8>,
    height: Int,
    rowBytes: Int,
    bytesPerRow: Int,
    alphaOffset: Int,
    maxWorkers: Int
  ) -> Bool {
    let stripCount = min(maxWorkers, max(1, height / 16))
    let flags = UnsafeMutablePointer<Bool>.allocate(capacity: stripCount)
    flags.initialize(repeating: false, count: stripCount)
    defer {
      flags.deinitialize(count: stripCount)
      flags.deallocate()
    }

    let alphaMask: UInt64 = alphaOffset == 3 ? 0xFF00_0000_FF00_0000 : 0x0000_00FF_0000_00FF

    DispatchQueue.concurrentPerform(iterations: stripCount) { strip in
      let yStart = (strip * height) / stripCount
      let yEnd = ((strip + 1) * height) / stripCount
      let unrolledEnd = rowBytes &- 31
      let pairEnd = rowBytes &- 7

      for y in yStart..<yEnd {
        let rowPtr = UnsafeRawPointer(basePtr.advanced(by: y * bytesPerRow))
        var offset = 0
        while offset < unrolledEnd {
          let w0 = rowPtr.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
          let w1 = rowPtr.loadUnaligned(fromByteOffset: offset &+ 8, as: UInt64.self)
          let w2 = rowPtr.loadUnaligned(fromByteOffset: offset &+ 16, as: UInt64.self)
          let w3 = rowPtr.loadUnaligned(fromByteOffset: offset &+ 24, as: UInt64.self)
          if ((w0 & w1 & w2 & w3) & alphaMask) != alphaMask {
            flags[strip] = true
            return
          }
          offset &+= 32
        }
        while offset < pairEnd {
          let w = rowPtr.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
          if (w & alphaMask) != alphaMask {
            flags[strip] = true
            return
          }
          offset &+= 8
        }
        while offset < rowBytes {
          if rowPtr.load(fromByteOffset: offset &+ alphaOffset, as: UInt8.self) != 255 {
            flags[strip] = true
            return
          }
          offset &+= 4
        }
      }
    }

    for i in 0..<stripCount where flags[i] {
      return true
    }
    return false
  }

  private static func compressStrip(
    basePtr: UnsafePointer<UInt8>,
    width: Int,
    yStart: Int,
    yEnd: Int,
    bytesPerRow: Int,
    scanlineBytes: Int,
    layout: PixelLayout,
    isOpaque: Bool,
    isLastStrip: Bool
  ) -> StripResult {
    let rowCount = yEnd - yStart
    var result = StripResult()

    var stream = z_stream()
    let initRet = deflateInit2_(
      &stream,
      1,                   // fastest deflate
      Z_DEFLATED,
      -15,                 // raw deflate (no zlib header/trailer)
      8,                   // default memLevel
      Z_DEFAULT_STRATEGY,
      ZLIB_VERSION,
      Int32(MemoryLayout<z_stream>.size))
    guard initRet == Z_OK else {
      result.failed = true
      return result
    }
    defer { deflateEnd(&stream) }

    let stripRawBytes = rowCount * scanlineBytes
    let initialOutCap = min(max(16_384, stripRawBytes / 4), 8 * 1024 * 1024)
    var outBuf = RawByteBuffer(initialCapacity: initialOutCap)

    // Keep filtered batch inside L2 cache (~128 KB) to minimize peak RAM and DRAM traffic.
    let rowsPerBatch = max(1, min(rowCount, 131_072 / max(1, scanlineBytes)))
    let batchBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: rowsPerBatch * scanlineBytes)
    defer { batchBuf.deallocate() }

    var adler: uLong = adler32(0, nil, 0)
    var y = yStart
    while y < yEnd {
      let batchRows = min(rowsPerBatch, yEnd - y)
      let batchBytes = batchRows * scanlineBytes
      let isFinalBatch = (y + batchRows) == yEnd

      if isOpaque {
        filterBatchRGB24(
          srcBase: basePtr, dst: batchBuf, width: width,
          yStart: y, rowCount: batchRows, bytesPerRow: bytesPerRow,
          scanlineBytes: scanlineBytes, layout: layout)
      } else {
        filterBatchRGBA32(
          srcBase: basePtr, dst: batchBuf, width: width,
          yStart: y, rowCount: batchRows, bytesPerRow: bytesPerRow,
          scanlineBytes: scanlineBytes, layout: layout)
      }

      adler = updateAdler32(adler, ptr: batchBuf, count: batchBytes)

      let flushMode: Int32 = isFinalBatch ? (isLastStrip ? Z_FINISH : Z_SYNC_FLUSH) : Z_NO_FLUSH
      if !feedDeflate(&stream, input: batchBuf, inputCount: batchBytes, flush: flushMode, output: &outBuf) {
        outBuf.deallocate()
        result.failed = true
        return result
      }

      y += batchRows
    }

    result.adler = adler
    result.rawLength = stripRawBytes
    result.crc = updateCRC32(0, ptr: outBuf.pointer, count: outBuf.count)
    result.buffer = outBuf
    return result
  }

  private static func feedDeflate(
    _ stream: inout z_stream,
    input: UnsafeMutablePointer<UInt8>,
    inputCount: Int,
    flush: Int32,
    output: inout RawByteBuffer
  ) -> Bool {
    let maxChunk = 1 << 30
    var inOffset = 0

    while inOffset < inputCount || flush != Z_NO_FLUSH {
      let remaining = inputCount - inOffset
      let sliceLen = min(remaining, maxChunk)
      let isFinalSlice = (inOffset + sliceLen) == inputCount
      let sliceFlush = isFinalSlice ? flush : Z_NO_FLUSH

      stream.next_in = input.advanced(by: inOffset)
      stream.avail_in = uInt(sliceLen)

      while true {
        let minFree = max(16_384, min(sliceLen / 2 + 1024, 1_048_576))
        guard output.ensureFree(minFree), let outBase = output.pointer else { return false }
        let avail = min(output.capacity - output.count, maxChunk)
        stream.next_out = outBase.advanced(by: output.count)
        stream.avail_out = uInt(avail)

        let ret = deflate(&stream, sliceFlush)
        output.count += avail - Int(stream.avail_out)

        if sliceFlush == Z_FINISH {
          if ret == Z_STREAM_END { return true }
          if ret == Z_OK || (ret == Z_BUF_ERROR && stream.avail_out == 0) { continue }
          return false
        } else if sliceFlush == Z_SYNC_FLUSH {
          if ret == Z_OK {
            if stream.avail_in == 0 && stream.avail_out > 0 { return true }
            continue
          }
          if ret == Z_BUF_ERROR && stream.avail_in == 0 && stream.avail_out > 0 {
            return true
          }
          if ret == Z_BUF_ERROR && stream.avail_out == 0 { continue }
          return false
        } else {
          guard ret == Z_OK else { return false }
          if stream.avail_in == 0 { break }
        }
      }

      inOffset += sliceLen
      if isFinalSlice && sliceFlush == Z_NO_FLUSH { break }
    }
    return true
  }

  private static func filterBatchRGB24(
    srcBase: UnsafePointer<UInt8>,
    dst: UnsafeMutablePointer<UInt8>,
    width: Int,
    yStart: Int,
    rowCount: Int,
    bytesPerRow: Int,
    scanlineBytes: Int,
    layout: PixelLayout
  ) {
    if layout.isRGBA {
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        var prevR: UInt8 = 0
        var prevG: UInt8 = 0
        var prevB: UInt8 = 0
        var s = 0
        var d = 1
        for _ in 0..<width {
          let r = src[s]
          let g = src[s &+ 1]
          let b = src[s &+ 2]
          out[d] = r &- prevR
          out[d &+ 1] = g &- prevG
          out[d &+ 2] = b &- prevB
          prevR = r; prevG = g; prevB = b
          s &+= 4
          d &+= 3
        }
      }
    } else if layout.isBGRA {
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        var prevR: UInt8 = 0
        var prevG: UInt8 = 0
        var prevB: UInt8 = 0
        var s = 0
        var d = 1
        for _ in 0..<width {
          let b = src[s]
          let g = src[s &+ 1]
          let r = src[s &+ 2]
          out[d] = r &- prevR
          out[d &+ 1] = g &- prevG
          out[d &+ 2] = b &- prevB
          prevR = r; prevG = g; prevB = b
          s &+= 4
          d &+= 3
        }
      }
    } else {
      let rIdx = layout.r, gIdx = layout.g, bIdx = layout.b
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        var prevR: UInt8 = 0
        var prevG: UInt8 = 0
        var prevB: UInt8 = 0
        var s = 0
        var d = 1
        for _ in 0..<width {
          let r = src[s &+ rIdx]
          let g = src[s &+ gIdx]
          let b = src[s &+ bIdx]
          out[d] = r &- prevR
          out[d &+ 1] = g &- prevG
          out[d &+ 2] = b &- prevB
          prevR = r; prevG = g; prevB = b
          s &+= 4
          d &+= 3
        }
      }
    }
  }

  private static func filterBatchRGBA32(
    srcBase: UnsafePointer<UInt8>,
    dst: UnsafeMutablePointer<UInt8>,
    width: Int,
    yStart: Int,
    rowCount: Int,
    bytesPerRow: Int,
    scanlineBytes: Int,
    layout: PixelLayout
  ) {
    let rIdx = layout.r, gIdx = layout.g, bIdx = layout.b, aIdx = layout.a
    let vecLimit = width &- 3

    if layout.alphaMode == .premultiplied {
      unpremultiplyLUT.withUnsafeBufferPointer { lut in
        let lutPtr = lut.baseAddress!
        if layout.isRGBA {
          let alphaMask: UInt64 = 0xFF00_0000_FF00_0000
          for row in 0..<rowCount {
            let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
            let out = dst.advanced(by: row * scanlineBytes)
            out[0] = 1 // PNG Sub filter
            var prevR: UInt8 = 0
            var prevG: UInt8 = 0
            var prevB: UInt8 = 0
            var prevA: UInt8 = 0
            var x = 0
            var s = 0
            var d = 1
            while x < width {
              if x > 0 && x < vecLimit && prevA == 255 {
                let rawSrc = UnsafeRawPointer(src + s)
                let w0 = rawSrc.loadUnaligned(as: UInt64.self)
                let w1 = rawSrc.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                if ((w0 & w1) & alphaMask) == alphaMask {
                  let cur = rawSrc.loadUnaligned(as: SIMD16<UInt8>.self)
                  let prev = UnsafeRawPointer(src + s - 4).loadUnaligned(as: SIMD16<UInt8>.self)
                  let diff = cur &- prev
                  UnsafeMutableRawPointer(out + d).storeBytes(of: diff, as: SIMD16<UInt8>.self)
                  prevR = cur[12]; prevG = cur[13]; prevB = cur[14]; prevA = 255
                  x &+= 4; s &+= 16; d &+= 16
                  continue
                }
              }
              let a = src[s &+ 3]
              let r: UInt8
              let g: UInt8
              let b: UInt8
              if a == 255 {
                r = src[s]; g = src[s &+ 1]; b = src[s &+ 2]
              } else if a == 0 {
                r = 0; g = 0; b = 0
              } else {
                let base = Int(a) << 8
                r = lutPtr[base | Int(src[s])]
                g = lutPtr[base | Int(src[s &+ 1])]
                b = lutPtr[base | Int(src[s &+ 2])]
              }
              out[d] = r &- prevR
              out[d &+ 1] = g &- prevG
              out[d &+ 2] = b &- prevB
              out[d &+ 3] = a &- prevA
              prevR = r; prevG = g; prevB = b; prevA = a
              x &+= 1; s &+= 4; d &+= 4
            }
          }
        } else if layout.isBGRA {
          let alphaMask: UInt64 = 0xFF00_0000_FF00_0000
          for row in 0..<rowCount {
            let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
            let out = dst.advanced(by: row * scanlineBytes)
            out[0] = 1 // PNG Sub filter
            var prevR: UInt8 = 0
            var prevG: UInt8 = 0
            var prevB: UInt8 = 0
            var prevA: UInt8 = 0
            var x = 0
            var s = 0
            var d = 1
            while x < width {
              if x > 0 && x < vecLimit && prevA == 255 {
                let rawSrc = UnsafeRawPointer(src + s)
                let w0 = rawSrc.loadUnaligned(as: UInt64.self)
                let w1 = rawSrc.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                if ((w0 & w1) & alphaMask) == alphaMask {
                  let cur = rawSrc.loadUnaligned(as: SIMD16<UInt8>.self)
                  let prev = UnsafeRawPointer(src + s - 4).loadUnaligned(as: SIMD16<UInt8>.self)
                  let diff = cur &- prev
                  let swiz = SIMD16<UInt8>(
                    diff[2], diff[1], diff[0], diff[3],
                    diff[6], diff[5], diff[4], diff[7],
                    diff[10], diff[9], diff[8], diff[11],
                    diff[14], diff[13], diff[12], diff[15])
                  UnsafeMutableRawPointer(out + d).storeBytes(of: swiz, as: SIMD16<UInt8>.self)
                  prevR = cur[14]; prevG = cur[13]; prevB = cur[12]; prevA = 255
                  x &+= 4; s &+= 16; d &+= 16
                  continue
                }
              }
              let a = src[s &+ 3]
              let r: UInt8
              let g: UInt8
              let b: UInt8
              if a == 255 {
                r = src[s &+ 2]; g = src[s &+ 1]; b = src[s]
              } else if a == 0 {
                r = 0; g = 0; b = 0
              } else {
                let base = Int(a) << 8
                r = lutPtr[base | Int(src[s &+ 2])]
                g = lutPtr[base | Int(src[s &+ 1])]
                b = lutPtr[base | Int(src[s])]
              }
              out[d] = r &- prevR
              out[d &+ 1] = g &- prevG
              out[d &+ 2] = b &- prevB
              out[d &+ 3] = a &- prevA
              prevR = r; prevG = g; prevB = b; prevA = a
              x &+= 1; s &+= 4; d &+= 4
            }
          }
        } else {
          for row in 0..<rowCount {
            let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
            let out = dst.advanced(by: row * scanlineBytes)
            out[0] = 1 // PNG Sub filter
            var prevR: UInt8 = 0
            var prevG: UInt8 = 0
            var prevB: UInt8 = 0
            var prevA: UInt8 = 0
            var s = 0
            var d = 1
            for _ in 0..<width {
              let a = src[s &+ aIdx]
              let r: UInt8
              let g: UInt8
              let b: UInt8
              if a == 255 {
                r = src[s &+ rIdx]
                g = src[s &+ gIdx]
                b = src[s &+ bIdx]
              } else if a == 0 {
                r = 0; g = 0; b = 0
              } else {
                let base = Int(a) << 8
                r = lutPtr[base | Int(src[s &+ rIdx])]
                g = lutPtr[base | Int(src[s &+ gIdx])]
                b = lutPtr[base | Int(src[s &+ bIdx])]
              }
              out[d] = r &- prevR
              out[d &+ 1] = g &- prevG
              out[d &+ 2] = b &- prevB
              out[d &+ 3] = a &- prevA
              prevR = r; prevG = g; prevB = b; prevA = a
              s &+= 4
              d &+= 4
            }
          }
        }
      }
    } else if layout.isRGBA {
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        guard width > 0 else { continue }
        out[1] = src[0]; out[2] = src[1]; out[3] = src[2]; out[4] = src[3]
        var x = 1
        var s = 4
        var d = 5
        while x < vecLimit {
          let cur = UnsafeRawPointer(src + s).loadUnaligned(as: SIMD16<UInt8>.self)
          let prev = UnsafeRawPointer(src + s - 4).loadUnaligned(as: SIMD16<UInt8>.self)
          let diff = cur &- prev
          UnsafeMutableRawPointer(out + d).storeBytes(of: diff, as: SIMD16<UInt8>.self)
          x &+= 4; s &+= 16; d &+= 16
        }
        while x < width {
          out[d] = src[s] &- src[s &- 4]
          out[d &+ 1] = src[s &+ 1] &- src[s &- 3]
          out[d &+ 2] = src[s &+ 2] &- src[s &- 2]
          out[d &+ 3] = src[s &+ 3] &- src[s &- 1]
          x &+= 1; s &+= 4; d &+= 4
        }
      }
    } else if layout.isBGRA {
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        guard width > 0 else { continue }
        out[1] = src[2]; out[2] = src[1]; out[3] = src[0]; out[4] = src[3]
        var x = 1
        var s = 4
        var d = 5
        while x < vecLimit {
          let cur = UnsafeRawPointer(src + s).loadUnaligned(as: SIMD16<UInt8>.self)
          let prev = UnsafeRawPointer(src + s - 4).loadUnaligned(as: SIMD16<UInt8>.self)
          let diff = cur &- prev
          let swiz = SIMD16<UInt8>(
            diff[2], diff[1], diff[0], diff[3],
            diff[6], diff[5], diff[4], diff[7],
            diff[10], diff[9], diff[8], diff[11],
            diff[14], diff[13], diff[12], diff[15])
          UnsafeMutableRawPointer(out + d).storeBytes(of: swiz, as: SIMD16<UInt8>.self)
          x &+= 4; s &+= 16; d &+= 16
        }
        while x < width {
          out[d] = src[s &+ 2] &- src[s &- 2]
          out[d &+ 1] = src[s &+ 1] &- src[s &- 3]
          out[d &+ 2] = src[s] &- src[s &- 4]
          out[d &+ 3] = src[s &+ 3] &- src[s &- 1]
          x &+= 1; s &+= 4; d &+= 4
        }
      }
    } else {
      for row in 0..<rowCount {
        let src = srcBase.advanced(by: (yStart + row) * bytesPerRow)
        let out = dst.advanced(by: row * scanlineBytes)
        out[0] = 1 // PNG Sub filter
        var prevR: UInt8 = 0
        var prevG: UInt8 = 0
        var prevB: UInt8 = 0
        var prevA: UInt8 = 0
        var s = 0
        var d = 1
        for _ in 0..<width {
          let r = src[s &+ rIdx]
          let g = src[s &+ gIdx]
          let b = src[s &+ bIdx]
          let a = src[s &+ aIdx]
          out[d] = r &- prevR
          out[d &+ 1] = g &- prevG
          out[d &+ 2] = b &- prevB
          out[d &+ 3] = a &- prevA
          prevR = r; prevG = g; prevB = b; prevA = a
          s &+= 4
          d &+= 4
        }
      }
    }
  }

  private static func makeColorChunk(for colorSpace: CGColorSpace) -> Data? {
    if colorSpace.name == CGColorSpace.sRGB || colorSpace.name == ("kCGColorSpaceDeviceRGB" as CFString) {
      var chunk = [UInt8](repeating: 0, count: 13)
      _ = writeChunk(type: (0x73, 0x52, 0x47, 0x42), payload: [0], to: &chunk, offset: 0) // "sRGB"
      return Data(chunk)
    }
    guard let iccData = colorSpace.copyICCData() as Data?, !iccData.isEmpty else { return nil }
    guard let compressedICC = zlibCompress(iccData) else { return nil }

    let profileName = colorSpace.name == CGColorSpace.displayP3 ? "Display P3" : "ICC Profile"
    var payload = [UInt8]()
    payload.reserveCapacity(profileName.utf8.count + 2 + compressedICC.count)
    payload.append(contentsOf: profileName.utf8)
    payload.append(0) // NUL separator
    payload.append(0) // compression method = deflate
    payload.append(contentsOf: compressedICC)

    guard payload.count <= Int(Int32.max) else { return nil }
    var chunk = [UInt8](repeating: 0, count: 12 + payload.count)
    _ = writeChunk(type: (0x69, 0x43, 0x43, 0x50), payload: payload, to: &chunk, offset: 0) // "iCCP"
    return Data(chunk)
  }

  private static func zlibCompress(_ data: Data) -> [UInt8]? {
    let bound = Int(compressBound(uLong(data.count)))
    var out = [UInt8](repeating: 0, count: bound)
    var destLen = uLongf(bound)
    let ret: Int32 = data.withUnsafeBytes { src in
      guard let srcPtr = src.bindMemory(to: UInt8.self).baseAddress else { return Z_DATA_ERROR }
      return compress2(&out, &destLen, srcPtr, uLong(data.count), Z_DEFAULT_COMPRESSION)
    }
    guard ret == Z_OK else { return nil }
    out.removeLast(bound - Int(destLen))
    return out
  }

  private static func updateAdler32(_ initial: uLong, ptr: UnsafePointer<UInt8>, count: Int) -> uLong {
    let maxSlice = 1 << 30
    var adler = initial
    var offset = 0
    while offset < count {
      let len = min(count - offset, maxSlice)
      adler = adler32(adler, ptr.advanced(by: offset), uInt(len))
      offset += len
    }
    return adler
  }

  private static func updateCRC32(_ initial: uLong, ptr: UnsafePointer<UInt8>?, count: Int) -> uLong {
    guard let ptr, count > 0 else { return initial }
    let maxSlice = 1 << 30
    var crc = initial
    var offset = 0
    while offset < count {
      let len = min(count - offset, maxSlice)
      crc = crc32(crc, ptr.advanced(by: offset), uInt(len))
      offset += len
    }
    return crc
  }

  @inline(__always)
  private static func writeBE32(_ value: UInt32, to buffer: inout [UInt8], offset: Int) {
    buffer[offset] = UInt8((value >> 24) & 0xFF)
    buffer[offset + 1] = UInt8((value >> 16) & 0xFF)
    buffer[offset + 2] = UInt8((value >> 8) & 0xFF)
    buffer[offset + 3] = UInt8(value & 0xFF)
  }

  @inline(__always)
  private static func writeBE32(_ value: UInt32, to ptr: UnsafeMutablePointer<UInt8>, offset: Int) {
    ptr[offset] = UInt8((value >> 24) & 0xFF)
    ptr[offset + 1] = UInt8((value >> 16) & 0xFF)
    ptr[offset + 2] = UInt8((value >> 8) & 0xFF)
    ptr[offset + 3] = UInt8(value & 0xFF)
  }

  @discardableResult
  private static func writeChunk(
    type: (UInt8, UInt8, UInt8, UInt8),
    payload: [UInt8],
    to buffer: inout [UInt8],
    offset: Int
  ) -> Int {
    buffer.withUnsafeMutableBufferPointer { buf in
      writeChunk(type: type, payload: payload, to: buf.baseAddress!, offset: offset)
    }
  }

  @discardableResult
  private static func writeChunk(
    type: (UInt8, UInt8, UInt8, UInt8),
    payload: [UInt8],
    to ptr: UnsafeMutablePointer<UInt8>,
    offset: Int
  ) -> Int {
    var cursor = offset
    writeBE32(UInt32(payload.count), to: ptr, offset: cursor)
    cursor += 4
    let typeStart = cursor
    ptr[cursor] = type.0
    ptr[cursor + 1] = type.1
    ptr[cursor + 2] = type.2
    ptr[cursor + 3] = type.3
    cursor += 4
    if !payload.isEmpty {
      payload.withUnsafeBufferPointer {
        ptr.advanced(by: cursor).initialize(from: $0.baseAddress!, count: $0.count)
      }
      cursor += payload.count
    }
    let chunkCRC = updateCRC32(crc32(0, nil, 0), ptr: ptr.advanced(by: typeStart), count: 4 + payload.count)
    writeBE32(UInt32(truncatingIfNeeded: chunkCRC), to: ptr, offset: cursor)
    cursor += 4
    return cursor
  }
}
