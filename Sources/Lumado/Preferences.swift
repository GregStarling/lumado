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
    if self.bindings.isEmpty { return }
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
  let update: () -> Void
  @State var login = SMAppService.mainApp.status
  @State var issue = ""
  @ObservedObject var access: MacAccess
  let setup: () -> Void
  @AppStorage("afterCapture") var after = "preview"
  var body: some View {
    Form {
      Section("Capture") {
        HStack {
          Text("After a screenshot")
          Spacer()
          Picker("After a screenshot", selection: $after) {
            Text("Floating preview").tag("preview")
            Text("Open in editor").tag("editor")
            Text("Copy automatically").tag("copy")
          }.labelsHidden()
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
            })).toggleStyle(SkyCheckbox())
        if login == .requiresApproval {
          Button("Approve Lumado in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !issue.isEmpty { Text(issue).foregroundStyle(Color.reviewInk) }
        Text(
          "Lumado keeps editable originals and recognized text in your local library. Delete a version to remove its local files."
        ).font(.callout).foregroundStyle(Color.secondaryInk)
      }
      Section("Access on this Mac") {
        HStack {
          Label("Screen Recording", systemImage: "display")
          Spacer()
          if access.state.screen {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.actionBlue)
              .accessibilityLabel("Allowed")
            Button("Settings…") { access.openPane() }.buttonStyle(.link).foregroundStyle(Color.actionBlue).accessibilityLabel(
              "Open Screen Recording settings")
          } else {
            Button("Set up…", action: setup).buttonStyle(PrimaryAction()).accessibilityLabel("Set up screen access")
          }
        }
        ForEach(MediaPermission.allCases, id: \.self) { device in
          DeviceAccessRow(access: access, device: device)
        }
        if !access.message.isEmpty { Text(access.message).font(.callout) }
      }
      Section("Global shortcuts (⌥⇧⌘)") {
        ForEach(Shortcuts.commands.indices, id: \.self) { i in
          HStack {
            Text(Shortcuts.commands[i])
            Spacer()
            if shortcuts.issues.contains(i) { Text("Unavailable").foregroundStyle(Color.reviewInk) }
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
          Button("Sharing destinations…", action: sharing).buttonStyle(.link).foregroundStyle(Color.actionBlue)
          Spacer()
          if let version = MacUpdate.installedVersion {
            Text("Lumado \(version)").font(.callout).foregroundStyle(Color.secondaryInk)
          }
          Button("Check for Updates…", action: update).buttonStyle(.link).foregroundStyle(Color.actionBlue)
        }
      }
    }.formStyle(SkyForm())
      .frame(width: 510, height: 640).lumadoStage()
      .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
        login = SMAppService.mainApp.status
        access.refresh()
      }
  }
}

struct QuickLookCard: View {
  @ObservedObject var s: Studio
  var item: Capture
  let image: CGImage
  var close: () -> Void
  var body: some View {
    VStack(spacing: 6) {
      Group {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: 7)).captureEdge(radius: 8)
          .frame(width: 264, height: 132)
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
        Button("Edit") { open() }.buttonStyle(PrimaryAction())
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
        Glyph("square.and.arrow.up", "Share") {
          close()
          s.presentDelivery(item)
        }
        Spacer()
        Glyph("xmark", "Dismiss") { close() }
      }
    }.padding(11).frame(width: 288).lumadoStage()
      .clipShape(RoundedRectangle(cornerRadius: 19))
  }
  func open() {
    close()
    s.select(item)
    s.onOpen()
  }
}
