import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct PrimaryAction: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
      .padding(.horizontal, 13).frame(minHeight: 32)
      .commandSurface(radius: 10)
      .contentShape(RoundedRectangle(cornerRadius: 10))
      .brightness(configuration.isPressed ? -0.09 : hovered && isEnabled ? 0.025 : 0)
      .opacity(isEnabled ? 1 : 0.55)
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
  }
}
struct Glyph: View {
  let symbol: String
  let name: String
  var active = false
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let compact: Bool
  var action: () -> Void
  init(
    _ symbol: String, _ name: String, active: Bool = false, compact: Bool = false,
    action: @escaping () -> Void
  ) {
    self.symbol = symbol
    self.name = name
    self.active = active
    self.compact = compact
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(
        width: compact ? 24 : 28, height: 30
      )
      .foregroundStyle(active ? Color.white : Color.secondaryInk)
      .background(
        active ? Color.actionBlue : Color.primary.opacity(hovered ? 0.08 : 0),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovered = $0 }.help(name).accessibilityLabel(name)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: hovered)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
struct Workspace: View {
  @ObservedObject var s: Studio
  private weak var window: NSWindow?
  init(s: Studio, window: NSWindow) {
    self.s = s
    self.window = window
  }

  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var search: Bool
  @Namespace private var previewSpace
  private enum Inspection { case share, privacy }
  private var inspection: Inspection? {
    if s.outgoing != nil { return .share }
    return s.reviewing ? .privacy : nil
  }
  var body: some View {
    ZStack {
      if let export = s.outgoing {
        DeliveryView(s: s, export: export, previewSpace: reduceMotion ? nil : previewSpace)
          .id(export.id)
          .transition(.opacity)
      } else if s.reviewing {
        PrivacyReview(s: s, previewSpace: reduceMotion ? nil : previewSpace)
          .transition(.opacity)
      } else {
        libraryView.transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: inspection)
    .lumadoStage()
    .sheet(item: $s.captioning) { CaptionEditor(s: s, item: $0) }
  }
  private var libraryView: some View {
    GeometryReader { geometry in
      HStack(spacing: 0) {
        let heightLimited = geometry.size.height < 610
        let width = min(244, max(214, geometry.size.width - 730))
        sidebar(compact: heightLimited, tightRows: heightLimited || width < 230)
          .frame(width: width)
        Divider()
        Group {
          if let item = s.current {
            VStack(spacing: 0) {
              header(item, roomy: geometry.size.width >= 1030)
              Divider()
              content(item)
              footer(item)
            }
          } else {
            empty
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: s.comparing)
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: s.items.isEmpty)
    .overlay {
      if hovered {
        RoundedRectangle(cornerRadius: 12).stroke(Color.sapphire, lineWidth: 4).allowsHitTesting(false)
      }
    }
    .onDrop(of: [.fileURL], isTargeted: $hovered) { providers in
      guard inspection == nil else { return false }
      for p in providers {
        _ = p.loadObject(ofClass: URL.self) { url, _ in
          if let url { DispatchQueue.main.async { s.ingest(url) } }
        }
      }
      return true
    }
    .onChange(of: s.failure, initial: true) { _, message in
      guard let message, let window else { return }
      let alert = NSAlert()
      alert.messageText = "Lumado"
      alert.informativeText = message
      alert.addButton(withTitle: "OK")
      alert.styleForLumado()
      alert.beginSheetModal(for: window) { _ in
        if s.failure == message { s.failure = nil }
      }
    }
    .background(Button("") { search = true }.keyboardShortcut("f").hidden())
  }
  private func confirmDeletion(_ item: Capture) {
    DeleteConfirmation.request(for: item, in: window) {
      s.remove(item)
    }
  }

  private func rename(_ item: Capture) {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = "Rename capture"
    let field = NSTextField(string: item.title)
    field.placeholderString = "Title"
    field.setAccessibilityLabel("Title")
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
    alert.accessoryView = field
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    alert.styleForLumado()
    alert.beginSheetModal(for: window) { response in
      if response == .alertFirstButtonReturn, s.selected == item.id { s.rename(field.stringValue) }
    }
  }

  private func captureButton(
    _ title: String, _ symbol: String, _ description: String, compact: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      let layout =
        compact ? AnyLayout(HStackLayout(spacing: 5)) : AnyLayout(VStackLayout(spacing: 6))
      layout {
        Image(systemName: symbol).font(.system(size: compact ? 13 : 18, weight: .medium))
          .frame(width: compact ? 15 : 24, height: 21)
          .foregroundStyle(Color.sapphire)
        Text(title).font(.system(size: compact ? 11.5 : 12, weight: .semibold)).lineLimit(1)
      }
      .frame(maxWidth: .infinity).frame(height: compact ? 35 : 53)
      .foregroundStyle(Color.primary)
      .contentShape(Rectangle())
    }
    .buttonStyle(DeckButton()).accessibilityLabel(description).help(description)
  }
  private func sidebar(compact: Bool, tightRows: Bool) -> some View {
    VStack(alignment: .leading, spacing: compact ? 7 : 11) {
      HStack(spacing: 8) {
        LumadoWordmark()
        Spacer()
        Glyph("square.and.arrow.down", "Import file") { s.onImport() }
      }.padding(.horizontal, 5)
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          captureButton("Screenshot", "camera.viewfinder", "Capture region", compact: compact) {
            s.onCapture(nil, nil)
          }
          captureButton("Window", "macwindow", "Capture window", compact: compact) { s.onWindow() }
        }
        HStack(spacing: 2) {
          captureButton("Full Screen", "display", "Capture display", compact: compact) {
            s.onFull()
          }
          captureButton("Record", "video.fill", "Record screen or GIF", compact: compact) {
            s.onRecord()
          }
        }
      }.padding(5).actionDeck()
      Button {
        s.onScroll()
      } label: {
        Label("Scrolling screenshot", systemImage: "arrow.up.and.down").frame(maxWidth: .infinity)
      }.buttonStyle(.plain).frame(height: 26).foregroundStyle(Color.sapphire)
      if !s.items.isEmpty {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(Color.secondaryInk)
          TextField("Search captures", text: $s.query).textFieldStyle(.plain).focused($search)
            .accessibilityLabel("Search captures")
          if !s.query.isEmpty {
            Button {
              s.query = ""
            } label: {
              Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24)
            }.buttonStyle(.plain).accessibilityLabel("Clear search")
          }
        }.padding(8).searchSurface(focused: search)
        HStack {
          Text("Library").font(.system(size: 15, weight: .semibold))
          Spacer()
          Text(String(s.items.count)).font(.callout.monospacedDigit()).foregroundStyle(Color.secondaryInk)
        }.padding(.horizontal, 6).padding(.top, 4)
        ScrollView {
          LazyVStack(spacing: tightRows ? 2 : 4) {
            ForEach(s.items.filter { $0.matches(s.query) }) { item in row(item, compact: tightRows) }
            if !s.query.isEmpty && !s.items.contains(where: { $0.matches(s.query) }) {
              Text("No captures found").foregroundStyle(Color.secondaryInk).padding()
            }
          }
        }
      } else {
        Spacer()
      }
      HStack {
        Glyph("gearshape", "Settings") { s.onSettings() }
        Glyph("arrow.up.circle", "Uploads") { s.onQueue() }
        Spacer()
        Button {
          s.paste()
        } label: {
          Label("Paste", systemImage: "doc.on.clipboard").frame(minHeight: 26)
        }.buttonStyle(.plain)
      }.padding(.horizontal, 3)
    }.padding(12)
  }
  private func row(_ item: Capture, compact: Bool) -> some View {
    LibraryRow(
      studio: s,
      item: item,
      selected: s.selected == item.id,
      compact: compact,
      onSelect: {
        s.selectAsync(item)
        search = false
      },
      onDelete: {
        confirmDeletion(item)
      })
  }
  var empty: some View {
    VStack(spacing: 15) {
      LumadoMark(size: 207).padding(.bottom, 4)
      Text("Your first capture").font(.system(size: 29, weight: .semibold, design: .rounded))
      Text(
        "Select a region, paste an image, or drop a file here.\nYour library stays on this Mac until you share."
      )
      .font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
      .multilineTextAlignment(.center).lineSpacing(4)
      HStack {
        Button("Choose a file…", systemImage: "folder") { s.onImport() }.buttonStyle(QuietAction())
        Button("Select a region") { s.onCapture(nil, nil) }.buttonStyle(PrimaryAction())
      }.controlSize(.large)
      HStack(spacing: 18) {
        Button("Try a sample") { s.addSample() }.buttonStyle(.link).foregroundStyle(
          Color.sapphire)
        Button("Permissions and shortcuts") { s.onSettings() }.buttonStyle(.link).foregroundStyle(
          Color.sapphire)
      }
    }
  }
  func header(_ item: Capture, roomy: Bool) -> some View {
    HStack(spacing: 6) {
      Button {
        rename(item)
      } label: {
        Text(item.title).font(.system(size: roomy ? 16 : 14, weight: .semibold))
          .multilineTextAlignment(.leading)
          .lineLimit(2).truncationMode(.tail)
      }.buttonStyle(.plain).help("Rename " + item.title).accessibilityLabel("Rename \(item.title)")
      Text("v\(item.version)").font(.callout.weight(.medium)).foregroundStyle(Color.secondaryInk)
        .fixedSize()
      Spacer(minLength: 0)
      if item.movie { Button("Captions…") { s.captioning = item } }
      if item.region != nil {
        Button {
          s.onCapture(item.region, item)
        } label: {
          if roomy { Label("Recapture", systemImage: "camera.viewfinder") }
          else { Text("Recapture") }
        }.buttonStyle(QuietAction()).help("Recapture this region as a new version")
      }
      if s.previous != nil {
        Button {
          s.comparing.toggle()
        } label: {
          if roomy {
            Label(s.comparing ? "Edit" : "Compare", systemImage: s.comparing ? "pencil" : "rectangle.split.2x1")
          } else {
            Text(s.comparing ? "Edit" : "Compare")
          }
        }.buttonStyle(QuietAction())
          .accessibilityLabel(
            s.comparing ? "Edit current version" : "Compare with previous version")
      }
      if let image = s.preview, !s.comparing {
        Glyph("pin", "Pin above other windows") { s.onPin(image) }
      }
      if s.comparing {
        Button("Save both…") { s.exportPair(item, save: true) }
          .fixedSize()
          .buttonStyle(QuietAction()).accessibilityLabel("Save both versions…")
      } else {
        Glyph("square.and.arrow.down", "Save as…") { s.save(item) }
      }
      Button {
        s.copyCurrent()
      } label: {
        if s.comparing { Text("Copy both") } else { Label("Copy", systemImage: "doc.on.doc") }
      }.buttonStyle(QuietAction()).fixedSize().keyboardShortcut("c")
        .accessibilityLabel(s.comparing ? "Copy both versions" : "Copy")
        .help(s.comparing ? "Copy both versions as one image" : "Copy to clipboard")
      Button(s.comparing ? "Share both" : "Share") {
        s.presentDelivery(item, pair: s.comparing)
      }.buttonStyle(PrimaryAction()).fixedSize()
        .accessibilityLabel(s.comparing ? "Share both versions" : "Share")
      Menu {
        Button("Rename…") { rename(item) }
        Button(s.comparing ? "Save both versions…" : "Save as…") {
          if s.comparing { s.exportPair(item, save: true) } else { s.save(item) }
        }.keyboardShortcut("s")
        if item.image {
          Button("Add image revision…") { s.importRevision(of: item) }
          Button("Review private details…") {
            s.comparing = false
            s.review()
          }
          Button("Export current version as JPEG…") { s.save(item, jpeg: true) }
          Button("Copy recognized text") { s.copyString(item.text) }.disabled(item.text.isEmpty)
          Button("Restore uncropped area") {
            var art = item.art
            art.crop = unitSquare
            s.edit(art)
          }.disabled(item.art.crop == unitSquare)
          Button("Remove selected annotation") { s.deleteMark() }.disabled(s.activeMark == nil)
        }
        if let url = item.shared { Button("Copy shared link") { s.copyString(url.absoluteString) } }
        if item.movie { Button("Trim video…") { s.onTrim(s.library.original(item)) } }
        Divider()
        Button("Delete this version…", role: .destructive) { confirmDeletion(item) }
      } label: {
        Image(systemName: "ellipsis.circle").frame(width: 24, height: 28)
      }.tint(Color.secondaryInk).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More actions")
    }.padding(.horizontal, roomy ? 21 : 15).frame(height: 54).controlSize(.regular)
  }
  @ViewBuilder func content(_ item: Capture) -> some View {
    if let img = s.preview {
      if s.comparing, let previous = s.previous, let old = try? s.rendered(previous) {
        VStack {
          HStack {
            Picker("Before", selection: Binding(get: { previous.id }, set: { s.baselineID = $0 })) {
              ForEach(s.earlierVersions) { Text("v\($0.version)").tag($0.id) }
            }.fixedSize()
            Text("After   v\(item.version)")
            Spacer()
            Picker("Layout", selection: $s.stacked) {
              Text("Side by side").tag(false)
              Text("Stacked").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
          }
          let layout = s.stacked ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
          layout {
            compareColumn(old, version: previous.version)
            Divider()
            compareColumn(img, version: item.version)
          }
        }.padding(20)
      } else {
        VStack(spacing: 0) {
          GeometryReader { proxy in
            let w = max(1, proxy.size.width - 44)
            let h = max(1, proxy.size.height - 32)
            let canvas = EditorCanvas(studio: s)
              .aspectRatio(CGFloat(img.width) / CGFloat(img.height), contentMode: .fit)
              .captureEdge()
              .sharedPreview(item.id, in: reduceMotion || s.zoom != 1 ? nil : previewSpace)
            if s.zoom == 1 {
              canvas.frame(width: w, height: h)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            } else {
              // Zoom the image, keeping the empty margins out of the scrollable area.
              let fitted = CGRect(x: 0, y: 0, width: w, height: h)
                .fit(CGSize(width: img.width, height: img.height))
              ScrollView([.horizontal, .vertical]) {
                canvas.frame(width: fitted.width * s.zoom, height: fitted.height * s.zoom)
                  .padding(8)
              }
              .defaultScrollAnchor(.center)
              .id(item.id)
            }
          }
          GeometryReader { proxy in
            tools(compact: proxy.size.width < 715).frame(maxWidth: .infinity)
          }.frame(height: 58)
        }
      }
    } else if item.image {
      ProgressView()
        .controlSize(.regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if item.movie {
      MoviePlayer(url: s.library.original(item)).id(item.id)
    } else if item.suffix == "gif" {
      AnimatedPreview(url: s.library.original(item)).id(item.id)
    } else {
      ContentUnavailableView(
        item.title, systemImage: "doc", description: Text("Save, copy or share this file."))
    }
  }
  func compareColumn(_ img: CGImage, version: Int) -> some View {
    VStack {
      Image(decorative: img, scale: 1).resizable().scaledToFit().captureEdge()
      Text("Version \(version)").font(.system(size: 13, weight: .medium)).foregroundStyle(
        Color.secondaryInk)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  func tools(compact: Bool) -> some View {
    VStack(spacing: 7) {
      HStack(spacing: compact ? 1 : 3) {
        ForEach(Tool.allCases, id: \.self) { tool in
          if tool == .spotlight {
            Button {
              s.notice = ""
              s.tool = .spotlight
              s.activeMark = nil
            } label: {
              HStack(spacing: 5) {
                Image(systemName: tool.icon).font(.system(size: 15, weight: .medium))
                Text("Spotlight").font(.system(size: 12, weight: .medium))
              }.fixedSize().padding(.horizontal, 7).frame(height: 30)
                .foregroundStyle(s.tool == tool ? Color.white : Color.secondaryInk)
                .background(
                  s.tool == tool ? Color.actionBlue : Color.clear,
                  in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(tool.key), modifiers: [])
              .help("Spotlight (F) — Drag around what should stay bright")
              .accessibilityLabel("Spotlight (F)")
              .accessibilityAddTraits(s.tool == tool ? .isSelected : [])
          } else {
            Glyph(
              tool.icon, tool.rawValue.capitalized + " (" + String(tool.key).uppercased() + ")",
              active: s.tool == tool, compact: compact
            ) {
              s.tool = tool
              s.activeMark = nil
            }
            .keyboardShortcut(KeyEquivalent(tool.key), modifiers: [])
          }
        }
        Divider().frame(height: 20).padding(.horizontal, 3)
        ColorPicker(
          "Color", selection: $s.toolbarColor,
          supportsOpacity: false
        ).disabled(!s.canSetColor).labelsHidden().frame(width: 32)
        Menu {
          ForEach([2, 4, 6, 10, 16], id: \.self) { n in
            Button("\(n) px") { s.toolbarWidth = CGFloat(n) }
          }
        } label: {
          Text("\(Int(s.toolbarWidth)) px").foregroundStyle(.primary)
        }.disabled(!s.canSetWidth).fixedSize().buttonStyle(.borderless).padding(.horizontal, 4)
          .help("Stroke and text size")
          .accessibilityLabel("Stroke and text size, \(Int(s.toolbarWidth)) pixels")
        Glyph("arrow.uturn.backward", "Undo", compact: compact) { s.undo() }.disabled(
          s.undoList.isEmpty
        )
        .keyboardShortcut("z")
        Glyph("arrow.uturn.forward", "Redo", compact: compact) { s.redo() }.disabled(
          s.redoList.isEmpty
        )
        .keyboardShortcut("z", modifiers: [.command, .shift])
      }.padding(.vertical, 7).padding(.horizontal, compact ? 7 : 12).actionDeck()
    }.padding(.vertical, 7)
  }
  func footer(_ item: Capture) -> some View {
    HStack {
      if s.comparing {
        // Keep scope visible even during a notice or after a redaction.
        VStack(alignment: .leading, spacing: 1) {
          Text("Comparison exports include both versions").fontWeight(.medium)
          if item.art.marks.contains(where: { $0.kind.hides }) {
            Text("The earlier version may show hidden details.")
          }
        }.foregroundStyle(.primary).fixedSize()
        Spacer()
        Text(s.notice).lineLimit(1)
        Spacer()
        Button("Copy v\(item.version) only") { s.copy(item) }
          .buttonStyle(.link).foregroundStyle(Color.sapphire).fixedSize()
          .help("Copy the edited version without the earlier image")
      } else if let img = s.preview {
        Button {
          s.review()
        } label: {
          Label(s.reviewLabel, systemImage: "checkmark.shield")
        }.buttonStyle(.link).foregroundStyle(
          s.findings.isEmpty ? Color.actionBlue : Color.reviewInk)
        Spacer()
        if !s.notice.isEmpty {
          Text(s.notice)
        } else if s.tool == .spotlight {
          Text("Drag around what should stay bright")
        } else if item.art.marks.contains(where: { $0.kind.hides }) {
          Text("Exports flatten annotations; original stays editable")
        } else if item.region != nil && s.previous == nil {
          Text("Recapture adds a new version")
        } else if s.indexingJobs[item.id] != nil && s.indexing {
          Text("\(img.width) × \(img.height)")
        } else {
          HStack(spacing: 12) {
            Text("\(img.width) × \(img.height)").monospacedDigit()
            Text("Saved locally")
          }
        }
        Spacer()
        Glyph("minus.magnifyingglass", "Zoom out") { s.zoom = max(1, s.zoom - 0.5) }.disabled(
          s.zoom <= 1)
        Button {
          s.zoom = 1
        } label: {
          Text(s.zoom == 1 ? "Fit" : String(format: "%.1f×", s.zoom))
            .frame(minWidth: 30, minHeight: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Fit to window")
        Glyph("plus.magnifyingglass", "Zoom in") { s.zoom = min(8, s.zoom + 0.5) }
      } else {
        Text(s.notice.isEmpty ? "Saved locally" : s.notice)
      }
    }.font(.callout).foregroundStyle(Color.secondaryInk).padding(.horizontal, 20).frame(height: 38)
  }
}
private struct LibraryRow: View {
  @ObservedObject var studio: Studio
  let item: Capture
  let selected: Bool
  let compact: Bool
  let onSelect: () -> Void
  let onDelete: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: compact ? 7 : 9) {
        Group {
          if let thumbnail = NSImage(contentsOf: studio.library.thumb(item)) {
            Image(nsImage: thumbnail).resizable().scaledToFill()
          } else {
            Image(systemName: item.movie ? "film" : item.image ? "photo" : "doc").foregroundStyle(
              .secondary)
          }
        }.frame(width: compact ? 42 : 49, height: compact ? 36 : 39).background(Color.primary.opacity(0.06)).clipShape(
          RoundedRectangle(cornerRadius: 5))
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
          Text(item.title).multilineTextAlignment(.leading)
            .font(.system(size: compact ? 12.5 : 13, weight: .medium))
            .foregroundStyle(selected ? Color.actionBlue : Color.primary)
            .lineLimit(2).truncationMode(.tail)
          HStack(spacing: 8) {
            Text(item.created, format: .dateTime.month(.abbreviated).day())
            Text("v\(item.version)").fontWeight(.medium)
            if item.shared != nil { Image(systemName: "link") }
          }.font(.system(size: 11.5)).foregroundStyle(Color.secondaryInk)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, compact ? 5 : 6).padding(.vertical, compact ? 4 : 6)
      .background(
        selected
          ? Color.sapphire.opacity(0.115)
          : (hovering ? Color.actionBlue.opacity(0.08) : Color.clear),
        in: RoundedRectangle(cornerRadius: 9)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain).help("Click to open \(item.display), or drag into any chat or app")
      .accessibilityAddTraits(selected ? .isSelected : [])
      .onHover { hovering = $0 }
      .onDrag {
        studio.dragProvider(for: item)
      } preview: {
        Group {
          if let thumbnail = NSImage(contentsOf: studio.library.thumb(item)) {
            Image(nsImage: thumbnail).resizable().scaledToFit()
              .frame(maxWidth: 160, maxHeight: 110)
              .clipShape(RoundedRectangle(cornerRadius: 8))
          } else {
            Label(item.title, systemImage: item.movie ? "film" : "photo")
              .padding(.horizontal, 10).padding(.vertical, 6)
              .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
          }
        }
      }
      .contextMenu {
        Button("Open", action: onSelect)
        Button("Copy") { studio.copy(item) }
        Button("Save as…") { studio.save(item) }
        if item.image { Button("Add image revision…") { studio.importRevision(of: item) } }
        Button("Share") { studio.presentDelivery(item) }
        Divider()
        Button("Delete this version…", role: .destructive, action: onDelete)
      }
  }
}
struct MoviePlayer: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> AVPlayerView {
    let v = AVPlayerView()
    v.player = AVPlayer(url: url)
    return v
  }
  func updateNSView(_ nsView: AVPlayerView, context: Context) {}
  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player?.pause() }
}
struct AnimatedPreview: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> NSImageView {
    let v = NSImageView()
    v.image = NSImage(contentsOf: url)
    v.animates = true
    return v
  }
  func updateNSView(_ nsView: NSImageView, context: Context) {}
}
