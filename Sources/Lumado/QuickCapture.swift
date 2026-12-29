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
  @State private var query = ""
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
          }.buttonStyle(.plain).foregroundStyle(Color.lumadoAccent)
            .accessibilityLabel("Back to Quick Capture").keyboardShortcut(.cancelAction)
        } else {
          LumadoMark(size: 22)
          Text("Lumado").font(.system(size: 18, weight: .semibold))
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
      HStack(spacing: 7) {
        tool("Screenshot", "viewfinder", .screenshot, primary: !recorder.showsSetup)
        tool("Annotate", "pencil.tip", .annotate)
        tool("Record", "video", .video, primary: recorder.showsSetup && !recorder.options.gif)
        tool("GIF", "rectangle.stack", .gif, primary: recorder.showsSetup && recorder.options.gif)
      }.padding(.horizontal, 14)
      if recorder.showsSetup {
        RecordPalette(model: recorder)
      } else {
        home
      }
    }.frame(width: 408, height: 510)
      .background(Color(nsColor: .windowBackgroundColor)).tint(.lumadoAccent)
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
      }.padding(.horizontal, 21).padding(.vertical, 13)
      if recording {
        HStack {
          Image(systemName: "record.circle.fill").foregroundStyle(.red)
          Text(recorder.phase == .paused ? "Paused" : "Recording")
          Text(recorder.timerText).monospacedDigit()
          Spacer()
          Button("Show controls") { perform(.video) }
          Button("Stop") { perform(.stop) }
        }.padding(.horizontal, 16).padding(.bottom, 10)
      }
      Divider()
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
          .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
          .padding(.horizontal, 15).padding(.top, 13)
        HStack {
          Text(query.isEmpty ? "Recent captures" : "Search results").font(.headline)
          Spacer()
          Button("Open library") { perform(.library) }.buttonStyle(.link).foregroundStyle(
            Color.lumadoAccent)
        }.padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
      }
      if recent.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: query.isEmpty ? "photo.on.rectangle" : "magnifyingglass")
            .font(.system(size: 29, weight: .light)).foregroundStyle(.secondary)
          Text(query.isEmpty ? "Your captures will appear here" : "No matching captures").font(
            .headline)
          if query.isEmpty {
            Text("Choose Screenshot, then drag over an area.").foregroundStyle(.secondary)
            Button("Try a sample") {
              studio.addSample()
              perform(.library)
            }.buttonStyle(.link).foregroundStyle(Color.lumadoAccent)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(recent) { item in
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
                .foregroundStyle(Color.lumadoAccent).fontWeight(.medium)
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
      VStack(spacing: 7) {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 23)
          .foregroundStyle(primary ? Color.white : Color.lumadoAccent)
        Text(name).font(.system(size: 12, weight: .semibold))
      }
      .frame(maxWidth: .infinity).frame(height: 68)
      .foregroundStyle(primary ? Color.white : Color.primary)
      .contentShape(Rectangle())
    }.buttonStyle(QuickToolStyle(primary: primary)).accessibilityLabel(name)
      .accessibilityAddTraits(recorder.showsSetup && primary ? .isSelected : [])
  }
  private func shortcut(_ name: String, _ symbol: String, _ action: Action) -> some View {
    Button {
      perform(action)
    } label: {
      Label(name, systemImage: symbol).font(.system(size: 12, weight: .medium)).contentShape(
        Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name)
  }
}

private struct QuickToolStyle: ButtonStyle {
  let primary: Bool
  @State private var hovering = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(
        primary ? Color.lumado : Color(nsColor: .controlBackgroundColor),
        in: RoundedRectangle(cornerRadius: 11)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 11).stroke(
          hovering ? Color.lumadoAccent : Color.primary.opacity(0.09))
      )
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
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        Image(systemName: "ellipsis").frame(width: 20, height: 26)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More actions for \(item.display)")
    }.padding(.horizontal, 9).frame(height: 54)
      .background(
        hovering ? Color.lumadoAccent.opacity(0.09) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .onHover { hovering = $0 }
  }
}
