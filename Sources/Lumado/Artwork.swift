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
  // Each clip removes one bright window from the dimmed area. Overlapping
  // windows stay bright, and the surrounding image is darkened exactly once.
  static func drawSpotlights(
    _ marks: [Mark], in frame: CGRect, visible: CGRect, factor: CGFloat = 1
  ) {
    let spots = marks.filter {
      $0.kind == .spotlight && !$0.box.isEmpty && $0.bounds(frame).intersects(visible)
    }
    guard !spots.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.saveGState()
    for spot in spots {
      ctx.addRect(visible)
      ctx.addRect(spot.bounds(frame).intersection(visible))
      ctx.clip(using: .evenOdd)
    }
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.33))
    ctx.fill(visible)
    ctx.restoreGState()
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
      guard let clipped = output.croppedDetached(to: crop.imagePixels(in: output)) else {
        throw Problem("Select a larger crop area.")
      }
      output = clipped
    }
    return output
  }
}
extension CGImage {
  /// Crop to `rect` and detach from the parent pixel buffer when the cropped
  /// region covers less than `detachAreaThreshold` of the source image area
  /// (or when the source row stride is already bloated from an earlier crop).
  ///
  /// CoreGraphics `CGImage.cropping(to:)` retains the entire parent `CGDataProvider`
  /// backing store, keeping both memory and off-region pixels alive. Materializing
  /// a tightly-sized buffer releases the parent immediately while preserving exact
  /// pixel values and color space.
  func croppedDetached(to rect: CGRect, detachAreaThreshold: Double = 0.75) -> CGImage? {
    guard let cropped = cropping(to: rect) else { return nil }
    let w = cropped.width
    let h = cropped.height
    guard w > 0, h > 0 else { return cropped }

    let sourceArea = Double(width) * Double(height)
    let croppedArea = Double(w) * Double(h)
    let areaSmall = sourceArea > 0 && croppedArea < sourceArea * detachAreaThreshold
    let strideBloated =
      cropped.bytesPerRow >= 1024 && cropped.bitsPerPixel > 0
      && Double(w * cropped.bitsPerPixel) < Double(cropped.bytesPerRow * 8) * detachAreaThreshold
    guard areaSmall || strideBloated else { return cropped }

    // Fast path: copy only the cropped rows into an owned tightly-packed buffer,
    // preserving exact pixels, colorSpace, bitmapInfo, bitsPerComponent, and bitsPerPixel.
    if !cropped.isMask,
      cropped.decode == nil,
      let colorSpace = cropped.colorSpace,
      cropped.bitsPerPixel > 0,
      cropped.bitsPerPixel % 8 == 0
    {
      let bytesPerPixel = cropped.bitsPerPixel / 8
      let (dstBytesPerRow, rowOverflow) = w.multipliedReportingOverflow(by: bytesPerPixel)
      let srcBytesPerRow = cropped.bytesPerRow
      if !rowOverflow, dstBytesPerRow > 0, srcBytesPerRow >= dstBytesPerRow {
        let (totalBytes, totalOverflow) = dstBytesPerRow.multipliedReportingOverflow(by: h)
        let (srcPrefix, mulOverflow) = srcBytesPerRow.multipliedReportingOverflow(by: h - 1)
        let (requiredSrcBytes, addOverflow) = srcPrefix.addingReportingOverflow(dstBytesPerRow)
        if !totalOverflow, !mulOverflow, !addOverflow, totalBytes > 0,
          let cfData = cropped.dataProvider?.data,
          CFDataGetLength(cfData) >= requiredSrcBytes,
          let srcBase = CFDataGetBytePtr(cfData),
          let dst = malloc(totalBytes)
        {
          if dstBytesPerRow == srcBytesPerRow {
            memcpy(dst, srcBase, totalBytes)
          } else {
            for row in 0..<h {
              memcpy(
                dst.advanced(by: row * dstBytesPerRow),
                srcBase.advanced(by: row * srcBytesPerRow),
                dstBytesPerRow)
            }
          }
          if let provider = CGDataProvider(
            dataInfo: nil,
            data: dst,
            size: totalBytes,
            releaseData: { _, ptr, _ in free(UnsafeMutableRawPointer(mutating: ptr)) }
          ) {
            if let detached = CGImage(
              width: w,
              height: h,
              bitsPerComponent: cropped.bitsPerComponent,
              bitsPerPixel: cropped.bitsPerPixel,
              bytesPerRow: dstBytesPerRow,
              space: colorSpace,
              bitmapInfo: cropped.bitmapInfo,
              provider: provider,
              decode: nil,
              shouldInterpolate: cropped.shouldInterpolate,
              intent: cropped.renderingIntent
            ) {
              return detached
            }
            // `provider` owns `dst` and invokes `releaseData` when released at scope exit.
          } else {
            free(dst)
          }
        }
      }
    }

    return cropped.materializeDetachedViaContext() ?? cropped
  }

  private func materializeDetachedViaContext() -> CGImage? {
    let rawSpace = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    let targetSpace = rawSpace.supportsOutput ? rawSpace : CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo: UInt32
    if targetSpace.model == .monochrome {
      bitmapInfo = CGImageAlphaInfo.none.rawValue
    } else if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
      bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
    } else {
      bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    }
    guard
      let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: targetSpace,
        bitmapInfo: bitmapInfo
      )
    else { return nil }
    ctx.interpolationQuality = .none
    ctx.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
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
