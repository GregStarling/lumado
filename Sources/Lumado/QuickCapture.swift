import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Shared by the Dock window and the menu bar popover.
struct QuickCapture: View {
  enum Action: Equatable {
    case screenshot, timedScreenshot, annotate, scroll, window, display, video, gif, stop
    case launcher, locate, library, settings, setup, uploads, sharing, paste, importFile, quit
    case open(Capture)
    case save(Capture)
    case share(Capture)
    case recapture(Capture)
  }
  @ObservedObject var studio: Studio
  @ObservedObject var recorder: RecordingController
  @ObservedObject var access: MacAccess
  let perform: (Action) -> Void
  @State var query = ""
  @State private var expanded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var welcome: Bool {
    studio.items.isEmpty && !access.state.screen && !recorder.showsSetup && recorder.phase == .setup
  }
  private var accent: Color { welcome ? .sapphire : .ice }
  private var secondary: Color { welcome ? Color(red: 0.24, green: 0.33, blue: 0.46) : .mist }
  @State private var dragOver = false
  private var recent: [Capture] {
    Array(studio.items.lazy.filter { $0.matches(query) }.prefix(30))
  }
  private var recording: Bool { recorder.phase == .recording || recorder.phase == .paused }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        if recorder.showsSetup {
          Button(action: recorder.close) {
            Label("Quick Capture", systemImage: "chevron.left")
              .font(.system(size: 14, weight: .medium))
          }.buttonStyle(.plain).foregroundStyle(accent)
            .accessibilityLabel("Back to Quick Capture").keyboardShortcut(.cancelAction)
        } else {
          LumadoMark(size: 25)
          Text("Lumado").font(.system(size: 19, weight: .semibold, design: .rounded))
        }
        Spacer()
        Glyph("arrow.up.circle", "Uploads") { perform(.uploads) }
        Glyph("gearshape", "Settings") { perform(.settings) }
        Menu {
          Button("Find Lumado in Menu Bar") { perform(.locate) }
          Button("Paste image or file") { perform(.paste) }
          Button("Import file…") { perform(.importFile) }
          Button("Sharing destinations…") { perform(.sharing) }
          Button("Open library") { perform(.library) }
          Divider()
          Button("Quit Lumado") { perform(.quit) }
        } label: {
          Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 24, height: 30)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
      }.padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 9)
      HStack(spacing: 3) {
        tool("Screenshot", "viewfinder", .screenshot, primary: !recorder.showsSetup)
        tool("Annotate", "pencil.tip", .annotate)
        tool("Record", "video", .video, primary: recorder.showsSetup && !recorder.options.gif)
        tool("GIF", "rectangle.stack", .gif, primary: recorder.showsSetup && recorder.options.gif)
      }.padding(.horizontal, 18).padding(.vertical, 5)
      ZStack {
        if recorder.showsSetup {
          RecordPalette(model: recorder).transition(.opacity)
        } else {
          home.transition(.opacity)
        }
      }.animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: recorder.showsSetup)
    }.frame(width: 408, height: 510)
      .lumadoStage(welcome: welcome)
  }
  private var home: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        shortcut("Window", "macwindow", .window)
        Spacer(minLength: 0)
        shortcut("Full Screen", "display", .display)
        Spacer(minLength: 0)
        shortcut("Scroll", "arrow.up.and.down", .scroll)
        Spacer(minLength: 0)
        shortcut("5s Timer", "timer", .timedScreenshot)
          .help("Take a screenshot after a five-second countdown")
          .accessibilityLabel("Screenshot in 5 seconds")
      }.padding(.horizontal, 19).frame(height: 40)
      if recording {
        HStack {
          Image(systemName: "record.circle.fill").foregroundStyle(Color.amber)
          Text(recorder.phase == .paused ? "Paused" : "Recording")
          Text(recorder.timerText).monospacedDigit()
          Spacer()
          Button("Show controls") { perform(.video) }
          Button("Stop") { perform(.stop) }
        }.padding(.horizontal, 16).padding(.bottom, 10)
      }
      Divider().padding(.horizontal, 18)
      if !studio.items.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search captures", text: $query)
            .textFieldStyle(.plain).accessibilityLabel("Search captures")
          if !query.isEmpty {
            Button {
              query = ""
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain).accessibilityLabel("Clear search")
          }
        }.padding(.horizontal, 10).frame(height: 30)
          .padding(.horizontal, 9).padding(.vertical, 6)
        Divider().padding(.horizontal, 18)
        HStack {
          Text(query.isEmpty ? "Recent captures" : "Search results").font(.system(size: 16, weight: .semibold))
          Spacer()
          if recent.count > 4 {
            Button(expanded ? "Show less" : "+\(recent.count - 4) more") {
              expanded.toggle()
            }.buttonStyle(.plain).foregroundStyle(accent)
          }
          Button("Open library") { perform(.library) }.buttonStyle(.plain).foregroundStyle(
            accent)
        }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 3)
      }
      if recent.isEmpty {
        VStack(spacing: 8) {
          if query.isEmpty {
            Photographer(size: 152).padding(.bottom, 4)
          } else {
            Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(secondary)
          }
          Text(query.isEmpty ? "Your captures will appear here" : "No matching captures")
            .font(.system(size: 18, weight: .semibold))
          if query.isEmpty {
            Text("Choose Screenshot, then drag over an area.").foregroundStyle(secondary)
            Button("Try a sample") {
              studio.addSample()
              perform(.library)
            }.buttonStyle(.plain).foregroundStyle(accent).frame(minHeight: 24)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(recent.prefix(expanded ? recent.count : 4)) { item in
              RecentRow(studio: studio, item: item, perform: perform)
            }
          }.padding(.horizontal, 9)
        }
      }
      Divider()
      HStack {
        if studio.notice.isEmpty {
          Button {
            perform(.importFile)
          } label: {
            Label("Import file", systemImage: "plus.circle")
          }.buttonStyle(.plain)
          Spacer()
          if access.state.screen {
            Text("or drop files here").foregroundStyle(.secondary).font(.callout)
          } else {
            Button {
              perform(.setup)
            } label: {
              Label("Set up screen access", systemImage: "display")
                .foregroundStyle(accent).fontWeight(.medium)
            }.buttonStyle(.plain).accessibilityLabel("Set up screen access")
          }
        } else {
          Text(studio.notice).font(.callout).lineLimit(1)
          Spacer()
        }
      }.padding(.horizontal, 18).frame(height: 40)
    }
      .overlay {
        if dragOver {
          RoundedRectangle(cornerRadius: 10).stroke(Color.lumado, lineWidth: 4).allowsHitTesting(
            false)
        }
      }
      .onChange(of: query) { expanded = false }
      .onDrop(of: [.fileURL], isTargeted: $dragOver) { providers in
        for provider in providers {
          _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url, url.isFileURL { DispatchQueue.main.async { studio.ingest(url) } }
          }
        }
        return true
      }
  }
  private func tool(_ name: String, _ symbol: String, _ action: Action, primary: Bool = false)
    -> some View
  {
    Button {
      perform(action)
    } label: {
      let wide = action == .screenshot
      let layout = wide ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(spacing: 5))
      layout {
        Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 22)
          .foregroundStyle(primary && !recorder.showsSetup ? Color.white : accent)
        Text(name).font(.system(size: wide ? 14 : 12, weight: .semibold))
      }
      .frame(maxWidth: .infinity).frame(width: wide ? 145 : nil, height: 56)
      .foregroundStyle(primary ? (recorder.showsSetup ? accent : Color.white) : Color.primary)
      .contentShape(Rectangle())
    }.buttonStyle(QuickToolStyle(primary: primary && !recorder.showsSetup, selected: primary && recorder.showsSetup, accent: accent)).accessibilityLabel(name)
      .accessibilityAddTraits(recorder.showsSetup && primary ? .isSelected : [])
  }
  private func shortcut(_ name: String, _ symbol: String, _ action: Action) -> some View {
    Button {
      perform(action)
    } label: {
      Label(name, systemImage: symbol).font(.system(size: 12, weight: .medium))
        .frame(minHeight: 26).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name)
  }
}

private struct QuickToolStyle: ButtonStyle {
  let primary: Bool
  let selected: Bool
  let accent: Color
  @State private var hovering = false
  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
    configuration.label
      .background {
        if primary {
          shape.fill(Color.sapphire.gradient)
            .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
        } else if selected || hovering {
          shape.fill(accent.opacity(selected ? 0.15 : 0.08))
        }
      }
      .brightness(configuration.isPressed ? -0.10 : (hovering && primary ? 0.05 : 0))
      .onHover { hovering = $0 }
  }
}

private struct RecentRow: View {
  @ObservedObject var studio: Studio
  let item: Capture
  let perform: (QuickCapture.Action) -> Void
  @State private var hovering = false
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
          }.frame(width: 55, height: 38).background(.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
          VStack(alignment: .leading, spacing: 3) {
            Text(item.title).lineLimit(1).truncationMode(.tail).fontWeight(.medium)
            HStack(spacing: 8) {
              Text(item.created, format: .dateTime.month(.abbreviated).day().hour().minute())
              Text(item.suffix.uppercased())
              Text("v\(item.version)")
            }.font(.system(size: 11)).foregroundStyle(Color.mist).lineLimit(1)
          }
          Spacer(minLength: 0)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help("Open \(item.display)")
        .accessibilityLabel("Open \(item.display)")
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
      } label: {
        Image(systemName: "ellipsis").frame(width: 24, height: 26)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More actions for \(item.display)")
    }.padding(.horizontal, 9).frame(height: 53)
      .background(
        hovering ? Color.ice.opacity(0.09) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .onHover { hovering = $0 }
  }
}
