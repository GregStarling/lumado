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
      guard let clipped = output.cropping(to: crop.imagePixels(in: output)) else {
        throw Problem("Select a larger crop area.")
      }
      output = clipped
    }
    return output
  }
}
enum Raster {
  static let maxPixels = 100_000_000
  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let pngIENDChunk: [UInt8] = [
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]
  private static let maxPreIDATChunks = 64

  private static func decodeImageSource(_ file: CGImageSource, maxDimension: Int?) throws -> CGImage
  {
    guard
      let props = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maxPixels / height,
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

  static func load(_ url: URL, maxDimension: Int? = nil) throws -> CGImage {
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw Problem("Choose a readable image up to 100 megapixels.")
    }
    return try decodeImageSource(file, maxDimension: maxDimension)
  }

  static func load(_ data: Data, maxDimension: Int? = nil) throws -> CGImage {
    guard let file = CGImageSourceCreateWithData(data as CFData, nil) else {
      throw Problem("Choose a readable image up to 100 megapixels.")
    }
    return try decodeImageSource(file, maxDimension: maxDimension)
  }

  private static func isValidChunkType(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Bool {
    func isLetter(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
    return isLetter(b0) && isLetter(b1) && isLetter(b2) && isLetter(b3)
  }

  private static func validatePNGStructure(
    totalSize: UInt64, readAt: (_ offset: UInt64, _ count: Int) -> [UInt8]?
  ) -> Bool {
    guard totalSize >= 45,
      let sig = readAt(0, 8), sig == pngSignature,
      let tail = readAt(totalSize - 12, 12), tail == pngIENDChunk
    else { return false }
    // Walk only pre-IDAT header chunks (catching missing IHDR, APNG acTL, and truncated
    // headers) without faulting in multi-megabyte IDAT payloads from disk.
    var offset: UInt64 = 8
    var hasIHDR = false
    var chunks = 0
    while offset + 12 <= totalSize - 12 {
      chunks += 1
      if chunks > maxPreIDATChunks { return false }
      guard let header = readAt(offset, 8) else { return false }
      let len =
        (UInt64(header[0]) << 24) | (UInt64(header[1]) << 16) | (UInt64(header[2]) << 8)
        | UInt64(header[3])
      let t0 = header[4]
      let t1 = header[5]
      let t2 = header[6]
      let t3 = header[7]
      guard isValidChunkType(t0, t1, t2, t3), len <= (totalSize - 12) - offset - 12 else {
        return false
      }
      if offset == 8 {
        guard t0 == 0x49, t1 == 0x48, t2 == 0x44, t3 == 0x52, len == 13 else { return false }  // IHDR
        hasIHDR = true
      } else if t0 == 0x61, t1 == 0x63, t2 == 0x54, t3 == 0x4C {
        return false  // acTL (animated APNG)
      } else if t0 == 0x49, t1 == 0x44, t2 == 0x41, t3 == 0x54 {
        return hasIHDR && len > 0  // First valid IDAT reached; IEND already verified at EOF
      } else if t0 == 0x49, t1 == 0x45, t2 == 0x4E, t3 == 0x44 {
        return false  // IEND before any IDAT
      }
      offset += 12 + len
    }
    return false
  }

  private static let allowedDirectCopyExifKeys: Set<CFString> = [
    kCGImagePropertyExifColorSpace,
    kCGImagePropertyExifPixelXDimension,
    kCGImagePropertyExifPixelYDimension,
  ]

  private static let allowedDirectCopyTIFFKeys: Set<CFString> = [
    kCGImagePropertyTIFFOrientation,
    kCGImagePropertyTIFFResolutionUnit,
    kCGImagePropertyTIFFXResolution,
    kCGImagePropertyTIFFYResolution,
  ]

  private static let forbiddenDirectCopyPNGKeys: Set<CFString> = [
    kCGImagePropertyPNGAuthor,
    kCGImagePropertyPNGComment,
    kCGImagePropertyPNGCopyright,
    kCGImagePropertyPNGCreationTime,
    kCGImagePropertyPNGDescription,
    kCGImagePropertyPNGDisclaimer,
    kCGImagePropertyPNGSoftware,
    kCGImagePropertyPNGSource,
    kCGImagePropertyPNGTitle,
    kCGImagePropertyPNGWarning,
  ]

  private static func validateDirectCopyablePNGSource(_ source: CGImageSource) -> Bool {
    guard CGImageSourceGetType(source) == UTType.png.identifier as CFString,
      CGImageSourceGetCount(source) == 1,
      CGImageSourceGetStatus(source) == .statusComplete,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int,
      let height = props[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= maxPixels / height
    else { return false }
    if let orientation = props[kCGImagePropertyOrientation] as? Int, orientation != 1 {
      return false
    }
    // Reject PNGs carrying private/identifying metadata so ingest falls back to
    // Raster.load + Raster.encode, which strips GPS/EXIF/TIFF/IPTC/text metadata.
    // Note: macOS ImageIO synthesizes basic geometry keys into {Exif} (ColorSpace,
    // PixelX/YDimension) and pHYs DPI keys into {TIFF} (X/YResolution, ResolutionUnit)
    // for ordinary PNGs; allow only those benign synthesized keys.
    if props[kCGImagePropertyGPSDictionary] != nil
      || props[kCGImagePropertyIPTCDictionary] != nil
      || props[kCGImagePropertyExifAuxDictionary] != nil
      || props[kCGImagePropertyMakerAppleDictionary] != nil
    {
      return false
    }
    if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
      exif.keys.contains(where: { !allowedDirectCopyExifKeys.contains($0) })
    {
      return false
    }
    if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
      if let orientation = tiff[kCGImagePropertyTIFFOrientation] as? Int, orientation != 1 {
        return false
      }
      if tiff.keys.contains(where: { !allowedDirectCopyTIFFKeys.contains($0) }) {
        return false
      }
    }
    if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
      png.keys.contains(where: { forbiddenDirectCopyPNGKeys.contains($0) })
    {
      return false
    }
    return true
  }

  /// Verify that a PNG file is a regular, single-frame, upright, structurally intact PNG
  /// within the pixel budget so it can be APFS-cloned without decoding and re-encoding.
  static func isDirectCopyablePNG(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let path = url.path
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 45 else {
      return false
    }
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    let validStructure = validatePNGStructure(totalSize: UInt64(st.st_size)) { offset, count in
      var buf = [UInt8](repeating: 0, count: count)
      let n = buf.withUnsafeMutableBytes { ptr -> ssize_t in
        pread(fd, ptr.baseAddress, count, off_t(offset))
      }
      return n == count ? buf : nil
    }
    guard validStructure, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return false
    }
    return validateDirectCopyablePNGSource(source)
  }

  /// Verify that in-memory PNG bytes (e.g. from the pasteboard) are a single-frame, upright,
  /// structurally intact PNG within the pixel budget so they can be stored without re-encoding.
  static func isDirectCopyablePNG(_ data: Data) -> Bool {
    let validStructure = data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
      return validatePNGStructure(totalSize: UInt64(raw.count)) { offset, count in
        let start = Int(offset)
        guard start + count <= raw.count else { return nil }
        return Array(UnsafeBufferPointer(start: base.advanced(by: start), count: count))
      }
    }
    guard validStructure, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      return false
    }
    return validateDirectCopyablePNGSource(source)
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
