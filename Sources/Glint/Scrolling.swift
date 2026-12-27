import ScreenCaptureKit
import SwiftUI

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

  // Similar rows can differ by only one digit. Verify full-resolution
  // pixels before accepting an offset. Ignore only the scrollbar gutter.
  private func agrees(_ next: Stripes, shift: Int, trim: Int) -> Bool {
    guard let a = native.data, let b = next.native.data else { return false }
    let bytes = native.bytesPerRow
    let length = (native.width - min(20, native.width / 30)) * 4
    var y = trim
    while y < height - trim - shift {
      if memcmp(a.advanced(by: (y + shift) * bytes), b.advanced(by: y * bytes), length) != 0 {
        return false
      }
      y += 1
    }
    return true
  }

  func displacement(to next: Stripes) -> Int? {
    let trim = height / 10
    let limit = height * 3 / 5
    let columns = stride - 8
    var match: Int?
    if agrees(next, shift: 0, trim: 0) { return 0 }
    // Compare across the whole common band. Reject early once even the
    // best possible remaining match would be outside our noise budget.
    for delta in 1...limit {
      let end = height - trim - delta
      let step = max(1, (end - trim) / 88)
      let count = (end - trim + step - 1) / step * columns
      var mismatch = 0
      var detail = 0
      var row = trim
      let threshold = count
      while row < end && mismatch <= threshold {
        let a = (row + delta) * stride
        let b = row * stride
        for col in 3..<(stride - 5) {
          let value = Int(rows[a + col])
          mismatch += abs(value - Int(next.rows[b + col]))
          detail += abs(value - Int(rows[a + col - stride]))
        }
        row += step
      }
      guard mismatch <= threshold, detail > count / 10, agrees(next, shift: delta, trim: trim)
      else { continue }
      if match != nil { return nil }
      match = delta
    }
    return match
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
    guard let shift = last.displacement(to: next) else { return .unmatched }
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
      throw Problem("Glint ran out of room for another section.")
    }
    // Cut in the middle of the match to discard both fixed edges.
    c.interpolationQuality = .none
    c.draw(image, in: CGRect(x: 0, y: shift, width: w, height: image.height))
    c.clip(to: CGRect(x: 0, y: 0, width: w, height: (frame.height + shift) / 2))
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
  private var active = true
  @Published private(set) var finishing = false
  @Published var status = "Scroll down slowly, half a page at a time."
  @Published var height: Int
  @Published var preview: CGImage
  @Published var warning = false
  private let complete: (CGImage?) -> Void
  init(first: CGImage, complete: @escaping (CGImage?) -> Void) throws {
    join = try ScrollJoin(first)
    height = first.height
    preview = first
    self.complete = complete
  }
  func show(on screen: NSScreen, region: Region, read: @escaping () async throws -> CGImage) {
    let p = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
      backing: .buffered, defer: false)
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
    start(read)
  }
  func bringForward() { panel?.orderFrontRegardless() }
  // Wait for the next scheduled sample so a last scroll just before the
  // click is included. Never commit an unmatched section silently.
  func requestFinish() {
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
          let frame = try await read()
          try Task.checkCancellation()
          guard let self, active else { return }
          let more = accept(frame)
          if finishing {
            finishing = false
            if !warning {
              finish(true)
              return
            }
          }
          if !more { return }
        } catch is CancellationError { return } catch {
          guard let self, active else { return }
          self.finishing = false
          self.warning = true
          self.status = "Capture stopped. Keep the last good section or cancel."
          return
        }
      }
    }
  }
  @discardableResult func accept(_ frame: CGImage) -> Bool {
    guard active else { return false }
    do {
      switch try join.append(frame) {
      case .appended:
        height = join.output.height
        preview = join.output
        status = "\(join.count) sections joined · Scroll or finish."
        warning = false
      case .unchanged:
        if warning {
          status = "Back in place. Scroll down a little."
          warning = false
        }
      case .unmatched:
        status = "No clear overlap. Scroll back up a little."
        warning = true
      case .full:
        status = "Size limit reached. Finish to keep these sections."
        warning = true
        return false
      }
      return true
    } catch {
      status = error.localizedDescription
      warning = true
      return false
    }
  }
  func finish(_ save: Bool) {
    guard active else { return }
    active = false
    task?.cancel()
    task = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    complete(save ? join.output : nil)
  }
}

struct ScrollBar: View {
  @ObservedObject var session: ScrollSession
  var body: some View {
    HStack(spacing: 12) {
      Image(decorative: session.preview, scale: 1).resizable().scaledToFit().frame(
        width: 50, height: 82)
      VStack(alignment: .leading, spacing: 6) {
        Text("Scrolling screenshot   ·   \(session.height) px").font(.headline).monospacedDigit()
        Text(session.status).font(.callout).foregroundStyle(
          session.warning ? Color.orange : Color.secondary
        )
        .frame(width: 265, height: 32, alignment: .leading)
        HStack {
          Button("Cancel") { session.finish(false) }
          Spacer()
          Button(session.warning ? "Keep last match" : "Finish") { session.requestFinish() }
            .disabled(session.finishing)
            .buttonStyle(PrimaryAction())
        }
      }
    }.padding(14).frame(width: 360)
  }
}
