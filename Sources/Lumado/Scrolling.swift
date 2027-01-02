import ScreenCaptureKit
import SwiftUI

/// Lightweight numeric-only diagnostic log for scrolling alignment (no images or text).
enum ScrollDiagnostics {
  private static let logURL: URL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Lumado-scroll.log")

  static func reset(_ line: String) {
    #if DEBUG
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
    #endif
    let text = "\(Date().ISO8601Format()) \(line)\n"
    try? FileManager.default.createDirectory(
      at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: logURL, atomically: true, encoding: .utf8)
  }

  static func log(_ line: String) {
    #if DEBUG
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
    #endif
    let entry = "\(Date().ISO8601Format()) \(line)\n"
    guard let data = entry.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: logURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? data.write(to: logURL)
    }
  }
}

/// Match at native vertical resolution. Ignore the scrollbar and fixed headers.
/// Equal matches at distinct offsets are unsafe (tables of identical rows).
private struct Stripes {
  let rows: [UInt8]
  let native: CGContext
  let stride = 80
  let height: Int
  init(_ image: CGImage) throws {
    height = image.height
    guard
      let rgba = CGContext(
        data: nil, width: image.width, height: height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Problem("Could not verify the overlap.") }
    rgba.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: height))
    native = rgba
    guard
      let c = CGContext(
        data: nil, width: stride, height: height, bitsPerComponent: 8,
        bytesPerRow: stride, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let data = c.data
    else { throw Problem("Could not read the scrolling area.") }
    c.interpolationQuality = .medium
    c.draw(image, in: CGRect(x: 0, y: 0, width: stride, height: height))
    rows = Array(
      UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: stride * height))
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

  private func seam(_ next: Stripes, shift: Int, trim: Int) -> Int? {
    guard let a = native.data, let b = next.native.data else { return nil }
    // Exclude macOS Retina overlay scrollbars (up to ~24-28pt = 48-56px on 2x displays).
    let width = native.width - min(56, native.width / 16)
    let bytes = native.bytesPerRow
    let band = height - 2 * trim - shift
    let side = min(64, width / 10, height / 10)
    var patches = [Patch]()
    var oldEdges = 0
    var newEdges = 0
    var remainingPixels = width * band / 50
    var remainingRows = band / 4
    for y in trim..<(trim + band) {
      let old = a.advanced(by: (y + shift) * bytes)
      let new = b.advanced(by: y * bytes)
      if memcmp(old, new, width * 4) == 0 { continue }
      remainingRows -= 1
      guard remainingRows >= 0 else { return nil }
      let lhs = old.assumingMemoryBound(to: UInt32.self)
      let rhs = new.assumingMemoryBound(to: UInt32.self)
      let oldAtNewRow = a.advanced(by: y * bytes).assumingMemoryBound(to: UInt32.self)
      let newAtOldRow = b.advanced(by: (y + shift) * bytes).assumingMemoryBound(to: UInt32.self)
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

  private func softSeam(_ next: Stripes, shift: Int, trim: Int) -> (seam: Int, meanDiff: Double)? {
    guard let a = native.data, let b = next.native.data else { return nil }
    // Exclude macOS Retina overlay scrollbars (standard & hover-expanded up to ~28pt).
    let width = native.width - min(56, native.width / 16)
    let bytes = native.bytesPerRow
    let band = height - 2 * trim - shift
    guard width > 4, band > 16 else { return nil }
    let side = min(64, width / 10, height / 10)
    var patches = [Patch]()
    var oldEdges = 0
    var newEdges = 0
    var remainingHardPixels = width * band / 80
    var remainingHardRows = max(8, band / 6)
    var totalChannelDiff: Int64 = 0
    var totalEdgeDiff: Int64 = 0
    @inline(__always) func maxRGBDiff(_ p1: UInt32, _ p2: UInt32) -> Int {
      let dr = abs(Int(p1 & 0xFF) - Int(p2 & 0xFF))
      let dg = abs(Int((p1 >> 8) & 0xFF) - Int((p2 >> 8) & 0xFF))
      let db = abs(Int((p1 >> 16) & 0xFF) - Int((p2 >> 16) & 0xFF))
      return max(dr, max(dg, db))
    }
    for y in trim..<(trim + band) {
      let old = a.advanced(by: (y + shift) * bytes)
      let new = b.advanced(by: y * bytes)
      if memcmp(old, new, width * 4) == 0 { continue }
      let lhs = old.assumingMemoryBound(to: UInt32.self)
      let rhs = new.assumingMemoryBound(to: UInt32.self)
      let rhsUp = y > 0 ? b.advanced(by: (y - 1) * bytes).assumingMemoryBound(to: UInt32.self) : rhs
      let rhsDown =
        y + 1 < height ? b.advanced(by: (y + 1) * bytes).assumingMemoryBound(to: UInt32.self) : rhs
      let oldAtNewRow = a.advanced(by: y * bytes).assumingMemoryBound(to: UInt32.self)
      let newAtOldRow = b.advanced(by: (y + shift) * bytes).assumingMemoryBound(to: UInt32.self)
      var rowHasHard = false
      var prevLuma1 = 0
      var prevLuma2 = 0
      for x in 0..<width {
        let p1 = lhs[x]
        let p2 = rhs[x]
        let r1 = Int(p1 & 0xFF)
        let g1 = Int((p1 >> 8) & 0xFF)
        let b1 = Int((p1 >> 16) & 0xFF)
        let r2 = Int(p2 & 0xFF)
        let g2 = Int((p2 >> 8) & 0xFF)
        let b2 = Int((p2 >> 16) & 0xFF)
        let luma1 = (r1 + g1 + b1) / 3
        let luma2 = (r2 + g2 + b2) / 3
        if x > 0 {
          totalEdgeDiff += Int64(abs((luma1 - prevLuma1) - (luma2 - prevLuma2)))
        }
        prevLuma1 = luma1
        prevLuma2 = luma2
        guard p1 != p2 else { continue }
        let dr = abs(r1 - r2)
        let dg = abs(g1 - g2)
        let db = abs(b1 - b2)
        totalChannelDiff += Int64(dr + dg + db)
        let maxDiff = max(dr, max(dg, db))
        // Tolerate smooth viewport gradients (e.g. Apple Messages blue bubbles),
        // macOS vibrancy, and subpixel anti-aliasing on shifted tints, while
        // still catching sharp text/digit or content mismatches.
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
    let meanDiff = Double(totalChannelDiff) / Double(width * band * 3)
    let meanEdgeDiff = Double(totalEdgeDiff) / Double((width - 1) * band)
    guard meanDiff <= 14.0, meanEdgeDiff <= 4.0 else {
      ScrollDiagnostics.log(
        String(format: "softSeam shift=%d reject=mean meanDiff=%.2f edgeDiff=%.2f", shift, meanDiff, meanEdgeDiff))
      return nil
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

  private func softAlignment(to next: Stripes, trim: Int, limit: Int) -> (shift: Int, seam: Int)? {
    let columns = (stride - 10) / 2
    var scores = [(delta: Int, score: Double)]()
    scores.reserveCapacity(limit + 1)
    rows.withUnsafeBufferPointer { lhs in
      next.rows.withUnsafeBufferPointer { rhs in
        guard let aBase = lhs.baseAddress, let bBase = rhs.baseAddress else { return }
        for delta in 0...limit {
          let end = height - trim - delta
          guard end > trim + 16 else { continue }
          let step = max(1, (end - trim) / 40)
          var samples = 0
          var sumRaw = 0
          var sumEdge = 0
          var detail = 0
          var row = trim
          while row < end {
            let a = (row + delta) * stride
            let b = row * stride
            var col = 4
            while col < stride - 6 {
              let v1 = Int(aBase[a + col])
              let v2 = Int(bBase[b + col])
              sumRaw += abs(v1 - v2)
              // Horizontal gradient cancels smooth vertical viewport shading (e.g. Messages).
              let dx1 = v1 - Int(aBase[a + col - 1])
              let dx2 = v2 - Int(bBase[b + col - 1])
              sumEdge += abs(dx1 - dx2)
              detail += abs(v1 - Int(aBase[a + col - stride]))
              col += 2
            }
            samples += 1
            row += step
          }
          guard samples > 0, detail > samples * columns / 10 else { continue }
          let denom = Double(samples * columns)
          let score = (Double(sumEdge) + 0.35 * Double(sumRaw)) / denom
          scores.append((delta, score))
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
        String(format: "softAlign reject=bestScore bestDelta=%d bestScore=%.2f", scores[0].delta, bestScore))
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
      for candidate in lo...hi {
        if let result = softSeam(next, shift: candidate, trim: trim) {
          if bestForPeak == nil || result.meanDiff < bestForPeak!.meanDiff {
            bestForPeak = (candidate, result.seam, result.meanDiff)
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
        String(format: "softAlign reject=noSeam bestDelta=%d bestScore=%.2f peaks=%d", scores[0].delta, bestScore, peaks.count))
      return nil
    }
    return (verified.shift, verified.shift == 0 ? 0 : verified.seam)
  }

  func alignment(to next: Stripes) -> (shift: Int, seam: Int)? {
    let trim = height / 10
    let limit = height * 3 / 5
    let columns = stride - 8
    var match: (shift: Int, seam: Int)?
    if seam(next, shift: 0, trim: 0) != nil { return (0, 0) }
    // A pointer can spoil several samples. Require matching detail in
    // unaffected rows, then verify every native row in the common band.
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
        var edges = 0
        for col in 3..<(stride - 5) {
          let value = Int(rows[a + col])
          if value != Int(next.rows[b + col]) {
            remaining -= 1
            edges = 0
            break
          }
          edges += abs(value - Int(rows[a + col - stride]))
        }
        detail += edges
        row += step
      }
      guard remaining >= 0, detail > samples * columns / 10,
        let cut = seam(next, shift: delta, trim: trim)
      else { continue }
      if match != nil { return nil }
      match = (delta, cut)
    }
    if let match { return match }
    return softAlignment(to: next, trim: trim, limit: limit)
  }
}

struct ScrollJoin {
  enum Change: Equatable {
    case appended(Int)
    case unchanged, unmatched, full
  }
  private var last: Stripes
  private var image: CGImage
  let limit: Int
  private(set) var count = 1
  var output: CGImage { image }
  init(_ frame: CGImage, pixelBudget: Int = 36_000_000) throws {
    limit = min(24000, pixelBudget / frame.width)
    guard frame.width >= 96, frame.height >= 120, frame.height < limit else {
      throw Problem("Select a scrolling area at least 96 × 120 pixels and under 36 megapixels.")
    }
    image = frame
    last = try Stripes(frame)
  }
  mutating func append(_ frame: CGImage) throws -> Change {
    guard image.width == frame.width, last.height == frame.height else { return .unmatched }
    let next = try Stripes(frame)
    guard let (shift, cut) = last.alignment(to: next) else { return .unmatched }
    guard shift > 0 else { return .unchanged }
    let h = image.height + shift
    let w = image.width
    guard h <= limit else { return .full }
    guard
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      throw Problem("Lumado ran out of room for another section.")
    }
    c.interpolationQuality = .none
    c.draw(image, in: CGRect(x: 0, y: shift, width: w, height: image.height))
    c.clip(to: CGRect(x: 0, y: 0, width: w, height: frame.height - cut))
    c.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: frame.height))
    guard let result = c.makeImage() else { throw Problem("Couldn’t join this section.") }
    image = result
    last = next
    count += 1
    return .appended(shift)
  }
}

@MainActor final class ScrollSession: ObservableObject {
  private var join: ScrollJoin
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
  @Published var preview: CGImage
  @Published private(set) var liveStrip: CGImage
  @Published private(set) var sectionCount = 1
  @Published private(set) var scrollPulse = 0
  @Published var warning = false
  private let complete: (CGImage?) -> Void

  static func previewStrip(from image: CGImage, aspectRatio: CGFloat = 84.0 / 96.0) -> CGImage {
    let targetHeight = max(1, Int((CGFloat(image.width) / aspectRatio).rounded()))
    guard image.height > targetHeight else { return image }
    let crop = CGRect(
      x: 0, y: image.height - targetHeight, width: image.width, height: targetHeight)
    return image.croppedDetached(to: crop) ?? image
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
    join = try ScrollJoin(first)
    height = first.height
    preview = first
    liveStrip = Self.previewStrip(from: first)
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
          let more = accept(frame)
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
  @discardableResult func accept(_ frame: CGImage) -> Bool {
    guard active else { return false }
    do {
      var change = try join.append(frame)
      // The pre-selection `first` snapshot is captured while Lumado is active and
      // the target window is still inactive. If the very first live frame after
      // activating the target window changed appearance before any scroll began,
      // adopt it as the clean active-window baseline instead of aborting auto-scroll.
      if !syncedInitialFrame {
        syncedInitialFrame = true
        if change == .unmatched, automatic, join.count == 1, !waitingForMotion,
          let refreshed = try? ScrollJoin(frame)
        {
          ScrollDiagnostics.log(
            "rebaseline first live active frame \(frame.width)x\(frame.height)")
          join = refreshed
          height = join.output.height
          preview = join.output
          liveStrip = Self.previewStrip(from: join.output)
          change = .unchanged
        }
      }
      ScrollDiagnostics.log(
        "accept frame=\(frame.width)x\(frame.height) change=\(change) count=\(join.count) auto=\(automatic) wait=\(waitingForMotion)"
      )
      switch change {
      case .appended:
        height = join.output.height
        preview = join.output
        liveStrip = Self.previewStrip(from: join.output)
        sectionCount = join.count
        scrollPulse += 1
        status =
          automatic
          ? "Auto-scrolling… \(join.count) sections joined."
          : "\(join.count) sections joined. Scroll or choose Done."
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
      advance(after: change)
      return active
    } catch {
      automatic = false
      driver?.cancel()
      status = error.localizedDescription
      warning = true
      return false
    }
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
    complete(save ? join.output : nil)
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
          withAnimation(.easeInOut(duration: 0.2)) { badgePulse = false }
        }
      }
  }
}
