import AVFoundation
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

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
  func label(for index: Int) -> String? {
    guard choices.indices.contains(index), !choices[index].isEmpty, !issues.contains(index) else {
      return nil
    }
    return "⌥⇧⌘" + choices[index]
  }
}
@MainActor enum DeleteConfirmation {
  static let key = "confirmBeforeDeleting"

  static func shouldPrompt(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: key) as? Bool ?? true
  }

  static func setPrompt(_ value: Bool, defaults: UserDefaults = .standard) {
    defaults.set(value, forKey: key)
  }

  static func makeAlert(for item: Capture) -> NSAlert {
    let alert = NSAlert()
    let title = item.title.split(whereSeparator: \.isNewline).joined(separator: " ")
    let label = title.count > 128 ? "\(title.prefix(84))…\(title.suffix(40))" : title
    alert.messageText = "Delete version \(item.version) from this Mac?"
    alert.informativeText =
      "“\(label)”\n\nThis removes the editable original and local edits. Shared files and queued uploads stay as they are."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Delete").hasDestructiveAction = true
    alert.showsSuppressionButton = true
    alert.suppressionButton?.title = "Don’t ask me again"
    alert.styleForLumado()
    return alert
  }

  static func resolve(
    response: NSApplication.ModalResponse, suppress: Bool,
    defaults: UserDefaults = .standard, onDelete: () -> Void
  ) {
    guard response == .alertSecondButtonReturn else { return }
    if suppress { setPrompt(false, defaults: defaults) }
    onDelete()
  }

  static func request(
    for item: Capture, in window: NSWindow?, defaults: UserDefaults = .standard,
    onDelete: @escaping () -> Void
  ) {
    guard shouldPrompt(defaults: defaults) else {
      onDelete()
      return
    }
    let alert = makeAlert(for: item)
    if let window, window.isVisible {
      alert.beginSheetModal(for: window) { response in
        resolve(
          response: response, suppress: alert.suppressionButton?.state == .on,
          defaults: defaults, onDelete: onDelete)
      }
    } else {
      NSApp.activate(ignoringOtherApps: true)
      let response = alert.runLumadoModal()
      resolve(
        response: response, suppress: alert.suppressionButton?.state == .on,
        defaults: defaults, onDelete: onDelete)
    }
  }
}

@MainActor enum DockVisibility {
  static let key = "showInDock"

  static func showsInDock(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: key) as? Bool ?? true
  }

  static func policy(showsInDock: Bool) -> NSApplication.ActivationPolicy {
    showsInDock ? .regular : .accessory
  }

  static func apply(
    showsInDock: Bool, defaults: UserDefaults = .standard,
    setPolicy: ((NSApplication.ActivationPolicy) -> Bool)? = nil
  ) {
    defaults.set(showsInDock, forKey: key)
    let next = policy(showsInDock: showsInDock)
    if let setPolicy {
      _ = setPolicy(next)
    } else {
      _ = NSApp.setActivationPolicy(next)
    }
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
  @AppStorage(DeleteConfirmation.key) var confirmBeforeDeleting = true
  @AppStorage(DockVisibility.key) var showInDock = true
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
        Toggle("Confirm before deleting versions", isOn: $confirmBeforeDeleting)
          .toggleStyle(SkyCheckbox())
        Toggle(
          "Show in Dock",
          isOn: Binding(
            get: { showInDock },
            set: { value in
              showInDock = value
              DockVisibility.apply(showsInDock: value)
              NSApp.activate(ignoringOtherApps: true)
            })
        )
        .toggleStyle(SkyCheckbox())
        .help("Turn off to keep Lumado in the menu bar only. You can still open it from Spotlight or Applications.")
        Text(
          "Turn off Show in Dock to keep Lumado in the menu bar only. Lumado keeps editable originals and recognized text in your local library."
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
      .frame(width: 510, height: 680).lumadoStage()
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
  var copied = false
  var close: () -> Void

  /// Provide both a temporary PNG file URL (for chat/browser/Finder dropzones)
  /// and raw PNG data (for image-only pasteboards/apps).
  @MainActor static func dragProvider(
    for item: Capture, image: CGImage, exportURL: () throws -> URL
  ) -> NSItemProvider {
    let provider: NSItemProvider
    if let url = try? exportURL() {
      provider = NSItemProvider(object: url as NSURL)
    } else {
      provider = NSItemProvider()
    }
    provider.suggestedName = item.title + ".png"
    provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) {
      completion in
      do { completion(try Raster.encode(image), nil) } catch { completion(nil, error) }
      return nil
    }
    return provider
  }

  var body: some View {
    VStack(spacing: 6) {
      Group {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: 7)).captureEdge(radius: 8)
          .frame(width: 264, height: 132)
          .help("Drag into a chat or app, or click to edit")
          .onTapGesture { open() }
          .onDrag {
            Self.dragProvider(for: item, image: image) { try s.exported(item) }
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
      HStack(spacing: 4) {
        if copied {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(Color.sapphire)
          Text("Copied · drag preview into any chat")
            .foregroundStyle(Color.secondaryInk)
        } else {
          Text("Drag to drop · auto-copy in")
            .foregroundStyle(Color.secondaryInk)
          Button("Settings…") {
            close()
            s.onSettings()
          }
          .buttonStyle(.link)
          .foregroundStyle(Color.sapphire)
        }
        Spacer(minLength: 0)
      }
      .font(.system(size: 11))
      .padding(.top, 1)
    }.padding(11).frame(width: 288).lumadoStage()
      .clipShape(RoundedRectangle(cornerRadius: 19))
  }
  func open() {
    close()
    s.select(item)
    s.onOpen()
  }
}
