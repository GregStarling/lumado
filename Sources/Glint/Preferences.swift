import AVFoundation
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

@MainActor final class Shortcuts: ObservableObject {
  static let commands = [
    "Capture region", "Capture window", "Capture display", "Record screen", "Open library",
  ]
  static let keys: [(String, Int)] = [
    ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4), ("5", kVK_ANSI_5),
    ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9), ("R", kVK_ANSI_R),
    ("G", kVK_ANSI_G), ("S", kVK_ANSI_S), ("X", kVK_ANSI_X), ("C", kVK_ANSI_C), ("V", kVK_ANSI_V),
  ]
  @Published var choices: [String]
  @Published var issues = Set<Int>()
  private var registered = [EventHotKeyRef]()
  var trigger: (Int) -> Void = { _ in }
  var handler: EventHandlerRef?
  private let defaults: UserDefaults
  private let bindings: [(String, Int)]
  init(defaults: UserDefaults = .standard, bindings: [(String, Int)]? = nil) {
    self.defaults = defaults
    self.bindings = bindings ?? Self.keys
    let saved = defaults.stringArray(forKey: "shortcuts")
    choices = saved?.count == 5 ? saved! : ["1", "2", "3", "R", "G"]
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, pointer in
        guard let pointer, let event else { return OSStatus(eventNotHandledErr) }
        var hot = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &hot)
        if status == noErr, hot.signature == 0x474c_4e54 {
          let index = Int(hot.id)
          let owner = Unmanaged<Shortcuts>.fromOpaque(pointer).takeUnretainedValue()
          DispatchQueue.main.async { owner.trigger(index) }
          return noErr
        }
        return OSStatus(eventNotHandledErr)
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    register()
  }
  deinit {
    for ref in registered { UnregisterEventHotKey(ref) }
    if let handler { RemoveEventHandler(handler) }
  }
  func register() {
    for ref in registered { UnregisterEventHotKey(ref) }
    registered = []
    issues = []
    var used = Set<Int>()
    for (i, key) in choices.enumerated() {
      guard let code = bindings.first(where: { $0.0 == key })?.1 else { continue }
      guard handler != nil, used.insert(code).inserted else {
        issues.insert(i)
        continue
      }
      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(code), UInt32(cmdKey | shiftKey | optionKey),
        EventHotKeyID(signature: 0x474c_4e54, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref)
      if status == noErr, let ref { registered.append(ref) } else { issues.insert(i) }
    }
    defaults.set(choices, forKey: "shortcuts")
  }
}
struct PreferencesView: View {
  @ObservedObject var shortcuts: Shortcuts
  let sharing: () -> Void
  let update: (() -> Void)?
  @State var login = SMAppService.mainApp.status
  @State var issue = ""
  @State var screen = CGPreflightScreenCaptureAccess()
  @State var mic = AVCaptureDevice.authorizationStatus(for: .audio)
  @State var camera = AVCaptureDevice.authorizationStatus(for: .video)
  @AppStorage("afterCapture") var after = "preview"
  var body: some View {
    Form {
      Section("Capture") {
        Picker("After a screenshot", selection: $after) {
          Text("Floating preview").tag("preview")
          Text("Open in editor").tag("editor")
          Text("Copy automatically").tag("copy")
        }
        Toggle(
          "Open at login",
          isOn: Binding(
            get: { login == .enabled || login == .requiresApproval },
            set: { value in
              do {
                if value {
                  try SMAppService.mainApp.register()
                } else {
                  try SMAppService.mainApp.unregister()
                }
                login = SMAppService.mainApp.status
                issue = ""
              } catch { issue = error.localizedDescription }
            }))
        if login == .requiresApproval {
          Button("Approve Glint in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        Text(
          "Glint keeps editable originals and recognized text in your local library. Delete a version to remove its local files."
        ).font(.caption).foregroundStyle(.secondary)
      }
      Section("Access on this Mac") {
        access("Screen Recording", screen ? "Allowed" : "Required for capture", "ScreenCapture")
        access("Microphone", status(mic), "Microphone")
        access("Camera", status(camera), "Camera")
      }
      Section("Global shortcuts  ·  ⌥ ⇧ ⌘") {
        ForEach(Shortcuts.commands.indices, id: \.self) { i in
          HStack {
            Text(Shortcuts.commands[i])
            Spacer()
            if shortcuts.issues.contains(i) { Text("Unavailable").foregroundStyle(.red) }
            Picker(
              Shortcuts.commands[i],
              selection: Binding(
                get: { shortcuts.choices[i] },
                set: {
                  shortcuts.choices[i] = $0
                  shortcuts.register()
                })
            ) {
              Text("Off").tag("")
              ForEach(Shortcuts.keys.map { $0.0 }, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 85)
          }
        }
      }
      Section {
        HStack {
          Button("Sharing destinations…", action: sharing)
          Spacer()
          if let update { Button("Check for updates…", action: update) }
        }
      }
    }.formStyle(.grouped).frame(width: 500, height: 610)
      .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
        login = SMAppService.mainApp.status
        screen = CGPreflightScreenCaptureAccess()
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
        camera = AVCaptureDevice.authorizationStatus(for: .video)
      }
  }
  func status(_ value: AVAuthorizationStatus) -> String {
    switch value {
    case .authorized: "Allowed"
    case .notDetermined: "Ask when needed"
    default: "Unavailable"
    }
  }
  func access(_ title: String, _ value: String, _ target: String) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(value).foregroundStyle(.secondary)
      Button("Settings…") {
        NSWorkspace.shared.open(
          URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + target)!)
      }.accessibilityLabel("Open \(title) settings")
    }
  }
}

struct QuickLookCard: View {
  @ObservedObject var s: Studio
  var item: Capture
  let image: CGImage
  var close: () -> Void
  var body: some View {
    VStack(spacing: 7) {
      Group {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
          .frame(width: 264, height: 132).clipShape(RoundedRectangle(cornerRadius: 7))
          .onTapGesture { open() }
          .onDrag {
            let provider = NSItemProvider()
            provider.suggestedName = item.title + ".png"
            provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) {
              completion in
              do { completion(try Raster.encode(image), nil) } catch { completion(nil, error) }
              return nil
            }
            return provider
          }
      }
      HStack(spacing: 4) {
        Button("Edit") { open() }
        Glyph("doc.on.doc", "Copy") {
          s.copy(item)
          close()
        }
        Glyph("square.and.arrow.down", "Save") {
          close()
          s.save(item)
        }
        Glyph("pin", "Pin") {
          s.onPin(image)
          close()
        }
        Glyph("link", "Share") {
          close()
          s.share(item)
        }
        Spacer()
        Glyph("xmark", "Dismiss") { close() }
      }
    }.padding(11).frame(width: 288).background(
      .regularMaterial, in: RoundedRectangle(cornerRadius: 15))
  }
  func open() {
    close()
    s.select(item)
    s.onOpen()
  }
}
