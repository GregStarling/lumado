import AVKit
import SwiftUI
import UniformTypeIdentifiers

extension Color {
  static let glint = Color(red: 0.03, green: 0.44, blue: 0.43)
  static let glintAccent = Color(
    nsColor: NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.32, green: 0.84, blue: 0.77, alpha: 1)
        : NSColor(srgbRed: 0.03, green: 0.44, blue: 0.43, alpha: 1)
    })
}
struct GlintMark: View {
  var size: CGFloat = 24
  var body: some View {
    Canvas { context, dims in
      let s = min(dims.width, dims.height) / 48
      var ctx = context
      ctx.scaleBy(x: s, y: s)
      ctx.fill(
        Path(roundedRect: CGRect(x: 0, y: 0, width: 48, height: 48), cornerRadius: 14),
        with: .color(Color(red: 0, green: 0.424, blue: 0.38)))
      var corners = Path()
      corners.move(to: CGPoint(x: 10, y: 20))
      corners.addLine(to: CGPoint(x: 10, y: 14))
      corners.addQuadCurve(to: CGPoint(x: 14, y: 10), control: CGPoint(x: 10, y: 10))
      corners.addLine(to: CGPoint(x: 20, y: 10))
      corners.move(to: CGPoint(x: 28, y: 38))
      corners.addLine(to: CGPoint(x: 34, y: 38))
      corners.addQuadCurve(to: CGPoint(x: 38, y: 34), control: CGPoint(x: 38, y: 38))
      corners.addLine(to: CGPoint(x: 38, y: 28))
      ctx.stroke(
        corners,
        with: .color(Color(red: 0.647, green: 0.937, blue: 0.886)),
        style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
      var star = Path()
      star.move(to: CGPoint(x: 24, y: 9))
      star.addQuadCurve(to: CGPoint(x: 39, y: 24), control: CGPoint(x: 25, y: 23))
      star.addQuadCurve(to: CGPoint(x: 24, y: 39), control: CGPoint(x: 25, y: 25))
      star.addQuadCurve(to: CGPoint(x: 9, y: 24), control: CGPoint(x: 23, y: 25))
      star.addQuadCurve(to: CGPoint(x: 24, y: 9), control: CGPoint(x: 23, y: 23))
      ctx.fill(star, with: .color(.white))
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
struct PrimaryAction: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
      .padding(.vertical, 7).padding(.horizontal, 12)
      .background(
        configuration.isPressed ? Color.glint.opacity(0.85) : Color.glint,
        in: RoundedRectangle(cornerRadius: 9))
      .opacity(isEnabled ? 1 : 0.45)
  }
}
struct Glyph: View {
  let symbol: String
  let name: String
  var active = false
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
        width: compact ? 23 : 28, height: 30
      )
      .foregroundStyle(active ? .white : Color.primary)
      .background(active ? Color.glint : Color.clear, in: RoundedRectangle(cornerRadius: 7))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).help(name).accessibilityLabel(name)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
struct Workspace: View {
  @ObservedObject var s: Studio
  @State private var delete = false
  @State private var isRenaming = false
  @State private var name = ""
  @State private var hovered = false
  @FocusState private var search: Bool
  private var inspecting: Bool { s.outgoing != nil || s.reviewing }
  var body: some View {
    Group {
      if inspecting {
        ZStack {
          Color(nsColor: .underPageBackgroundColor)
          Group {
            if let export = s.outgoing {
              DeliveryView(s: s, export: export).id(export.id)
            } else if s.reviewing {
              PrivacyReview(s: s)
            }
          }.background(
            Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 16)
          )
          .shadow(color: .black.opacity(0.15), radius: 20, y: 6)
        }
      } else {
        libraryView
      }
    }
    .sheet(item: $s.captioning) { CaptionEditor(s: s, item: $0) }
  }
  private var libraryView: some View {
    HStack(spacing: 0) {
      sidebar.frame(width: 214)
      Divider()
      Group {
        if let item = s.current {
          VStack(spacing: 0) {
            header(item)
            Divider()
            content(item)
            footer(item)
          }
        } else {
          empty
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(.glintAccent)
    .overlay {
      if hovered {
        RoundedRectangle(cornerRadius: 12).stroke(Color.glint, lineWidth: 4).allowsHitTesting(false)
      }
    }
    .onDrop(of: [.fileURL], isTargeted: $hovered) { providers in
      guard !inspecting else { return false }
      for p in providers {
        _ = p.loadObject(ofClass: URL.self) { url, _ in
          if let url { DispatchQueue.main.async { s.ingest(url) } }
        }
      }
      return true
    }
    .alert("Delete this version from this Mac?", isPresented: $delete) {
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) { s.remove() }
    } message: {
      Text(
        "Its editable original and local edits will be removed. Shared files and queued uploads are separate."
      )
    }
    .alert("Rename capture", isPresented: $isRenaming) {
      TextField("Title", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { s.rename(name) }
    }
    .alert(
      "Glint", isPresented: Binding(get: { s.failure != nil }, set: { if !$0 { s.failure = nil } })
    ) {
      Button("OK") { s.failure = nil }
    } message: {
      Text(s.failure ?? "")
    }
    .background(Button("") { search = true }.keyboardShortcut("f").hidden())
  }
  private func captureButton(
    _ title: String, _ symbol: String, _ description: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(spacing: 5) {
        Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(height: 20)
          .foregroundStyle(Color.glintAccent)
        Text(title).font(.system(size: 12, weight: .semibold))
      }
      .frame(maxWidth: .infinity).frame(height: 54)
      .foregroundStyle(Color.primary)
      .background(
        Color(nsColor: .controlBackgroundColor),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .overlay(RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.09)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(description).help(description)
  }
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        GlintMark(size: 24)
        Text("Glint").font(.system(size: 19, weight: .semibold))
        Spacer()
        Glyph("square.and.arrow.down", "Import file") { s.onImport() }
      }.padding(.horizontal, 5)
      VStack(spacing: 7) {
        HStack(spacing: 7) {
          captureButton("Screenshot", "viewfinder", "Capture region") {
            s.onCapture(nil, nil)
          }
          captureButton("Window", "macwindow", "Capture window") { s.onWindow() }
        }
        HStack(spacing: 7) {
          captureButton("Full Screen", "display", "Capture display") { s.onFull() }
          captureButton("Record", "record.circle", "Record screen or GIF") { s.onRecord() }
        }
      }
      Button {
        s.onScroll()
      } label: {
        Label("Scrolling screenshot", systemImage: "arrow.up.and.down").frame(maxWidth: .infinity)
      }.buttonStyle(.borderless)
      if !s.items.isEmpty {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search captures", text: $s.query).textFieldStyle(.plain).focused($search)
            .accessibilityLabel("Search captures")
          if !s.query.isEmpty {
            Button {
              s.query = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }.buttonStyle(.plain).accessibilityLabel("Clear search")
          }
        }.padding(8).background(.background.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
        HStack {
          Text("Library").font(.headline)
          Spacer()
          Text(String(s.items.count)).font(.callout.monospacedDigit())
        }.foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 4)
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(s.items.filter { $0.matches(s.query) }) { item in row(item) }
            if !s.query.isEmpty && !s.items.contains(where: { $0.matches(s.query) }) {
              Text("No captures found").foregroundStyle(.secondary).padding()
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
          Label("Paste", systemImage: "doc.on.clipboard")
        }.buttonStyle(.plain)
      }.padding(.horizontal, 3)
    }.padding(12).background(Color.primary.opacity(0.035))
  }
  func row(_ item: Capture) -> some View {
    LibraryRow(
      studio: s,
      item: item,
      selected: s.selected == item.id,
      onSelect: {
        s.select(item)
        search = false
      },
      onDelete: {
        s.select(item)
        delete = true
      })
  }
  var empty: some View {
    VStack(spacing: 17) {
      Image(systemName: "viewfinder").font(.system(size: 54, weight: .thin)).foregroundStyle(
        Color.glintAccent)
      Text("Your first capture").font(.system(size: 25, weight: .semibold))
      Text(
        "Select a region, paste an image, or drop a file here.\nYour library stays on this Mac until you share."
      )
      .foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
      HStack {
        Button("Choose a file…") { s.onImport() }
        Button("Select a region") { s.onCapture(nil, nil) }.buttonStyle(PrimaryAction())
      }.controlSize(.large)
      HStack(spacing: 18) {
        Button("Try a sample") { s.addSample() }.buttonStyle(.link).foregroundStyle(
          Color.glintAccent)
        Button("Permissions and shortcuts") { s.onSettings() }.buttonStyle(.link).foregroundStyle(
          Color.glintAccent)
      }
    }
  }
  func header(_ item: Capture) -> some View {
    HStack(spacing: 9) {
      Button {
        name = item.title
        isRenaming = true
      } label: {
        Text(item.title).font(.headline).lineLimit(1).truncationMode(.tail)
      }.buttonStyle(.plain).help("Rename capture").accessibilityLabel("Rename \(item.title)")
      Text("v\(item.version)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      if item.movie { Button("Captions…") { s.captioning = item } }
      if item.region != nil {
        Button("Recapture") {
          s.onCapture(item.region, item)
        }.help("Recapture this region as a new version")
      }
      if s.previous != nil {
        Button(s.comparing ? "Edit" : "Compare") { s.comparing.toggle() }
          .accessibilityLabel(s.comparing ? "Edit current version" : "Compare with previous version")
      }
      if let image = s.preview, !s.comparing {
        Glyph("pin", "Pin above other windows") { s.onPin(image) }
      }
      if s.comparing {
        Button("Save both…") { s.exportPair(item, save: true) }
          .fixedSize()
          .accessibilityLabel("Save both versions…")
      } else {
        Glyph("square.and.arrow.down", "Save as…") { s.save(item) }
      }
      Button {
        s.copyCurrent()
      } label: {
        if s.comparing { Text("Copy both") } else { Label("Copy", systemImage: "doc.on.doc") }
      }.fixedSize().keyboardShortcut("c")
        .accessibilityLabel(s.comparing ? "Copy both versions" : "Copy")
        .help(s.comparing ? "Copy both versions as one image" : "Copy to clipboard")
      Button(s.comparing ? "Share both" : "Share") {
        s.presentDelivery(item, pair: s.comparing)
      }.buttonStyle(PrimaryAction()).fixedSize()
        .accessibilityLabel(s.comparing ? "Share both versions" : "Share")
      Menu {
        Button("Rename…") {
          name = item.title
          isRenaming = true
        }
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
        Button("Delete this version…", role: .destructive) { delete = true }
      } label: {
        Image(systemName: "ellipsis.circle")
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More actions")
    }.padding(.horizontal, 15).frame(height: 54).controlSize(.regular)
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
            if s.zoom == 1 {
              EditorCanvas(studio: s).frame(width: w, height: h).position(
                x: proxy.size.width / 2, y: proxy.size.height / 2)
            } else {
              ScrollView([.horizontal, .vertical]) {
                EditorCanvas(studio: s).frame(width: w * s.zoom, height: h * s.zoom).padding(8)
              }
            }
          }
          GeometryReader { proxy in
            tools(compact: proxy.size.width < 690).frame(maxWidth: .infinity)
          }.frame(height: 58)
        }
      }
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
      Image(decorative: img, scale: 1).resizable().scaledToFit()
      Text("Version \(version)").font(.headline)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  func tools(compact: Bool) -> some View {
    VStack(spacing: 7) {
      HStack(spacing: compact ? 1 : 2) {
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
                .foregroundStyle(s.tool == tool ? Color.white : Color.primary)
                .background(
                  s.tool == tool ? Color.glint : Color.primary.opacity(0.06),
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
      }.padding(7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.09)))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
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
          .buttonStyle(.link).foregroundStyle(Color.glintAccent).fixedSize()
          .help("Copy the edited version without the earlier image")
      } else if let img = s.preview {
        Button {
          s.review()
        } label: {
          Label(s.reviewLabel, systemImage: "checkmark.shield")
        }.buttonStyle(.link).foregroundStyle(
          s.findings.isEmpty ? Color.secondary : Color.glintAccent)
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
          Text("Reading text…")
        } else {
          HStack(spacing: 12) {
            Text("\(img.width) × \(img.height)").monospacedDigit()
            Text("Saved locally")
          }
        }
        Spacer()
        Glyph("minus.magnifyingglass", "Zoom out") { s.zoom = max(1, s.zoom - 0.5) }.disabled(
          s.zoom <= 1)
        Button(s.zoom == 1 ? "Fit" : String(format: "%.1f×", s.zoom)) { s.zoom = 1 }.buttonStyle(
          .plain)
        Glyph("plus.magnifyingglass", "Zoom in") { s.zoom = min(8, s.zoom + 0.5) }
      } else {
        Text(s.notice.isEmpty ? "Saved locally" : s.notice)
      }
    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 38)
  }
}
private struct LibraryRow: View {
  @ObservedObject var studio: Studio
  let item: Capture
  let selected: Bool
  let onSelect: () -> Void
  let onDelete: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 9) {
        Group {
          if let thumbnail = NSImage(contentsOf: studio.library.thumb(item)) {
            Image(nsImage: thumbnail).resizable().scaledToFill()
          } else {
            Image(systemName: item.movie ? "film" : item.image ? "photo" : "doc").foregroundStyle(
              .secondary)
          }
        }.frame(width: 49, height: 39).background(Color.primary.opacity(0.06)).clipShape(
          RoundedRectangle(cornerRadius: 5))
        VStack(alignment: .leading, spacing: 4) {
          Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(
            .tail)
          HStack(spacing: 8) {
            Text(item.created, format: .dateTime.month(.abbreviated).day())
            Text("v\(item.version)")
            if item.shared != nil { Image(systemName: "link") }
          }.font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }.padding(8).background(
        selected
          ? Color.glintAccent.opacity(0.16)
          : (hovering ? Color.glintAccent.opacity(0.08) : Color.clear),
        in: RoundedRectangle(cornerRadius: 9)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain).help(item.display)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .onHover { hovering = $0 }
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
