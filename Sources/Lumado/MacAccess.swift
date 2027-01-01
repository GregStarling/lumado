import AVFoundation
import AppKit
import SwiftUI

enum MediaPermission: String, CaseIterable {
  case microphone = "Microphone"
  case camera = "Camera"
  var type: AVMediaType { self == .microphone ? .audio : .video }
  var symbol: String { self == .microphone ? "mic" : "video" }
  enum Action: String {
    case request = "Request"
    case settings = "Settings…"
    case restricted = "Restricted"
  }
  func action(for status: AVAuthorizationStatus) -> Action {
    switch status {
    case .notDetermined: .request
    case .restricted: .restricted
    default: .settings
    }
  }
}

struct AccessState: Equatable, Sendable {
  var screen = false
  var accessibility = false
  var microphone: AVAuthorizationStatus = .notDetermined
  var camera: AVAuthorizationStatus = .notDetermined
  subscript(_ device: MediaPermission) -> AVAuthorizationStatus {
    device == .microphone ? microphone : camera
  }
  static func current() -> AccessState {
    AccessState(
      screen: CGPreflightScreenCaptureAccess(),
      accessibility: CGPreflightPostEventAccess(),
      microphone: AVCaptureDevice.authorizationStatus(for: .audio),
      camera: AVCaptureDevice.authorizationStatus(for: .video))
  }
}

@MainActor final class MacAccess: ObservableObject {
  @Published private(set) var state: AccessState
  @Published private(set) var pending: MediaPermission?
  @Published private var unavailablePane: String?
  var message: String {
    guard let pane = unavailablePane else { return "" }
    let name = pane == "ScreenCapture" ? "Screen & System Audio Recording" : pane
    return "In System Settings, open Privacy & Security, then \(name)."
  }
  private let syncRead: (() -> AccessState)?
  private let asyncRead: (@Sendable () -> AccessState)?
  private let request: (AVMediaType) async -> Void
  private let open: (URL) -> Bool
  private var refreshTask: Task<Void, Never>?
  private var needsAnotherRefresh = false

  convenience init(
    request: @escaping (AVMediaType) async -> Void = {
      _ = await AVCaptureDevice.requestAccess(for: $0)
    },
    open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) {
    self.init(asyncRead: { AccessState.current() }, request: request, open: open)
  }

  init(
    asyncRead: @escaping @Sendable () -> AccessState,
    request: @escaping (AVMediaType) async -> Void = {
      _ = await AVCaptureDevice.requestAccess(for: $0)
    },
    open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) {
    self.syncRead = nil
    self.asyncRead = asyncRead
    self.request = request
    self.open = open
    self.state = AccessState()
    refresh()
  }

  init(
    read: @escaping () -> AccessState,
    request: @escaping (AVMediaType) async -> Void = {
      _ = await AVCaptureDevice.requestAccess(for: $0)
    },
    open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
  ) {
    self.syncRead = read
    self.asyncRead = nil
    self.request = request
    self.open = open
    state = read()
  }

  private func apply(_ updated: AccessState) {
    guard state != updated else { return }
    if let pane = unavailablePane {
      let changed = MediaPermission(rawValue: pane).map { state[$0] != updated[$0] }
        ?? (state.screen != updated.screen)
      if changed { unavailablePane = nil }
    }
    state = updated
  }

  func refresh() {
    if let syncRead {
      apply(syncRead())
      return
    }
    guard let reader = asyncRead else { return }
    if refreshTask != nil {
      needsAnotherRefresh = true
      return
    }
    refreshTask = Task { [weak self] in
      let updated = await Task.detached(priority: .userInitiated) {
        reader()
      }.value
      guard let self else { return }
      self.apply(updated)
      self.refreshTask = nil
      if self.needsAnotherRefresh {
        self.needsAnotherRefresh = false
        self.refresh()
      }
    }
  }

  func refreshNow() async {
    if let syncRead {
      apply(syncRead())
      return
    }
    guard let reader = asyncRead else { return }
    let updated = await Task.detached(priority: .userInitiated) {
      reader()
    }.value
    apply(updated)
  }

  func openPane(_ device: MediaPermission? = nil) {
    let key = device?.rawValue ?? "ScreenCapture"
    let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_" + key
    guard let url = URL(string: address), open(url) else {
      unavailablePane = key
      return
    }
    unavailablePane = nil
  }
  func choose(_ device: MediaPermission) async {
    guard pending == nil else { return }
    await refreshNow()
    switch device.action(for: state[device]) {
    case .request:
      pending = device
      await request(device.type)
      pending = nil
      await refreshNow()
    case .settings: openPane(device)
    case .restricted: break
    }
  }
}

struct DeviceAccessRow: View {
  @ObservedObject var access: MacAccess
  let device: MediaPermission
  var body: some View {
    let status = access.state[device]
    let action = device.action(for: status)
    HStack {
      Label(device.rawValue, systemImage: device.symbol)
      Spacer()
      if status == .authorized {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.actionBlue)
          .accessibilityLabel("Allowed")
      } else if status == .denied {
        Text("Off").foregroundStyle(Color.secondaryInk)
      }
      Button(action.rawValue) {
        NSApp.activate(ignoringOtherApps: true)
        Task { await access.choose(device) }
      }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
        .disabled(action == .restricted || access.pending != nil)
        .accessibilityLabel(
          action == .request
            ? "Request " + device.rawValue : device.rawValue + " " + action.rawValue)
    }
  }
}

/// Supply the running app's file URL to System Settings. A reference can
/// be added to a list, but the source never offers to move or delete the app.
final class AppDragSource: NSView, NSDraggingSource {
  let url: URL
  let icon: NSImage
  private var start: NSPoint?
  init(url: URL) {
    self.url = url
    icon = NSWorkspace.shared.icon(forFile: url.path)
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Drag Lumado into Screen & System Audio Recording")
    setAccessibilityHelp("You can also use the plus button in System Settings to choose Lumado.")
  }
  required init?(coder: NSCoder) { fatalError() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
  override func mouseUp(with event: NSEvent) { start = nil }
  func draggingItem(at point: CGPoint) -> NSDraggingItem {
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(
      CGRect(x: point.x - 28, y: point.y - 28, width: 56, height: 56), contents: icon)
    return item
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start,
      hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3
    else { return }
    self.start = nil
    let point = convert(event.locationInWindow, from: nil)
    beginDraggingSession(with: [draggingItem(at: point)], event: event, source: self)
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : []
  }
}

private struct DragSurface: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> AppDragSource { AppDragSource(url: url) }
  func updateNSView(_ view: AppDragSource, context: Context) {}
}

struct AccessGuide: View {
  @ObservedObject var access: MacAccess
  var appURL = Bundle.main.bundleURL
  let done: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Image(systemName: access.state.screen ? "checkmark.circle.fill" : "display")
          .font(.title2).foregroundStyle(Color.actionBlue)
        Text(access.state.screen ? "Screen access is on" : "Set up screen access")
          .font(.system(size: 20, weight: .semibold, design: .rounded))
      }
      if access.state.screen {
        Text("Lumado can take screenshots and record your screen. You choose when to start.")
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("In Privacy & Security, open **Screen & System Audio Recording**.")
          .fixedSize(horizontal: false, vertical: true)
        Button("Open System Settings") { access.openPane() }.buttonStyle(PrimaryAction())
        if appURL.pathExtension == "app" {
          HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path)).resizable().frame(
              width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
              Text("Drag Lumado to the top list").font(.headline)
              Text("Then turn on the switch for Lumado.").font(.callout).foregroundStyle(Color.secondaryInk)
            }
            Spacer(minLength: 0)
            Image(systemName: "hand.draw").font(.title2).foregroundStyle(Color.actionBlue)
          }.padding(10).background(
            Color.actionBlue.opacity(0.07), in: RoundedRectangle(cornerRadius: 18)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 18).stroke(
              Color.actionBlue.opacity(0.65), style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
          )
          .overlay(DragSurface(url: appURL))
        }
        VStack(alignment: .leading, spacing: 10) {
          Text(
            "If Lumado is listed, switch it on. You can also use **+** to add it. Choose **Quit & Reopen** if asked."
          )
          .font(.callout).fixedSize(horizontal: false, vertical: true)
          Text(
            "**Already on?** Reopen Lumado. If access is still missing, select the old Lumado entry, click **−**, then drag this copy back."
          )
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.stageInk).lineSpacing(2)
        .padding(14).background {
          RoundedRectangle(cornerRadius: 12).fill(.white)
            .shadow(color: Color.stageInk.opacity(0.08), radius: 7, y: 2)
        }
      }
      Divider()
      Text("Optional for video").font(.headline)
      ForEach(MediaPermission.allCases, id: \.self) { device in
        DeviceAccessRow(access: access, device: device)
      }
      if !access.message.isEmpty {
        Text(access.message).foregroundStyle(Color.secondaryInk).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        Text("You can change access anytime.").font(.caption).foregroundStyle(Color.secondaryInk)
        Spacer()
        Button("Done", action: done).actionStyle(primary: access.state.screen)
          .keyboardShortcut(.cancelAction)
      }
    }.padding(22).frame(width: 370).fixedSize(horizontal: false, vertical: true)
      .lumadoStage()
  }
}
