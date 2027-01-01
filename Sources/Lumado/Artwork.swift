import Accelerate
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

struct Problem: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
enum Tool: String, CaseIterable, Codable {
  case select, arrow, line, rectangle, ellipse, pen, highlight, spotlight, text, step, redact, blur,
    pixelate,
    crop
  var icon: String {
    switch self {
    case .select: "cursorarrow"
    case .arrow: "arrow.up.right"
    case .line: "line.diagonal"
    case .rectangle: "rectangle"
    case .ellipse: "circle"
    case .pen: "pencil.tip"
    case .highlight: "highlighter"
    case .spotlight: "rectangle.center.inset.filled"
    case .text: "textformat"
    case .step: "1.circle"
    case .redact: "rectangle.fill"
    case .blur: "drop"
    case .pixelate: "square.grid.3x3.fill"
    case .crop: "crop"
    }
  }
  var key: Character {
    switch self {
    case .select: "v"
    case .arrow: "a"
    case .line: "l"
    case .rectangle: "r"
    case .ellipse: "e"
    case .pen: "p"
    case .highlight: "h"
    case .spotlight: "f"
    case .text: "t"
    case .step: "s"
    case .redact: "x"
    case .blur: "b"
    case .pixelate: "i"
    case .crop: "c"
    }
  }
  var hides: Bool { [.redact, .blur, .pixelate].contains(self) }
}
let unitSquare = CGRect(x: 0, y: 0, width: 1, height: 1)
extension CGRect {
  // Normalized AppKit coordinates use the bottom-left origin. Snap only
  // floating-point noise at pixel boundaries before expanding fractional edges.
  func imagePixels(in image: CGImage) -> CGRect {
    func edge(_ n: CGFloat) -> CGFloat {
      abs(n - n.rounded()) < 1e-7 ? n.rounded() : n
    }
    let w = CGFloat(image.width)
    let h = CGFloat(image.height)
    let left = floor(edge(minX * w))
    let top = floor(edge((1 - maxY) * h))
    let right = ceil(edge(maxX * w))
    let bottom = ceil(edge((1 - minY) * h))
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
  func point(_ p: CGPoint) -> CGPoint { .init(x: minX + p.x * width, y: minY + p.y * height) }
  func relative(_ p: CGPoint) -> CGPoint {
    .init(x: max(0, min(1, (p.x - minX) / width)), y: max(0, min(1, (p.y - minY) / height)))
  }
  func fit(_ size: CGSize) -> CGRect {
    let scale = min(width / size.width, height / size.height)
    return CGRect(
      x: midX - size.width * scale / 2, y: midY - size.height * scale / 2,
      width: size.width * scale, height: size.height * scale)
  }
}
struct Mark: Codable, Equatable {
  var kind: Tool
  var points: [CGPoint]
  var rgb: [CGFloat] = [1, 0.25, 0.15]
  var width: CGFloat = 4
  var label = ""
  var box: CGRect {
    let a = points.first ?? .zero
    let b = points.last ?? a
    return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
  }
  func bounds(_ frame: CGRect) -> CGRect {
    let pts = points.map(frame.point)
    guard let a = pts.first else { return .zero }
    if kind == .step {
      let r = width * 5
      return CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)
    }
    if kind == .text {
      return CGRect(
        origin: a,
        size: (label as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: width * 6, weight: .semibold)
        ]))
    }
    return pts.dropFirst().reduce(CGRect(origin: a, size: .zero)) {
      $0.union(CGRect(origin: $1, size: .zero))
    }
  }
  func draw(_ frame: CGRect, factor: CGFloat = 1, source: CGImage? = nil) {
    guard let first = points.first, let last = points.last else { return }
    let a = frame.point(first)
    let b = frame.point(last)
    let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
    let color = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
    let w = width * factor
    color.set()
    var path = NSBezierPath()
    switch kind {
    case .select: return
    case .redact:
      NSColor.black.setFill()
      rect.integral.fill()
      return
    case .pixelate, .blur:
      guard let source else {
        NSColor.black.withAlphaComponent(0.65).setFill()
        rect.fill()
        return
      }
      let region = rect.integral.intersection(frame)
      guard !region.isEmpty else { return }
      let base = CIImage(cgImage: source).cropped(to: region).clampedToExtent()
      let effect =
        kind == .blur
        ? base.applyingGaussianBlur(sigma: max(12, w * 4))
        : base.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(12, w * 5)])
      if let filtered = Artwork.ci.createCGImage(effect, from: region) {
        let cg = NSGraphicsContext.current!.cgContext
        cg.saveGState()
        cg.setBlendMode(.copy)
        cg.draw(filtered, in: region)
        cg.restoreGState()
      } else {
        NSColor.black.setFill()
        region.fill()
      }
      return
    case .text, .step:
      let step = kind == .step
      if step {
        NSBezierPath(ovalIn: CGRect(x: a.x - w * 5, y: a.y - w * 5, width: w * 10, height: w * 10))
          .fill()
      }
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: w * (step ? 5.6 : 6), weight: .semibold),
        .foregroundColor: step ? NSColor.white : color,
      ]
      let size = (label as NSString).size(withAttributes: attrs)
      (label as NSString).draw(
        at: step ? CGPoint(x: a.x - size.width / 2, y: a.y - size.height / 2) : a,
        withAttributes: attrs)
      return
    case .highlight:
      color.withAlphaComponent(0.33).setFill()
      rect.fill()
      return
    case .ellipse: path = NSBezierPath(ovalIn: rect)
    case .rectangle, .spotlight, .crop:
      path = NSBezierPath(rect: rect)
      if kind == .crop { path.setLineDash([5, 4], count: 2, phase: 0) }
    case .line, .arrow, .pen:
      path.move(to: a)
      for point in points.dropFirst() { path.line(to: frame.point(point)) }
      if kind == .arrow {
        let angle = atan2(b.y - a.y, b.x - a.x)
        for direction in [angle - 0.55, angle + 0.55] {
          path.move(to: b)
          path.line(to: CGPoint(x: b.x - w * 5 * cos(direction), y: b.y - w * 5 * sin(direction)))
        }
      }
    }
    path.lineJoinStyle = .round
    path.lineCapStyle = .round
    path.lineWidth = w
    path.stroke()
  }
}
struct Artwork: Codable, Equatable {
  static let ci = CIContext(options: [.cacheIntermediates: false])
  var marks: [Mark] = []
  var crop: CGRect = unitSquare

  private static let spotlightLUTs: (dim: [Pixel_8], alpha: [Pixel_8]) = {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
      data: nil, width: 256, height: 2, bitsPerComponent: 8, bytesPerRow: 256 * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let ptr = ctx.data!.assumingMemoryBound(to: UInt8.self)
    for v in 0..<256 {
      let o0 = v * 4
      ptr[o0 + 0] = UInt8(v)
      ptr[o0 + 1] = UInt8(v)
      ptr[o0 + 2] = UInt8(v)
      ptr[o0 + 3] = 255
      let o1 = 256 * 4 + v * 4
      ptr[o1 + 0] = 0
      ptr[o1 + 1] = 0
      ptr[o1 + 2] = 0
      ptr[o1 + 3] = UInt8(v)
    }
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.33))
    ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 2))
    var dim = [Pixel_8](repeating: 0, count: 256)
    var alpha = [Pixel_8](repeating: 0, count: 256)
    for v in 0..<256 {
      dim[v] = ptr[v * 4]
      alpha[v] = ptr[256 * 4 + v * 4 + 3]
    }
    return (dim, alpha)
  }()

  private struct PixelRect {
    let x0: Int
    let y0: Int
    let x1: Int
    let y1: Int
  }

  private static func pixelAlignedRect(_ r: CGRect) -> PixelRect? {
    let minX = r.minX
    let minY = r.minY
    let maxX = r.maxX
    let maxY = r.maxY
    guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nil }
    let rx0 = minX.rounded()
    let ry0 = minY.rounded()
    let rx1 = maxX.rounded()
    let ry1 = maxY.rounded()
    guard abs(minX - rx0) < 1e-6, abs(minY - ry0) < 1e-6,
      abs(maxX - rx1) < 1e-6, abs(maxY - ry1) < 1e-6
    else { return nil }
    return PixelRect(x0: Int(rx0), y0: Int(ry0), x1: Int(rx1), y1: Int(ry1))
  }

  @discardableResult
  static func dimSpotlightsVImage(
    _ spots: [Mark], in frame: CGRect, visible: CGRect, ctx: CGContext
  ) -> Bool {
    guard let basePtr = ctx.data,
      ctx.bitsPerComponent == 8,
      ctx.bitsPerPixel == 32,
      ctx.alphaInfo == .premultipliedLast,
      ctx.colorSpace?.name == CGColorSpace.sRGB,
      ctx.ctm.isIdentity
    else { return false }
    let byteOrder = ctx.bitmapInfo.intersection(.byteOrderMask)
    guard byteOrder == [] || byteOrder == .byteOrder32Big else { return false }

    let ctxW = ctx.width
    let ctxH = ctx.height
    let ctxBounds = CGRect(x: 0, y: 0, width: ctxW, height: ctxH)
    let clipBox = ctx.boundingBoxOfClipPath
    guard clipBox.isInfinite || clipBox.standardized == ctxBounds else { return false }

    let clippedVisible = visible.standardized.intersection(ctxBounds)
    guard !clippedVisible.isNull, !clippedVisible.isEmpty,
      let vis = pixelAlignedRect(clippedVisible)
    else { return false }

    var holes = [PixelRect]()
    holes.reserveCapacity(spots.count)
    for spot in spots {
      let hole = spot.bounds(frame).intersection(clippedVisible)
      guard !hole.isNull, !hole.isEmpty else { continue }
      guard let pr = pixelAlignedRect(hole) else { return false }
      if pr.x1 > pr.x0 && pr.y1 > pr.y0 {
        holes.append(pr)
      }
    }

    var ys = [Int]()
    ys.reserveCapacity(2 + holes.count * 2)
    ys.append(vis.y0)
    ys.append(vis.y1)
    for h in holes {
      ys.append(h.y0)
      ys.append(h.y1)
    }
    ys.sort()
    var uniqueCount = 0
    for y in ys {
      if uniqueCount == 0 || ys[uniqueCount - 1] != y {
        ys[uniqueCount] = y
        uniqueCount += 1
      }
    }

    let bpr = ctx.bytesPerRow
    let luts = spotlightLUTs
    var activeIntervals = [(Int, Int)]()
    activeIntervals.reserveCapacity(holes.count)
    var rects = [(x: Int, memY: Int, w: Int, h: Int)]()
    rects.reserveCapacity(uniqueCount * 2)
    var totalPixels = 0

    for i in 0..<(uniqueCount - 1) {
      let y0 = ys[i]
      let y1 = ys[i + 1]
      guard y1 > y0 else { continue }

      activeIntervals.removeAll(keepingCapacity: true)
      for h in holes where h.y0 <= y0 && h.y1 >= y1 {
        activeIntervals.append((h.x0, h.x1))
      }
      activeIntervals.sort { $0.0 < $1.0 }

      let memY = ctxH - y1
      let bandHeight = y1 - y0
      var cursor = vis.x0
      for (hx0, hx1) in activeIntervals {
        if hx0 > cursor {
          let spanW = hx0 - cursor
          rects.append((cursor, memY, spanW, bandHeight))
          totalPixels += spanW * bandHeight
        }
        if hx1 > cursor { cursor = hx1 }
      }
      if cursor < vis.x1 {
        let spanW = vis.x1 - cursor
        rects.append((cursor, memY, spanW, bandHeight))
        totalPixels += spanW * bandHeight
      }
    }

    guard !rects.isEmpty else { return true }

    return luts.dim.withUnsafeBufferPointer { dimBuf -> Bool in
      luts.alpha.withUnsafeBufferPointer { alphaBuf -> Bool in
        guard let dimPtr = dimBuf.baseAddress, let alphaPtr = alphaBuf.baseAddress else {
          return false
        }
        if totalPixels < 262_144 {
          for r in rects {
            let ptr = basePtr.advanced(by: r.memY * bpr + r.x * 4)
            var buf = vImage_Buffer(
              data: ptr,
              height: vImagePixelCount(r.h),
              width: vImagePixelCount(r.w),
              rowBytes: bpr
            )
            if vImageTableLookUp_ARGB8888(
              &buf, &buf, dimPtr, dimPtr, dimPtr, alphaPtr, vImage_Flags(kvImageDoNotTile)
            ) != kvImageNoError {
              return false
            }
          }
          return true
        }

        // Partition disjoint exterior rectangles into ~512K-pixel tiles and run
        // a single parallel pass with kvImageDoNotTile to avoid per-strip barriers.
        var tasks = [(x: Int, memY: Int, w: Int, h: Int)]()
        tasks.reserveCapacity(rects.count * 2)
        let targetTilePixels = 524_288
        for r in rects {
          let rowsPerTile = max(1, targetTilePixels / max(1, r.w))
          var curY = r.memY
          let endY = r.memY + r.h
          while curY < endY {
            let tileH = min(rowsPerTile, endY - curY)
            tasks.append((r.x, curY, r.w, tileH))
            curY += tileH
          }
        }
        var errors = [vImage_Error](repeating: kvImageNoError, count: tasks.count)
        errors.withUnsafeMutableBufferPointer { errBuf in
          guard let errPtr = errBuf.baseAddress else { return }
          tasks.withUnsafeBufferPointer { taskBuf in
            guard let taskPtr = taskBuf.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: tasks.count) { idx in
              let t = taskPtr[idx]
              let ptr = basePtr.advanced(by: t.memY * bpr + t.x * 4)
              var buf = vImage_Buffer(
                data: ptr,
                height: vImagePixelCount(t.h),
                width: vImagePixelCount(t.w),
                rowBytes: bpr
              )
              errPtr[idx] = vImageTableLookUp_ARGB8888(
                &buf, &buf, dimPtr, dimPtr, dimPtr, alphaPtr, vImage_Flags(kvImageDoNotTile)
              )
            }
          }
        }
        return errors.allSatisfy { $0 == kvImageNoError }
      }
    }
  }

  // Each clip removes one bright window from the dimmed area. Overlapping
  // windows stay bright, and the surrounding image is darkened exactly once.
  static func drawSpotlights(
    _ marks: [Mark], in frame: CGRect, visible: CGRect, factor: CGFloat = 1
  ) {
    let spots = marks.filter {
      $0.kind == .spotlight && !$0.box.isEmpty && $0.bounds(frame).intersects(visible)
    }
    guard !spots.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
    if !dimSpotlightsVImage(spots, in: frame, visible: visible, ctx: ctx) {
      ctx.saveGState()
      for spot in spots {
        ctx.addRect(visible)
        ctx.addRect(spot.bounds(frame).intersection(visible))
        ctx.clip(using: .evenOdd)
      }
      ctx.setFillColor(CGColor(gray: 0, alpha: 0.33))
      ctx.fill(visible)
      ctx.restoreGState()
    }
    for spot in spots { spot.draw(frame, factor: factor) }
  }
  func render(_ base: CGImage, ignoringCrop: Bool = false) throws -> CGImage {
    let frame = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    var output = base
    if !marks.isEmpty {
      guard
        let ctx = CGContext(
          data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Problem("Image too large to edit.") }
      ctx.draw(base, in: frame)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      defer { NSGraphicsContext.restoreGraphicsState() }
      for m in marks where m.kind != .spotlight {
        m.draw(frame, source: m.kind.hides ? ctx.makeImage() : nil)
      }
      let visible =
        ignoringCrop
        ? frame
        : CGRect(
          origin: frame.point(crop.origin),
          size: CGSize(width: frame.width * crop.width, height: frame.height * crop.height))
      Self.drawSpotlights(marks, in: frame, visible: visible)
      guard let result = ctx.makeImage() else { throw Problem("Could not render your edits.") }
      output = result
    }
    if !ignoringCrop && crop != unitSquare {
      guard let clipped = output.cropping(to: crop.imagePixels(in: output)) else {
        throw Problem("Select a larger crop area.")
      }
      output = clipped
    }
    return output
  }
}
enum Raster {
  static func load(_ url: URL, maxDimension: Int? = nil) throws -> CGImage {
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 100_000_000 / height,
      let result = CGImageSourceCreateThumbnailAtIndex(
        file, 0,
        [
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: maxDimension ?? max(width, height),
        ] as CFDictionary)
    else { throw Problem("Choose a readable image up to 100 megapixels.") }
    return result
  }
  static func encode(_ img: CGImage, jpeg: CGFloat? = nil) throws -> Data {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        data, (jpeg == nil ? UTType.png : .jpeg).identifier as CFString, 1, nil)
    else { throw Problem("No image encoder available.") }
    var options: [CFString: Any] = [:]
    if let jpeg { options[kCGImageDestinationLossyCompressionQuality] = jpeg }
    CGImageDestinationAddImage(dest, img, options as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Problem("Could not encode capture.") }
    return data as Data
  }
  static func recognize(_ img: CGImage) throws -> String {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: img).perform([req])
    return req.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
      ?? ""
  }
}
