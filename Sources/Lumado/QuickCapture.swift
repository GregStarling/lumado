import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Shared by the Dock window and the menu bar popover.
struct QuickCapture: View {
  static let size = CGSize(width: 408, height: 510)
  enum Action: Equatable {
    case screenshot, timedScreenshot, scroll, window, display, video, gif, stop
    case launcher, locate, library, settings, updates, setup, uploads, sharing, paste, importFile, quit
    case open(Capture)
    case save(Capture)
    case share(Capture)
    case recapture(Capture)
    case delete(Capture)
  }
  @ObservedObject var studio: Studio
  @ObservedObject var recorder: RecordingController
  @ObservedObject var access: MacAccess
  var shortcuts: Shortcuts? = nil
  var isPopover = false
  let perform: (Action) -> Void
  @FocusState private var searching: Bool
  @State var query = ""
  @State private var expanded = false
  private let previewLimit = 4
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var dragOver = false
  private var matchingCaptures: [Capture] {
    // Keep the common unfiltered path a constant-time array copy.
    query.isEmpty ? studio.items : studio.items.filter { $0.matches(query) }
  }
  private var recording: Bool { recorder.phase == .recording || recorder.phase == .paused }
  private var captureHint: String {
    switch recorder.phase {
    case .recording: return "Choose Stop when you’re finished."
    case .paused: return "Choose Show controls to resume."
    default:
      return access.state.screen
        ? "Choose Screenshot, then drag to select an area."
        : "Choose Screenshot to set up screen access."
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        if recorder.showsSetup {
          Button(action: recorder.close) {
            Label("Quick Capture", systemImage: "chevron.left")
              .font(.system(size: 14, weight: .medium))
          }.buttonStyle(.plain).foregroundStyle(Color.sapphire)
            .accessibilityLabel("Back to Quick Capture").keyboardShortcut(.cancelAction)
        } else {
          LumadoWordmark()
        }
        Spacer()
        if isPopover {
          Button {
            perform(.launcher)
          } label: {
            Label("Open App", systemImage: "macwindow")
              .font(.system(size: 12, weight: .medium))
              .padding(.horizontal, 8)
              .frame(height: 24)
              .background(Color.sapphire.opacity(0.10), in: Capsule())
              .foregroundStyle(Color.sapphire)
              .fixedSize()
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Open App")
          .help("Open Lumado in its own window")
        }
        Glyph("arrow.up.circle", "Uploads") { perform(.uploads) }
        Glyph("gearshape", "Settings — shortcuts & auto-copy (⌘,)") { perform(.settings) }
        Menu {
          if isPopover {
            Button("Open App") { perform(.launcher) }
          } else {
            Button("Find Lumado in Menu Bar") { perform(.locate) }
          }
          Button("Paste image or file") { perform(.paste) }
          Button("Import file…") { perform(.importFile) }
          Button("Sharing destinations…") { perform(.sharing) }
          Button("Open library") { perform(.library) }
          Divider()
          Button("Check for Updates…") { perform(.updates) }
          Button("Quit Lumado") { perform(.quit) }
        } label: {
          Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 24, height: 30)
        }.tint(Color.secondaryInk).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
      }.padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 9)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: recorder.showsSetup)
      HStack(spacing: 3) {
        tool(
          "Screenshot", "camera.viewfinder", .screenshot,
          primary: !recorder.showsSetup && !recording, hint: shortcutHelp("Capture region", 0))
        tool(
          "Record", "video.fill", .video,
          primary: recorder.showsSetup && !recorder.options.gif, hint: shortcutHelp("Record screen", 3))
        tool(
          "GIF", "rectangle.stack.fill", .gif, primary: recorder.showsSetup && recorder.options.gif,
          hint: "Record an animated GIF")
      }.padding(5).actionDeck().padding(.horizontal, 14)
      ZStack {
        if recorder.showsSetup {
          RecordPalette(model: recorder).transition(.opacity)
        } else {
          home.transition(.opacity)
        }
      }.animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: recorder.showsSetup)
    }.frame(width: Self.size.width, height: Self.size.height)
      .lumadoStage()
  }
  private var home: some View {
    let recent = matchingCaptures
    return VStack(spacing: 0) {
      HStack(spacing: 6) {
        shortcut("Window", "macwindow", .window, hint: shortcutHelp("Capture window", 1))
        Spacer(minLength: 0)
        shortcut("Full Screen", "display", .display, hint: shortcutHelp("Capture display", 2))
        Spacer(minLength: 0)
        shortcut("Scroll", "arrow.up.and.down", .scroll, hint: "Capture a scrolling area")
        Spacer(minLength: 0)
        shortcut("5s Timer", "timer", .timedScreenshot, hint: "Take a screenshot after a five-second countdown")
          .accessibilityLabel("Screenshot in 5 seconds")
      }.padding(.horizontal, 19).frame(height: 40)
      if recording {
        HStack {
          let paused = recorder.phase == .paused
          Image(systemName: paused ? "pause.circle.fill" : "record.circle.fill")
            .foregroundStyle(paused ? Color.secondaryInk : Color.reviewInk)
            .accessibilityHidden(true)
          Text(paused ? "Paused" : "Recording")
          Text(recorder.timerText).monospacedDigit()
          Spacer()
          Button("Show controls") { perform(.video) }.buttonStyle(QuietAction())
          Button("Stop", systemImage: "stop.fill") { perform(.stop) }.buttonStyle(PrimaryAction())
        }.padding(.horizontal, 18).padding(.bottom, 7)
      }
      Divider().padding(.horizontal, 18)
      if !studio.items.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(Color.secondaryInk)
          TextField("Search captures", text: $query)
            .textFieldStyle(.plain).focused($searching).accessibilityLabel("Search captures")
          if !query.isEmpty {
            Button {
              query = ""
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(
                width: 24, height: 24)
            }.buttonStyle(.plain).accessibilityLabel("Clear search")
          }
        }.padding(.horizontal, 10).frame(height: 30)
          .searchSurface(focused: searching)
          .padding(.horizontal, 18).padding(.top, recording ? 7 : 11)
        HStack {
          Text(query.isEmpty ? "Recent captures" : "Search results").font(
            .system(size: 15, weight: .semibold))
          Spacer()
          if recent.count > previewLimit {
            Button(expanded ? "Show less" : "+\(recent.count - previewLimit) more") {
              expanded.toggle()
            }.buttonStyle(.plain).foregroundStyle(Color.sapphire).frame(minHeight: 24).padding(.trailing, 8)
          }
          Button("Open library") { perform(.library) }.buttonStyle(.plain).foregroundStyle(Color.sapphire)
            .frame(minHeight: 24).help(shortcutHelp("Open library", 4))
        }.frame(height: 26).padding(.horizontal, 18).padding(.top, recording ? 4 : 7).padding(.bottom, 3)
      }
      if recent.isEmpty {
        VStack(spacing: 8) {
          if query.isEmpty {
            LumadoMark(size: recording ? 128 : 156).padding(.bottom, 5)
          } else {
            Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(Color.secondaryInk)
          }
          Text(query.isEmpty ? "Your captures will appear here" : "No matching captures")
            .font(.system(size: 20, weight: .semibold, design: .rounded))
          if query.isEmpty {
            Text(captureHint).foregroundStyle(Color.secondaryInk)
              .contentTransition(.opacity)
              .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: captureHint)
            HStack(spacing: 14) {
              Button("Try a sample") {
                studio.addSample()
                perform(.library)
              }.buttonStyle(.plain).foregroundStyle(Color.sapphire).frame(minHeight: 24)
              Button("Shortcuts & auto-copy…") {
                perform(.settings)
              }.buttonStyle(.plain).foregroundStyle(Color.secondaryInk).frame(minHeight: 24)
            }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: recording ? 1 : 2) {
            ForEach(recent.prefix(expanded ? recent.count : previewLimit)) { item in
              RecentRow(studio: studio, item: item, perform: perform, compact: recording)
            }
          }.padding(.horizontal, 9)
        }
      }
      Divider()
      HStack {
        Button {
          perform(.importFile)
        } label: {
          Label("Import file", systemImage: "plus.circle").frame(minHeight: 26)
        }.buttonStyle(.plain)
        Spacer(minLength: 4)
        if !studio.notice.isEmpty {
          Text(studio.notice).font(.callout).foregroundStyle(Color.sapphire)
            .lineLimit(2).help(studio.notice).transition(.opacity)
        } else if access.state.screen {
          Text("or drop files here").foregroundStyle(Color.secondaryInk).font(.callout)
        }
        if !access.state.screen {
          Spacer(minLength: 4)
          Button {
            perform(.setup)
          } label: {
            if studio.notice.isEmpty {
              Label("Set up screen access", systemImage: "display").fontWeight(.medium)
                .frame(minHeight: 26)
            } else {
              Image(systemName: "display").frame(width: 26, height: 26)
            }
          }.buttonStyle(.plain).foregroundStyle(Color.sapphire)
            .accessibilityLabel("Set up screen access").help("Set up screen access")
        }
      }.padding(.horizontal, 18).frame(height: 40)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: studio.notice.isEmpty)
    }
    .overlay {
      if dragOver {
        RoundedRectangle(cornerRadius: 10).stroke(Color.sapphire, lineWidth: 4).allowsHitTesting(
          false)
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: studio.items.isEmpty)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: recording)
    .onChange(of: query) { expanded = false }
    .onChange(of: studio.items.isEmpty) { _, empty in
      if empty {
        query = ""
        expanded = false
      }
    }
    .onDrop(of: [.fileURL], isTargeted: $dragOver) { providers in
      for provider in providers {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          if let url, url.isFileURL { DispatchQueue.main.async { studio.ingest(url) } }
        }
      }
      return true
    }
  }
  private func shortcutHelp(_ title: String, _ index: Int) -> String {
    guard let key = shortcuts?.label(for: index) else { return title }
    return "\(title) (\(key))"
  }
  private func tool(
    _ name: String, _ symbol: String, _ action: Action, primary: Bool = false, hint: String? = nil
  ) -> some View {
    Button {
      perform(action)
    } label: {
      VStack(spacing: 5) {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 23)
          .symbolRenderingMode(.monochrome)
          .foregroundStyle((primary && !recorder.showsSetup ? Color.white : Color.sapphire).gradient)
          .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
        Text(name).font(.system(size: 12, weight: .semibold))
      }
      .frame(maxWidth: .infinity).frame(height: 57)
      .foregroundStyle(primary ? (recorder.showsSetup ? Color.sapphire : Color.white) : Color.primary)
      .contentShape(Rectangle())
    }.buttonStyle(
      QuickToolStyle(
        primary: primary && !recorder.showsSetup, selected: primary && recorder.showsSetup)
    ).accessibilityLabel(name)
      .help(hint ?? name)
      .accessibilityAddTraits(recorder.showsSetup && primary ? .isSelected : [])
  }
  private func shortcut(
    _ name: String, _ symbol: String, _ action: Action, hint: String? = nil
  ) -> some View {
    Button {
      perform(action)
    } label: {
      Label(name, systemImage: symbol).font(.system(size: 12, weight: .medium))
        .foregroundStyle(Color.secondaryInk)
        .frame(minHeight: 28).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name).help(hint ?? name)
  }
}

private struct QuickToolStyle: ButtonStyle {
  let primary: Bool
  let selected: Bool
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
    configuration.label
      .background {
        if primary {
          Color.clear.commandSurface(radius: 15)
        } else if selected || hovering {
          shape.fill(Color.sapphire.opacity(selected ? 0.15 : 0.08))
        }
      }
      .brightness(configuration.isPressed ? -0.10 : (hovering && primary ? 0.02 : 0))
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: selected)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: primary)
      .onHover { hovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
  }
}

private struct RecentRow: View {
  @ObservedObject var studio: Studio
  let item: Capture
  let perform: (QuickCapture.Action) -> Void
  let compact: Bool
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    HStack(spacing: 4) {
      Button {
        perform(.open(item))
      } label: {
        HStack(spacing: 10) {
          Group {
            if item.image, let thumb = NSImage(contentsOf: studio.library.thumb(item)) {
              Image(nsImage: thumb).resizable().scaledToFill()
            } else {
              Image(
                systemName: item.movie ? "film" : item.suffix == "gif" ? "rectangle.stack" : "doc"
              )
              .foregroundStyle(.secondary)
            }
          }.frame(width: 60, height: 40).background(.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
          VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            Text(item.title).lineLimit(2).multilineTextAlignment(.leading)
              .font(.system(size: 13, weight: .medium))
            HStack(spacing: 8) {
              Text(item.created, format: .dateTime.month(.abbreviated).day().hour().minute())
              Text(item.suffix.uppercased())
              Text("v\(item.version)").fontWeight(.medium).foregroundStyle(Color.actionBlue)
            }.font(.system(size: 11.5)).foregroundStyle(Color.secondaryInk).lineLimit(1)
          }
          Spacer(minLength: 0)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help("Click to open \(item.display), or drag into any chat or app")
        .accessibilityLabel("Open \(item.display)")
        .onDrag {
          studio.dragProvider(for: item)
        } preview: {
          Group {
            if item.image, let thumb = NSImage(contentsOf: studio.library.thumb(item)) {
              Image(nsImage: thumb).resizable().scaledToFit()
                .frame(maxWidth: 160, maxHeight: 110)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
              Label(item.title, systemImage: item.movie ? "film" : "photo")
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
          }
        }
      Group {
        Glyph("doc.on.doc", item.image ? "Copy image" : "Copy file") { studio.copy(item) }
        if let link = item.shared {
          Glyph("link", "Copy shared link") { studio.copyString(link.absoluteString) }
        } else {
          Glyph("square.and.arrow.up", "Share \(item.display)") { perform(.share(item)) }
        }
        Menu {
          Button(item.image ? "Edit" : "Open") { perform(.open(item)) }
          Button("Save as…") { perform(.save(item)) }
          Button("Share…") { perform(.share(item)) }
          if item.region != nil { Button("Recapture region") { perform(.recapture(item)) } }
          if !item.text.isEmpty { Button("Copy recognized text") { studio.copyString(item.text) } }
          Divider()
          Button("Delete this version…", role: .destructive) { perform(.delete(item)) }
        } label: {
          Image(systemName: "ellipsis").frame(width: 24, height: 28)
        }.tint(Color.secondaryInk).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
          "More actions for \(item.display)")
      }.foregroundStyle(hovering ? Color.actionBlue : Color.secondaryInk)
    }.padding(.horizontal, 9).frame(height: compact ? 47 : 55)
      .background(
        hovering ? Color.actionBlue.opacity(0.09) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .onHover { hovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
      .contextMenu {
        Button(item.image ? "Edit" : "Open") { perform(.open(item)) }
        Button(item.image ? "Copy image" : "Copy file") { studio.copy(item) }
        Button("Save as…") { perform(.save(item)) }
        Button("Share…") { perform(.share(item)) }
        if item.region != nil { Button("Recapture region") { perform(.recapture(item)) } }
        if !item.text.isEmpty { Button("Copy recognized text") { studio.copyString(item.text) } }
        Divider()
        Button("Delete this version…", role: .destructive) { perform(.delete(item)) }
      }
  }
}
