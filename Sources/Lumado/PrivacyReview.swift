import SwiftUI
import Vision

struct Suggestion: Identifiable, Codable, Equatable {
  let id: UUID
  let category: String
  // Relative to the visible, already cropped raster, bottom-left.
  let rect: CGRect
  init(id: UUID = UUID(), category: String, rect: CGRect) {
    self.id = id
    self.category = category
    self.rect = rect
  }
  func mark(crop: CGRect, base: CGImage) -> Mark {
    let pixels = crop.imagePixels(in: base)
    let viewport = CGRect(
      x: pixels.minX / CGFloat(base.width), y: 1 - pixels.maxY / CGFloat(base.height),
      width: pixels.width / CGFloat(base.width), height: pixels.height / CGFloat(base.height))
    return Mark(
      kind: .redact,
      points: [viewport.point(rect.origin), viewport.point(CGPoint(x: rect.maxX, y: rect.maxY))])
  }
}

struct PrivacyScan {
  var text = ""
  var suggestions = [Suggestion]()
  private static let patterns = [
    ("Email", #"(?i)[\w.%+\-]+@\s*[\w.\-]+\.[a-z]{2,}"#),
    (
      "Phone",
      #"(?<!\d[ -])(?<!\d)(?:\+?\d{1,3}[\s.\-]?)?(?:\(\d{2,4}\)|\d{2,4})[\s.\-]?\d{3,4}[\s.\-]?\d{4}(?![ -]?\d)"#
    ),
    ("Card number", #"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)"#),
    ("IP address", #"(?<!\d)(?:\d{1,3}\.){3}\d{1,3}(?!\d)"#),
  ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

  static func matches(_ text: String) -> [(String, Range<String.Index>)] {
    patterns.flatMap { category, pattern in
      pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        match -> (String, Range<String.Index>)? in
        guard let range = Range(match.range, in: text) else { return nil }
        if category == "Card number" {
          let digits = text[range].compactMap(\.wholeNumberValue)
          let sum = digits.reversed().enumerated().reduce(0) { partial, pair in
            let n = pair.element * (pair.offset % 2 == 0 ? 1 : 2)
            return partial + (n > 9 ? n - 9 : n)
          }
          guard sum % 10 == 0, Set(digits).count > 1 else { return nil }
        }
        return (category, range)
      }
    }
  }

  static func read(_ image: CGImage) throws -> PrivacyScan {
    // Vision downsizes wide (>2600 px) or tall (>2300 px) inputs, which can
    // erode small glyphs like `@` in Retina UI/terminal fonts. Single-pass
    // up to 2600×2300 (including 1440p), and tile larger Retina/5K/scrolling
    // images with overlap so each core band owns the lines whose centers land
    // inside it without indexing boundary text twice.
    if image.height <= 2300 && image.width <= 2600 {
      return try tile(image, view: unitSquare, core: unitSquare)
    }
    var result = PrivacyScan()
    let h = CGFloat(image.height)
    let w = CGFloat(image.width)
    let bands = image.height > 2300 ? 1500 : image.height
    let columns = image.width > 2600 ? 2000 : image.width
    for first in stride(from: 0, to: image.height, by: bands) {
      let last = min(first + bands, image.height)
      let top = max(0, first - 140)
      let bottom = min(last + 140, image.height)
      for x in stride(from: 0, to: image.width, by: columns) {
        try Task.checkCancellation()
        let end = min(image.width, x + columns)
        let left = max(0, x - 320)
        let right = min(image.width, end + 320)
        let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        guard let section = image.cropping(to: rect) else {
          throw Problem("Couldn’t read the full page.")
        }
        let view = CGRect(
          x: rect.minX / w, y: 1 - CGFloat(bottom) / h, width: rect.width / w,
          height: rect.height / h)
        let core = CGRect(
          x: CGFloat(x - left) / rect.width, y: CGFloat(bottom - last) / rect.height,
          width: CGFloat(end - x) / rect.width, height: CGFloat(last - first) / rect.height)
        let band = try autoreleasepool { try tile(section, view: view, core: core) }
        if !band.text.isEmpty {
          if !result.text.isEmpty { result.text += "\n" }
          result.text += band.text
        }
        result.suggestions += band.suggestions
      }
    }
    return result
  }
  private static func tile(_ image: CGImage, view: CGRect, core: CGRect) throws -> PrivacyScan {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: image).perform([request])
    var scan = PrivacyScan()
    for line in request.results ?? [] {
      guard core.contains(CGPoint(x: line.boundingBox.midX, y: line.boundingBox.midY)),
        let candidate = line.topCandidates(1).first
      else { continue }
      if !scan.text.isEmpty { scan.text += "\n" }
      scan.text += candidate.string
      for (category, range) in matches(candidate.string) {
        let bounds = (try? candidate.boundingBox(for: range))?.boundingBox ?? line.boundingBox
        let padding = max(3 / CGFloat(image.height), line.boundingBox.height * 0.26)
        let rect = bounds.insetBy(
          dx: -padding * CGFloat(image.height) / CGFloat(image.width), dy: -padding
        )
        .intersection(unitSquare)
        if !rect.isEmpty {
          let mapped = CGRect(
            origin: view.point(rect.origin),
            size: CGSize(width: view.width * rect.width, height: view.height * rect.height))
          scan.suggestions.append(Suggestion(category: category, rect: mapped))
        }
      }
    }
    return scan
  }
}

extension Studio {
  var findings: [Suggestion] { selected.flatMap { scans[$0] } ?? [] }
  var reviewLabel: String {
    guard let id = selected else { return "Review privacy" }
    if scans[id] == nil {
      return indexingJobs[id] == nil ? "Retry privacy scan" : "Scanning locally…"
    }
    return findings.isEmpty
      ? "Review privacy"
      : "Review \(findings.count) possible private detail\(findings.count == 1 ? "" : "s")"
  }
  func review() {
    guard let item = current, item.image else { return }
    if preview == nil { guard ensureSelectedLoaded() else { return } }
    guard let preview else { return }
    if scans[item.id] == nil && indexingJobs[item.id] == nil { index(item, preview) }
    reviewing = true
  }
  func accept(_ selectedIDs: Set<UUID>) {
    guard let item = current else { return }
    if base == nil { guard ensureSelectedLoaded() else { return } }
    guard let base else { return }
    let chosen = findings.filter { selectedIDs.contains($0.id) }
    guard !chosen.isEmpty else { return }
    var art = item.art
    art.marks += chosen.map { $0.mark(crop: item.art.crop, base: base) }
    edit(art)
    if current?.art == art {
      reviewing = false
      notify("Redacted \(chosen.count) — undo to restore")
    }
  }
}

struct PrivacyReview: View {
  @ObservedObject var s: Studio
  var previewSpace: Namespace.ID?
  @State private var omitted = Set<UUID>()
  var chosen: Set<UUID> { Set(s.findings.map(\.id)).subtracting(omitted) }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Check private details").font(.system(size: 23, weight: .semibold, design: .rounded))
      Text("Check for anything the on-device scan may have missed.\n**Spotlight** only dims the background. **Redact** covers details with solid blocks.")
        .foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
      if let image = s.preview {
        GeometryReader { g in
          Image(decorative: image, scale: 1).resizable().scaledToFit().captureEdge()
            .overlay {
              GeometryReader { picture in
                let frame = CGRect(origin: .zero, size: picture.size)
                ForEach(Array(s.findings.enumerated()), id: \.element.id) { i, hit in
                  let active = !omitted.contains(hit.id)
                  let rect = hit.rect
                  Button {
                    toggle(hit.id)
                  } label: {
                    let ink = active ? Color.reviewInk : Color.secondaryInk
                    let line = StrokeStyle(lineWidth: 1.5, dash: active ? [] : [4, 3])
                    Rectangle().fill(active ? Color.amber.opacity(0.14) : Color.clear)
                      .overlay {
                        Rectangle().stroke(.white.opacity(0.9), lineWidth: 3)
                        Rectangle().stroke(ink, style: line)
                      }
                      .overlay(alignment: .topLeading) {
                        Text("\(i+1)").font(.callout.bold()).frame(minWidth: 18, minHeight: 18)
                          .foregroundStyle(.white).background(ink)
                          .overlay { Rectangle().stroke(.white.opacity(0.9), lineWidth: 0.75) }
                          .fixedSize().offset(x: rect.minX * frame.width >= 20 ? -18 : 0)
                          .allowsHitTesting(false)
                      }.contentShape(Rectangle())
                  }.buttonStyle(.plain).accessibilityLabel("Toggle \(hit.category) \(i+1)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .frame(width: rect.width * frame.width, height: rect.height * frame.height)
                    .position(
                      x: frame.minX + rect.midX * frame.width,
                      y: frame.minY + (1 - rect.midY) * frame.height)
                }
              }
            }
            .sharedPreview(s.selected, in: previewSpace)
            .frame(width: g.size.width, height: g.size.height)
        }.frame(minHeight: 200, idealHeight: 290, maxHeight: 290)
      }
      if s.findings.isEmpty {
        if let id = s.selected, s.scans[id] != nil {
          Text("No matches found. Use Redact for anything you spot.")
        } else if s.indexing {
          Text("Scanning…")
        } else {
          Text("Scan unavailable. You can still use Redact manually.")
        }
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], alignment: .leading) {
            ForEach(Array(s.findings.enumerated()), id: \.element.id) { i, hit in
              Toggle(
                "\(i+1)   \(hit.category)",
                isOn: Binding(get: { !omitted.contains(hit.id) }, set: { _ in toggle(hit.id) }))
            }
          }
        }.toggleStyle(SkyCheckbox()).frame(height: min(60, CGFloat((s.findings.count + 3) / 4) * 30))
      }
      Divider()
      HStack {
        Button("Cancel") { s.reviewing = false }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
        Button("Manual redaction", systemImage: "rectangle.fill") {
          s.tool = .redact
          s.reviewing = false
        }.buttonStyle(QuietAction())
        Spacer()
        Button("Redact \(chosen.count) selected") {
          // Do not fade the old, unredacted preview over the newly covered capture.
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) { s.accept(chosen) }
        }.disabled(chosen.isEmpty).buttonStyle(PrimaryAction())
      }
    }.padding(20).frame(width: 660)
  }
  func toggle(_ id: UUID) { if !omitted.insert(id).inserted { omitted.remove(id) } }
}
