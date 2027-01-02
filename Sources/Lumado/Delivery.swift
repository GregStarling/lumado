import SwiftUI
import UniformTypeIdentifiers

enum Comparison {
  /// One canvas in sRGB. Both inputs have already been flattened and cropped.
  static func compose(_ before: CGImage, _ after: CGImage, versions: (Int, Int), stacked: Bool)
    throws -> CGImage
  {
    let widest = CGFloat(max(before.width, after.width))
    let tallest = CGFloat(max(before.height, after.height))
    let scale = min(1, (stacked ? 2120 : 1500) / widest, (stacked ? 1880 : 3000) / tallest)
    let w = max(320, ceil(widest * scale))
    let h = max(1, ceil(tallest * scale))
    let gap: CGFloat = 24
    let strip: CGFloat = 68
    let width = Int(stacked ? w + 2 * gap : 2 * w + 3 * gap)
    let height = Int(stacked ? 2 * (h + strip + gap) : h + strip + gap)
    guard
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Problem("Cannot create comparison.") }
    ctx.setFillColor(red: 0.04, green: 0.13, blue: 0.15, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.interpolationQuality = .high
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    for (index, image) in [before, after].enumerated() {
      let x = gap + (index == 1 && !stacked ? w + gap : 0)
      let y = gap + (index == 0 && stacked ? h + strip + gap : 0)
      let title = index == 0 ? "Before  v\(versions.0)" : "After  v\(versions.1)"
      let color =
        index == 0 ? NSColor.white : NSColor(srgbRed: 0.35, green: 0.94, blue: 0.82, alpha: 1)
      (title as NSString).draw(
        at: CGPoint(x: x, y: y + h + 16),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: color,
        ])
      ctx.setFillColor(CGColor(gray: 1, alpha: 1))
      ctx.fill(CGRect(x: x, y: y, width: w, height: h))
      let iw = max(1, round(CGFloat(image.width) * scale))
      let ih = max(1, round(CGFloat(image.height) * scale))
      ctx.draw(
        image,
        in: CGRect(x: x + floor((w - iw) / 2), y: y + floor((h - ih) / 2), width: iw, height: ih))
    }
    guard let output = ctx.makeImage() else { throw Problem("Couldn’t finish comparison.") }
    return output
  }
}

/// Export only the PNG bytes. A cropped CGImage can still reference its parent buffer.
struct SharedPNG: Transferable {
  let data: Data
  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .png) { (item: SharedPNG) in item.data }
      .suggestedFileName("Lumado.png")
  }
}

private final class DeliveryPNGCache: @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?

  func get() -> Data? {
    lock.withLock { data }
  }

  func set(_ value: Data) {
    lock.withLock { data = value }
  }
}

struct Delivery: Identifiable {
  let id = UUID()
  let item: Capture
  let destination: ShareSettings
  var linkSummary: String {
    switch destination.destination {
    case .local: return "For web links, join a team or set up a server or bucket."
    case .server:
      let visibility = destination.isPrivate ? "Only me" : "Anyone with the link"
      return "New links: " + visibility + " on " + destination.server
        + ". Updates keep existing access."
    case .s3: return "Public file link at " + destination.publicBase + ". " + ShareSettings.publicLinkNotice
    }
  }
  let earlier: Capture?
  let image: CGImage?
  let file: URL?
  let uneditedPNGURL: URL?
  private let pngCache = DeliveryPNGCache()
  var name: String { earlier == nil ? "Lumado-v\(item.version)" : "Before-and-After" }
  var label: String { image == nil ? "file" : "image" }

  func pngData() throws -> Data {
    if let cached = pngCache.get() { return cached }
    if earlier == nil, let uneditedPNGURL, PNGFileFastPath.isValidPNGFile(at: uneditedPNGURL),
      let data = try? Data(contentsOf: uneditedPNGURL, options: .mappedIfSafe)
    {
      pngCache.set(data)
      return data
    }
    guard let image else { throw Problem("Reopen the capture and try again.") }
    let encoded = try Raster.encode(image)
    pngCache.set(encoded)
    return encoded
  }

  /// Prepare `SharedPNG` off `@MainActor`, reusing unedited PNG bytes or caching the
  /// encoded output so subsequent Copy / Save / Create Link clicks skip re-encoding.
  func prepareSharedPNG() async throws -> SharedPNG {
    if let cached = pngCache.get() { return SharedPNG(data: cached) }
    let fastURL = earlier == nil ? uneditedPNGURL : nil
    let renderedImage = image
    let cache = pngCache
    let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
      try Task.checkCancellation()
      if let fastURL, PNGFileFastPath.isValidPNGFile(at: fastURL),
        let mapped = try? Data(contentsOf: fastURL, options: .mappedIfSafe)
      {
        cache.set(mapped)
        return mapped
      }
      guard let renderedImage else { throw Problem("Reopen the capture and try again.") }
      let encoded = try autoreleasepool { try Raster.encode(renderedImage) }
      cache.set(encoded)
      return encoded
    }.value
    return SharedPNG(data: data)
  }

  func copy(to board: NSPasteboard, cachedPNG: Data? = nil) throws {
    let success: Bool
    if image != nil {
      let bytes = try cachedPNG ?? pngData()
      board.clearContents()
      success = board.setData(bytes, forType: .png)
    } else if let file, FileManager.default.isReadableFile(atPath: file.path) {
      board.clearContents()
      success = board.writeObjects([file as NSURL])
    } else {
      throw Problem("Reopen the capture and try again.")
    }
    if !success { throw Problem("Couldn’t copy the \(label).") }
  }

  func write(to url: URL, cachedPNG: Data? = nil) throws {
    if earlier == nil, let uneditedPNGURL, PNGFileFastPath.isValidPNGFile(at: uneditedPNGURL) {
      try PNGFileFastPath.atomicCopy(from: uneditedPNGURL, to: url)
    } else if image != nil {
      let bytes = try cachedPNG ?? pngData()
      try bytes.write(to: url, options: .atomic)
    } else if let file {
      try PNGFileFastPath.atomicCopy(from: file, to: url)
    }
  }

  func save(cachedPNG: Data? = nil) throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name + "." + item.suffix
    panel.allowedContentTypes = [UTType(filenameExtension: item.suffix) ?? .data]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    try write(to: url, cachedPNG: cachedPNG)
  }
}

extension Studio {
  func delivery(_ snapshot: Capture, comparing earlier: Capture? = nil) throws -> Delivery {
    guard let item = ensureHydrated(id: snapshot.id) else {
      throw Problem("This version was deleted.")
    }
    let output: CGImage?
    let resolvedEarlier: Capture?
    if let earlier {
      guard let previous = ensureHydrated(id: earlier.id),
        previous.group == item.group,
        previous.version < item.version, previous.image, item.image,
        let left = try rendered(previous),
        let right = try rendered(item)
      else { throw Problem("Choose two available image versions.") }
      resolvedEarlier = previous
      output = try Comparison.compose(
        left, right, versions: (previous.version, item.version), stacked: stacked)
    } else {
      resolvedEarlier = nil
      output = item.image ? try rendered(item) : nil
    }
    let uneditedPNGURL: URL? =
      (resolvedEarlier == nil && item.image) ? uneditedOriginalPNGURL(for: item) : nil
    return Delivery(
      item: item, destination: destination(), earlier: resolvedEarlier, image: output,
      file: item.image ? nil : try exported(item), uneditedPNGURL: uneditedPNGURL)
  }
  func presentDelivery(_ item: Capture, pair: Bool = false) {
    outgoing = nil
    do {
      if pair && previous == nil { throw Problem("Choose an earlier version.") }
      let export = try delivery(item, comparing: pair ? previous : nil)
      if item.id != selected { select(item) }
      if let earlier = export.earlier, scans[earlier.id] == nil, indexingJobs[earlier.id] == nil,
        let latest = self.item(id: earlier.id)
      {
        index(latest, nil)
      }
      onOpen()
      outgoing = export
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func exportPair(_ item: Capture, save: Bool = false, board: NSPasteboard = .general) {
    do {
      guard let earlier = previous else { throw Problem("Choose an earlier version.") }
      let export = try delivery(item, comparing: earlier)
      if save {
        try export.save()
      } else {
        try export.copy(to: board)
        notify("Copied Before & After")
      }
    } catch { failure = error.localizedDescription }
  }
}

struct DeliveryView: View {
  @ObservedObject var s: Studio
  let export: Delivery
  var previewSpace: Namespace.ID?
  @State private var png: SharedPNG?
  @State private var issue: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(export.earlier == nil ? "Share \(export.label)" : "Share Before & After").font(
          .system(size: 23, weight: .semibold, design: .rounded))
        Spacer()
        Button("Done") { s.outgoing = nil }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
      }
      if let image = export.image {
        let display = Image(decorative: image, scale: 1)
        display.resizable().scaledToFit().captureEdge()
          .sharedPreview(export.earlier == nil ? export.item.id : nil, in: previewSpace)
          .frame(maxWidth: .infinity, maxHeight: 286)
        HStack(spacing: 12) {
          Text("Flattened PNG")
          Text("\(image.width) × \(image.height)").monospacedDigit()
          Text("No editable layers")
        }.font(.callout).foregroundStyle(Color.secondaryInk)
        if let earlier = export.earlier {
          HStack(spacing: 16) {
            ForEach([earlier, export.item]) { item in
              let count = s.scans[item.id]?.count ?? 0
              Button(
                count > 0 ? "Review v\(item.version) (\(count) possible)" : "Review v\(item.version)"
              ) {
                s.outgoing = nil
                if s.selected != item.id { s.select(item) }
                s.comparing = false
                s.review()
              }.buttonStyle(.plain).foregroundStyle(count > 0 ? Color.reviewInk : Color.actionBlue).frame(minHeight: 24)
            }
          }
          Text("Check both versions. **Spotlight** only dims the background. **Redact** hides details.").font(.callout).foregroundStyle(Color.secondaryInk)
        } else {
          Button(s.reviewLabel, systemImage: "checkmark.shield") {
            s.outgoing = nil
            s.comparing = false
            s.review()
          }.buttonStyle(.plain).foregroundStyle(s.findings.isEmpty ? Color.actionBlue : Color.reviewInk).frame(minHeight: 24)
        }
      } else if let file = export.file {
        if export.item.movie { MoviePlayer(url: file).frame(height: 240) }
        HStack(spacing: 8) {
          Label(export.item.title, systemImage: "doc")
          Text(export.item.suffix.uppercased()).foregroundStyle(Color.secondaryInk)
        }
        Text("Shares the whole file, including its metadata.").foregroundStyle(Color.secondaryInk)
      }
      if let issue { Text(issue).foregroundStyle(Color.reviewInk) }
      Divider()
      HStack {
        if let image = export.image, let png {
          ShareLink(
            item: png, preview: SharePreview(export.name, image: Image(decorative: image, scale: 1))
          ) {
            Label("Share via Mac", systemImage: "square.and.arrow.up")
          }.buttonStyle(PrimaryAction())
        } else if export.image != nil && issue == nil {
          ProgressView().controlSize(.small).frame(width: 142, height: 32)
            .accessibilityLabel("Preparing image")
        } else if let file = export.file {
          ShareLink(item: file) { Label("Share via Mac", systemImage: "square.and.arrow.up") }
            .buttonStyle(PrimaryAction())
        }
        Button(export.earlier == nil ? "Copy \(export.label)" : "Copy both", systemImage: "doc.on.doc") {
          do {
            try export.copy(to: .general, cachedPNG: png?.data)
            s.notify("Copied to clipboard")
            s.outgoing = nil
          } catch { issue = error.localizedDescription }
        }
        Button(export.earlier == nil ? "Save file…" : "Save both…", systemImage: "square.and.arrow.down") {
          do { try export.save(cachedPNG: png?.data) } catch { issue = error.localizedDescription }
        }
        Spacer()
        Button(export.destination.destination != .local ? "Create link…" : "Set up links…", systemImage: "link") {
          s.outgoing = nil
          if export.destination.destination != .local {
            s.shareExport(export)
          } else {
            s.onLinkSettings()
          }
        }
      }.buttonStyle(QuietAction())
      Text(export.linkSummary)
        .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }.padding(22).frame(width: 620)
      .task(id: export.id) {
        if export.image != nil {
          do {
            let prepared = try await export.prepareSharedPNG()
            guard !Task.isCancelled else { return }
            png = prepared
          } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
          }
        }
      }
  }
}
