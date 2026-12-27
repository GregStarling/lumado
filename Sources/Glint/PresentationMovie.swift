@preconcurrency import AVFoundation
import AppKit
import CoreImage
import CoreText

struct PointerTrack {
  struct Sample {
    var time: Double
    var point: CGPoint?
    var click: Bool
  }
  var samples = [Sample]()
  private var down = false
  mutating func sample(
    time: Double, point: CGPoint, pressed: Bool, in area: CGRect, ignoring panel: CGRect?
  ) {
    let inside = area.contains(point) && panel?.contains(point) != true
    let location = inside ? area.relative(point) : nil
    let click = inside && pressed && !down
    down = pressed
    if click || samples.isEmpty || samples.last?.point != location {
      samples.append(Sample(time: time, point: location, click: click))
    }
  }

  static func joined(_ tracks: [PointerTrack], durations: [Double]) -> PointerTrack {
    var merged = PointerTrack()
    var offset = 0.0
    for (track, duration) in zip(tracks, durations) where duration.isFinite && duration > 0 {
      merged.samples.append(Sample(time: offset, point: nil, click: false))
      for var sample in track.samples where sample.time >= 0 && sample.time < duration {
        sample.time += offset
        merged.samples.append(sample)
      }
      offset += duration
    }
    return merged
  }

  func at(_ time: Double) -> Sample? {
    var a = 0
    var b = samples.count
    while a < b {
      let m = (a + b) / 2
      if samples[m].time > time { b = m } else { a = m + 1 }
    }
    return a > 0 ? samples[a - 1] : nil
  }
}

struct MovieStyle {
  var zoom = false
  var halo = false
  var active: Bool { zoom || halo }
}

struct Caption: Equatable {
  var start: Double
  var end: Double
  var text: String

  static func parse(_ input: String, duration: Double) throws -> [Caption] {
    let lines = input.split(whereSeparator: \.isNewline)
    guard !lines.isEmpty else { throw Problem("Add a caption first.") }
    var result = [Caption]()
    for (i, line) in lines.enumerated() {
      let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
      guard parts.count == 3, let start = Double(parts[0]), let end = Double(parts[1]),
        start.isFinite, end.isFinite, start >= (result.last?.end ?? 0), end > start,
        start < duration, end <= duration + 0.001,
        !parts[2].trimmingCharacters(in: .whitespaces).isEmpty,
        parts[2].count <= 84
      else {
        throw Problem(
          "Check line \(i+1). Use start and end seconds in order, within the clip, and up to 84 characters."
        )
      }
      result.append(Caption(start: start, end: end, text: String(parts[2])))
    }
    return result
  }

  var line: String {
    String(format: "%.3f %.3f ", locale: Locale(identifier: "en_US_POSIX"), start, end) + text
  }

  static func subtitles(_ cues: [Caption]) -> String {
    func stamp(_ value: Double) -> String {
      let ms = Int((value * 1000).rounded())
      return String(
        format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
    return cues.enumerated().map { i, cue in
      "\(i+1)\n\(stamp(cue.start)) --> \(stamp(cue.end))\n\(cue.text)\n"
    }.joined(separator: "\n")
  }

  static func readSubtitles(_ value: String, duration: Double) throws -> [Caption] {
    let invalid = Problem("Choose a UTF-8 SRT with numbered, timed captions.")
    func seconds(_ input: String) throws -> Double {
      let parts = input.split(whereSeparator: { ":,.".contains($0) })
      guard parts.count == 4, parts[3].count == 3, let h = Int(parts[0]), (0...999).contains(h),
        let m = Int(parts[1]), (0..<60).contains(m), let s = Int(parts[2]), (0..<60).contains(s),
        let ms = Int(parts[3]), (0..<1000).contains(ms)
      else { throw invalid }
      return Double(h * 3600 + m * 60 + s) + Double(ms) / 1000
    }
    let srt = value.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let lines = try srt.components(separatedBy: "\n\n").map { block -> String in
      let fields = block.components(separatedBy: "\n")
      guard fields.count >= 3, Int(fields[0]) != nil else { throw invalid }
      let range = fields[1].components(separatedBy: " --> ")
      guard range.count == 2 else { throw invalid }
      return try Caption(
        start: seconds(range[0]), end: seconds(range[1]),
        text: fields.dropFirst(2).joined(separator: " ")
      ).line
    }
    return try parse(lines.joined(separator: "\n"), duration: duration)
  }

  // Rasterize the current cue only. The cache is bounded independently of clip length.
  func raster(width: CGFloat, height: CGFloat) -> CIImage? {
    let maxWidth = floor(width * 0.88)
    let size = max(7, min(width / 26, height / 18))
    let inset = ceil(size * 0.45)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = .byCharWrapping
    var string = NSAttributedString()
    var box = CGRect.zero
    var fontSize = size
    repeat {
      string = NSAttributedString(
        string: text,
        attributes: [
          .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
          .foregroundColor: NSColor.white, .paragraphStyle: style,
        ])
      box =
        string.boundingRect(
          with: NSSize(width: maxWidth - 2 * inset, height: 1e5),
          options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).integral
      fontSize *= 0.9
    } while box.height > height * 0.30 && fontSize >= 6
    let w = Int(maxWidth)
    let h = Int(box.height + 2 * inset)
    guard w > 0, h > 0,
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.84))
    ctx.addPath(
      CGPath(
        roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: inset,
        cornerHeight: inset, transform: nil))
    ctx.fillPath()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    string.draw(
      with: CGRect(x: inset, y: inset, width: maxWidth - 2 * inset, height: box.height),
      options: [.usesLineFragmentOrigin, .usesFontLeading])
    guard let img = ctx.makeImage() else { return nil }
    return CIImage(cgImage: img)
  }
}

final class MovieRenderer: @unchecked Sendable {
  let track: PointerTrack
  let style: MovieStyle
  let cues: [Caption]
  // Blend from the actual viewport at each click, including when the user
  // clicks again while zooming or pans to a different part of the screen.
  private struct Motion {
    let start: Double
    let initial: CGAffineTransform
    let target: CGPoint?
    func viewport(_ time: Double) -> CGAffineTransform {
      let age = max(0, time - start)
      func ease(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
      }
      let blend = ease(age / 0.32)
      let hold = 1 - ease((age - 1.68) / 0.52)
      let amount = target == nil ? 0 : 0.52
      func mix(_ a: Double, _ b: Double) -> Double { (a * (1 - blend) + b * blend) * hold }
      let scale = 1 + mix(initial.a - 1, amount)
      return CGAffineTransform(
        a: scale, b: 0, c: 0, d: scale, tx: mix(initial.tx, -amount * (target?.x ?? 0)),
        ty: mix(initial.ty, -amount * (target?.y ?? 0)))
    }
  }
  private let motions: [Motion]
  private let cache = NSCache<NSString, CIImage>()
  init(track: PointerTrack, style: MovieStyle, cues: [Caption]) {
    self.track = track
    self.style = style
    self.cues = cues
    var path = [Motion]()
    if style.zoom {
      for sample in track.samples where sample.click || sample.point == nil {
        let previous = path.last?.viewport(sample.time) ?? .identity
        path.append(Motion(start: sample.time, initial: previous, target: sample.point))
      }
    }
    self.motions = path
    cache.countLimit = 4
  }

  func transform(at time: Double, in extent: CGRect) -> CGAffineTransform {
    guard let event = motions.last(where: { $0.start <= time }) else { return .identity }
    let v = event.viewport(time)
    return CGAffineTransform(
      a: v.a, b: 0, c: 0, d: v.d,
      tx: v.tx * extent.width + extent.minX * (1 - v.a),
      ty: v.ty * extent.height + extent.minY * (1 - v.d))
  }

  func frame(_ image: CIImage, at time: Double) throws -> CIImage {
    let bounds = image.extent
    let t = transform(at: time, in: bounds)
    var result = image.transformed(by: t).cropped(to: bounds)
    if style.halo, let location = track.at(time)?.point {
      let center = bounds.point(location).applying(t)
      let radius = max(10, min(bounds.width, bounds.height) * 0.034)
      let color = CIColor(red: 1, green: 0.8, blue: 0.10, alpha: 0.86)
      func disk(_ radius: CGFloat, _ color: CIColor) -> CIImage {
        CIFilter(
          name: "CIRadialGradient",
          parameters: [
            "inputCenter": CIVector(cgPoint: center),
            "inputRadius0": radius - 1, "inputRadius1": radius, "inputColor0": color,
            "inputColor1": CIColor.clear,
          ])!.outputImage!.cropped(to: bounds)
      }
      let edge = disk(radius, color).applyingFilter(
        "CISourceOutCompositing",
        parameters: [kCIInputBackgroundImageKey: disk(radius * 0.87, .white)])
      let fill = disk(radius, CIColor(red: 1, green: 0.86, blue: 0.1, alpha: 0.19))
      result = edge.composited(over: fill.composited(over: result))
    }
    if let cue = cues.first(where: { time >= $0.start && time < $0.end }) {
      let key = "\(bounds.width)-\(bounds.height)-\(cue.text)" as NSString
      guard
        let overlay = cache.object(forKey: key)
          ?? cue.raster(width: bounds.width, height: bounds.height)
      else { throw Problem("Couldn’t draw a caption.") }
      cache.setObject(overlay, forKey: key)
      result = overlay.transformed(
        by: CGAffineTransform(
          translationX: floor(bounds.midX - overlay.extent.midX),
          y: floor(bounds.minY + bounds.height * 0.065))
      ).composited(over: result)
    }
    return result.cropped(to: bounds)
  }

  func export(_ source: URL, to output: URL) async throws {
    try Task.checkCancellation()
    let asset = AVURLAsset(url: source)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    guard !FileManager.default.fileExists(atPath: output.path),
      let exporter = AVAssetExportSession(
        asset: asset, presetName: AVAssetExportPresetHighestQuality)
    else { throw Problem("Cannot make a presentation copy.") }
    let composition = try await AVVideoComposition.videoComposition(
      with: asset,
      applyingCIFiltersWithHandler: { [self] request in
        do {
          let result = try frame(request.sourceImage, at: request.compositionTime.seconds)
          request.finish(with: result, context: nil)
        } catch { request.finish(with: error) }
      })
    exporter.videoComposition = composition
    exporter.shouldOptimizeForNetworkUse = true
    exporter.metadata = []
    do {
      try await exporter.export(to: output, as: .mp4)
      try Task.checkCancellation()
      let exported = AVURLAsset(url: output)
      guard try await exported.load(.isPlayable),
        try await !exported.loadTracks(withMediaType: .video).isEmpty,
        try await exported.loadTracks(withMediaType: .audio).isEmpty == audio.isEmpty
      else { throw Problem("Could not verify the new movie.") }
    } catch {
      try? FileManager.default.removeItem(at: output)
      throw error
    }
  }
}
