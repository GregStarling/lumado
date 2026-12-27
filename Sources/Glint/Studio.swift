import AppKit
import SwiftUI
import UniformTypeIdentifiers

private actor TextIndexer {
  static let shared = TextIndexer()
  func read(_ image: CGImage) -> String? {
    guard !Task.isCancelled else { return nil }
    return try? Raster.recognize(image)
  }
}

@MainActor final class Studio: ObservableObject {
  let library: Library
  @Published var items: [Capture]
  @Published var selected: String?
  @Published var query = ""
  @Published var base: CGImage?
  @Published var preview: CGImage?
  @Published var comparing = false
  @Published var tool = Tool.arrow
  @Published var color = Color(red: 1, green: 0.31, blue: 0.20)
  @Published var spotlightColor = Color(red: 1, green: 0.35, blue: 0.55)
  @Published var stroke: CGFloat = 4
  @Published var undoList = [Artwork]()
  @Published var redoList = [Artwork]()
  @Published var notice = ""
  @Published var failure: String?
  @Published var activeMark: Int?
  @Published var zoom: CGFloat = 1
  @Published var indexing = false
  var onCapture: (Region?, Capture?) -> Void = { _, _ in }
  var onWindow: () -> Void = {}
  var onFull: () -> Void = {}
  var onRecord: () -> Void = {}
  var onTrim: (URL) -> Void = { _ in }
  var onShare: (URL, Capture) -> Void = { _, _ in }
  var onSettings: () -> Void = {}
  var onQueue: () -> Void = {}
  var dismissPreview: () -> Void = {}
  var onPreview: (Capture) -> Void = { _ in }
  var onOpen: () -> Void = {}
  var onPin: (CGImage) -> Void = { _ in }
  var onImport: () -> Void = {}
  var indexingJobs = [String: Task<Void, Never>]()
  var current: Capture? { items.first { $0.id == selected } }
  var previous: Capture? {
    guard let item = current else { return nil }
    return items.first { $0.group == item.group && $0.version < item.version }
  }
  private func components(_ value: Color) -> [CGFloat] {
    let c = NSColor(value).usingColorSpace(.sRGB) ?? .systemRed
    return [c.redComponent, c.greenComponent, c.blueComponent]
  }
  var strokeColor: [CGFloat] { components(tool == .spotlight ? spotlightColor : color) }
  private var selectedMark: Mark? {
    guard tool == .select, let i = activeMark, let marks = current?.art.marks,
      marks.indices.contains(i) else { return nil }
    return marks[i]
  }
  private func restyle(_ change: (inout Mark) -> Void) {
    guard let i = activeMark, var art = current?.art, art.marks.indices.contains(i) else { return }
    change(&art.marks[i])
    edit(art)
    activeMark = i
  }
  var canSetColor: Bool {
    ![Tool.blur, .pixelate, .redact, .crop].contains(selectedMark?.kind ?? tool)
  }
  var canSetWidth: Bool {
    ![Tool.highlight, .redact, .crop].contains(selectedMark?.kind ?? tool)
  }
  var toolbarColor: Color {
    get {
      guard let rgb = selectedMark?.rgb else { return tool == .spotlight ? spotlightColor : color }
      return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
    }
    set {
      guard canSetColor else { return }
      if selectedMark != nil {
        restyle { $0.rgb = components(newValue) }
      } else if tool == .spotlight {
        spotlightColor = newValue
      } else {
        color = newValue
      }
    }
  }
  var toolbarWidth: CGFloat {
    get { selectedMark?.width ?? stroke }
    set {
      guard canSetWidth else { return }
      if selectedMark != nil { restyle { $0.width = newValue } }
      else { stroke = newValue }
    }
  }
  init(at directory: URL) throws {
    library = try Library(at: directory)
    items = try library.load()
    if let first = items.first { select(first) }
    for item in items where item.image && item.indexed != true {
      index(item, nil)
    }
  }
  func select(_ snapshot: Capture, source: CGImage? = nil) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    dismissPreview()
    activeMark = nil
    comparing = false
    undoList = []
    redoList = []
    zoom = 1
    selected = item.id
    preview = nil
    base = nil
    notice = ""
    guard item.image else { return }
    do {
      let image = try source ?? Raster.load(library.original(item))
      base = image
      preview = try item.art.render(image)
    } catch { failure = error.localizedDescription }
  }
  func notify(_ message: String) {
    notice = message
    Task {
      try? await Task.sleep(for: .seconds(3))
      if notice == message { notice = "" }
    }
  }
  func add(
    _ image: CGImage, title: String = "Screenshot", region: Region? = nil, prior: Capture? = nil,
    showPreview: Bool = true
  ) {
    do {
      let group = prior?.group ?? UUID().uuidString
      let version = max(items.first { $0.group == group }?.version ?? 0, prior?.version ?? 0) + 1
      let item = Capture(
        group: group, version: version, title: prior?.title ?? title, suffix: "png", region: region)
      try library.store(item, data: Raster.encode(image))
      items.insert(item, at: 0)
      query = ""
      select(item, source: image)
      index(item, image)
      if showPreview { onPreview(item) }
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func addSample() {
    let title = "Sample · Studio"
    add(Fixture.card(palette: 1), title: title, showPreview: false)
    guard let before = current, before.title == title else { return }
    add(Fixture.card(), prior: before, showPreview: false)
    guard current?.id != before.id else { return }
    edit(
      Artwork(marks: [
        Mark(
          kind: .rectangle, points: [CGPoint(x: 0.363, y: 0.25), CGPoint(x: 0.637, y: 0.367)],
          width: 8)
      ]))
    notify("Sample · Use Compare to see what changed")
  }
  func importRevision(of item: Capture) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
    panel.title = "Add a new local version"
    panel.prompt = "Add revision"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      add(try Raster.load(url), region: item.region, prior: item, showPreview: false)
      if current?.group == item.group { comparing = true }
    } catch { failure = error.localizedDescription }
  }
  func ingest(_ url: URL) {
    do {
      let title = url.deletingPathExtension().lastPathComponent
      let ext = url.pathExtension.lowercased()
      if let type = UTType(filenameExtension: ext), type.conforms(to: .image), ext != "gif",
        ext != "svg"
      {
        add(try Raster.load(url), title: title, showPreview: false)
      } else {
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
          throw Problem("Choose a file instead of a folder.")
        }
        let item = Capture(
          group: UUID().uuidString, version: 1, title: title, suffix: ext.isEmpty ? "bin" : ext)
        try library.store(item, source: url)
        items.insert(item, at: 0)
        query = ""
        select(item)
      }
    } catch { failure = error.localizedDescription }
    onOpen()
  }
  func index(_ item: Capture, _ image: CGImage?) {
    indexingJobs[item.id]?.cancel()
    if let image { try? library.thumbnail(item, image: image) }
    indexing = true
    indexingJobs[item.id] = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      guard let frame = image ?? (try? self?.rendered(item)) else {
        self?.indexingJobs[item.id] = nil
        self?.indexing = self?.indexingJobs.isEmpty == false
        return
      }
      if image == nil { try? self?.library.thumbnail(item, image: frame) }
      let result = await TextIndexer.shared.read(frame)
      guard !Task.isCancelled, let self else { return }
      self.indexingJobs[item.id] = nil
      self.indexing = !self.indexingJobs.isEmpty
      if let i = self.items.firstIndex(where: { $0.id == item.id }), let result {
        self.items[i].text = result
        self.items[i].indexed = true
        try? self.library.save(self.items[i])
      }
    }
  }
  func edit(_ art: Artwork, record: Bool = true) {
    guard let i = items.firstIndex(where: { $0.id == selected }), let base, art != items[i].art
    else { return }
    do {
      dismissPreview()
      let rendered = try art.render(base)
      var item = items[i]
      item.art = art
      item.text = ""
      item.indexed = false
      try library.save(item)
      if record {
        undoList = Array(undoList.suffix(79)) + [items[i].art]
        redoList = []
      }
      preview = rendered
      items[i] = item
      activeMark = nil
      comparing = false
      index(item, rendered)
    } catch { failure = error.localizedDescription }
  }
  func undo() {
    if let art = current?.art, let state = undoList.popLast() {
      redoList.append(art)
      edit(state, record: false)
    }
  }
  func redo() {
    if let art = current?.art, let state = redoList.popLast() {
      undoList.append(art)
      edit(state, record: false)
    }
  }
  func deleteMark() {
    guard var art = current?.art, let activeMark, art.marks.indices.contains(activeMark) else {
      return
    }
    art.marks.remove(at: activeMark)
    edit(art)
  }
  func rename(_ name: String) {
    guard let i = items.firstIndex(where: { $0.id == selected }),
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    do {
      var item = items[i]
      item.title = name
      try library.save(item)
      items[i] = item
    } catch { failure = error.localizedDescription }
  }
  func remove() {
    guard let item = current else { return }
    do {
      dismissPreview()
      try library.remove(item)
      indexingJobs[item.id]?.cancel()
      indexingJobs[item.id] = nil
      indexing = !indexingJobs.isEmpty
      items.removeAll { $0.id == item.id }
      selected = nil
      base = nil
      preview = nil
      undoList = []
      redoList = []
      if let first = items.first { select(first) }
    } catch { failure = error.localizedDescription }
  }
  func exported(_ item: Capture) throws -> URL {
    if !item.image {
      let file = library.original(item)
      guard FileManager.default.isReadableFile(atPath: file.path),
        (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { throw Problem("Glint can’t read the original file. Restore it or import it again.") }
      return file
    }
    guard let img = try rendered(item) else { throw Problem("Reopen the image to try again.") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Glint-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("Glint-v\(item.version).png")
    try Raster.encode(img).write(to: url, options: .atomic)
    return url
  }
  func rendered(_ snapshot: Capture) throws -> CGImage? {
    guard let item = items.first(where: { $0.id == snapshot.id }) else {
      throw Problem("This version was deleted.")
    }
    if item.id == selected, let preview { return preview }
    return try item.art.render(Raster.load(library.original(item)))
  }
  func share(_ snapshot: Capture) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    do {
      let file = try exported(item)
      onShare(file, item)
      if item.image { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func shared(_ id: String, url: URL) {
    for i in items.indices where items[i].id == id {
      items[i].shared = url
      try? library.save(items[i])
    }
    notify("Shared · Link available in history")
  }
  func copy(_ snapshot: Capture, pasteboard: NSPasteboard = .general) {
    if notice == "Copied to clipboard" { notice = "" }
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    do {
      if item.image, let img = try rendered(item) {
        let data = try Raster.encode(img)
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else {
          throw Problem("Couldn’t copy the image to the clipboard.")
        }
      } else {
        let file = try exported(item)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL]) else {
          throw Problem("Couldn’t copy the file to the clipboard.")
        }
      }
      notify("Copied to clipboard")
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func copyString(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    notify("Copied to clipboard")
  }
  func save(_ snapshot: Capture, jpeg: Bool = false) {
    guard let item = items.first(where: { $0.id == snapshot.id }) else { return }
    let panel = NSSavePanel()
    let ext = jpeg ? "jpg" : item.suffix
    panel.nameFieldStringValue = item.title.replacingOccurrences(of: "/", with: "-") + "." + ext
    panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
    let quality = NSSlider(value: 0.9, minValue: 0.1, maxValue: 1, target: nil, action: nil)
    if jpeg {
      panel.accessoryView = NSStackView(views: [
        NSTextField(labelWithString: "JPEG quality"), quality,
      ])
    }
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    do {
      if item.image, let img = try rendered(item) {
        try Raster.encode(img, jpeg: jpeg ? quality.doubleValue : nil).write(
          to: dest, options: .atomic)
      } else {
        try Data(contentsOf: library.original(item), options: .mappedIfSafe).write(
          to: dest, options: .atomic)
      }
      notify("Saved " + dest.lastPathComponent)
    } catch {
      failure = error.localizedDescription
      onOpen()
    }
  }
  func paste(_ pb: NSPasteboard = .general) {
    if let files = pb.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty
    {
      files.forEach(ingest)
    } else if let image = NSImage(pasteboard: pb),
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    {
      add(cg, title: "Pasted image", showPreview: false)
      onOpen()
    } else {
      failure = "Copy an image or file first."
      onOpen()
    }
  }
}
