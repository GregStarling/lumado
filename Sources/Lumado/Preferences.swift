import AVFoundation
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct ShortcutCombo: Codable, Equatable, Hashable {
  let keyCode: Int
  let modifiers: UInt32
  let keyLabel: String

  static let defaultModifiers = UInt32(cmdKey | shiftKey | optionKey)

  var display: String {
    var out = ""
    if modifiers & UInt32(controlKey) != 0 { out += "⌃" }
    if modifiers & UInt32(optionKey) != 0 { out += "⌥" }
    if modifiers & UInt32(shiftKey) != 0 { out += "⇧" }
    if modifiers & UInt32(cmdKey) != 0 { out += "⌘" }
    return out + keyLabel
  }

  /// Convert an AppKit keyDown event into a global shortcut combo.
  /// Requires Command or Control (or a Function key) so normal typing is never captured.
  @MainActor static func from(event: NSEvent) -> ShortcutCombo? {
    let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
    let code = Int(event.keyCode)
    guard let keyLabel = Shortcuts.label(forKeyCode: code) else { return nil }
    var carbon: UInt32 = 0
    if flags.contains(.control) { carbon |= UInt32(controlKey) }
    if flags.contains(.option) { carbon |= UInt32(optionKey) }
    if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
    if flags.contains(.command) { carbon |= UInt32(cmdKey) }
    let hasPrimaryModifier = flags.contains(.command) || flags.contains(.control)
    let isFunctionKey = Shortcuts.functionKeyCodes.contains(code)
    guard hasPrimaryModifier || isFunctionKey else { return nil }
    return ShortcutCombo(keyCode: code, modifiers: carbon, keyLabel: keyLabel)
  }
}

enum SystemShortcutConflict {
  struct BuiltIn: Equatable {
    let symbolicID: String
    let keyCode: Int
    let modifiers: UInt32
    let name: String
  }

  /// Default macOS Screenshot symbolic hotkeys (System Settings → Keyboard → Keyboard Shortcuts → Screenshots).
  static let macOSScreenshots: [BuiltIn] = [
    BuiltIn(
      symbolicID: "28", keyCode: kVK_ANSI_3, modifiers: UInt32(cmdKey | shiftKey),
      name: "Save picture of screen as a file"),
    BuiltIn(
      symbolicID: "29", keyCode: kVK_ANSI_3, modifiers: UInt32(cmdKey | shiftKey | controlKey),
      name: "Copy picture of screen to the clipboard"),
    BuiltIn(
      symbolicID: "30", keyCode: kVK_ANSI_4, modifiers: UInt32(cmdKey | shiftKey),
      name: "Save picture of selected area as a file"),
    BuiltIn(
      symbolicID: "31", keyCode: kVK_ANSI_4, modifiers: UInt32(cmdKey | shiftKey | controlKey),
      name: "Copy picture of selected area to the clipboard"),
    BuiltIn(
      symbolicID: "184", keyCode: kVK_ANSI_5, modifiers: UInt32(cmdKey | shiftKey),
      name: "Screenshot and recording options"),
  ]

  /// Returns true when macOS's built-in Screenshot shortcut still claims `combo`.
  /// Read-only inspection of Apple's symbolic hotkeys domain; missing entries mean macOS defaults are enabled.
  static func activeScreenshotConflict(
    for combo: ShortcutCombo, symbolicHotKeys: [String: Any]? = currentSymbolicHotKeys()
  ) -> BuiltIn? {
    for builtIn in macOSScreenshots {
      guard combo.keyCode == builtIn.keyCode, combo.modifiers == builtIn.modifiers else { continue }
      guard let entry = symbolicHotKeys?[builtIn.symbolicID] as? [String: Any] else {
        // Absent from user overrides => macOS default is active.
        return builtIn
      }
      let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? NSNumber)?.boolValue ?? true)
      guard enabled else { continue }
      if let value = entry["value"] as? [String: Any],
        let params = value["parameters"] as? [NSNumber], params.count >= 3
      {
        let assignedCode = params[1].intValue
        let assignedCocoaMods = params[2].uint64Value
        let assignedCarbon = carbonModifiers(fromCocoaMask: assignedCocoaMods)
        if assignedCode == combo.keyCode && assignedCarbon == combo.modifiers {
          return builtIn
        }
        continue
      }
      return builtIn
    }
    return nil
  }

  static func currentSymbolicHotKeys() -> [String: Any]? {
    let domain = "com.apple.symbolichotkeys" as CFString
    CFPreferencesAppSynchronize(domain)
    return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any]
  }

  static func carbonModifiers(fromCocoaMask mask: UInt64) -> UInt32 {
    var carbon: UInt32 = 0
    if mask & (1 << 17) != 0 { carbon |= UInt32(shiftKey) }
    if mask & (1 << 18) != 0 { carbon |= UInt32(controlKey) }
    if mask & (1 << 19) != 0 { carbon |= UInt32(optionKey) }
    if mask & (1 << 20) != 0 { carbon |= UInt32(cmdKey) }
    return carbon
  }

  @MainActor static func openKeyboardSettings() {
    let urls = [
      "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts",
      "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
      "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts",
    ]
    for raw in urls {
      if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
    }
  }
}

@MainActor final class Shortcuts: ObservableObject {
  static let bindingsKey = "shortcutBindings"
  static let commands = [
    "Capture region", "Capture window", "Capture display", "Record screen", "Open library",
  ]
  static let defaultChoices = ["1", "2", "3", "R", "G"]
  static let keys: [(String, Int)] = [
    ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4), ("5", kVK_ANSI_5),
    ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9), ("0", kVK_ANSI_0),
    ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D), ("E", kVK_ANSI_E),
    ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I), ("J", kVK_ANSI_J),
    ("K", kVK_ANSI_K), ("L", kVK_ANSI_L), ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O),
    ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
    ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X), ("Y", kVK_ANSI_Y),
    ("Z", kVK_ANSI_Z),
    ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal), ("[", kVK_ANSI_LeftBracket),
    ("]", kVK_ANSI_RightBracket), ("\\", kVK_ANSI_Backslash), (";", kVK_ANSI_Semicolon),
    ("'", kVK_ANSI_Quote), (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period), ("/", kVK_ANSI_Slash),
    ("`", kVK_ANSI_Grave), ("Space", kVK_Space),
    ("F1", kVK_F1), ("F2", kVK_F2), ("F3", kVK_F3), ("F4", kVK_F4), ("F5", kVK_F5),
    ("F6", kVK_F6), ("F7", kVK_F7), ("F8", kVK_F8), ("F9", kVK_F9), ("F10", kVK_F10),
    ("F11", kVK_F11), ("F12", kVK_F12), ("F13", kVK_F13), ("F14", kVK_F14), ("F15", kVK_F15),
    ("F16", kVK_F16), ("F17", kVK_F17), ("F18", kVK_F18), ("F19", kVK_F19), ("F20", kVK_F20),
  ]
  static let functionKeyCodes: Set<Int> = [
    kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
    kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
  ]
  private static let keyLabelsByCode: [Int: String] = Dictionary(
    uniqueKeysWithValues: keys.map { ($0.1, $0.0) })

  static func label(forKeyCode code: Int) -> String? { keyLabelsByCode[code] }

  @Published var choices: [String]
  @Published private(set) var combos: [ShortcutCombo?]
  @Published var issues = Set<Int>()
  @Published private(set) var systemConflicts = [Int: SystemShortcutConflict.BuiltIn]()
  @Published var recordingIndex: Int?
  private var lastSyncedChoices: [String]
  private var registered = [EventHotKeyRef]()
  var trigger: (Int) -> Void = { _ in }
  var handler: EventHandlerRef?
  private let defaults: UserDefaults
  private let bindings: [(String, Int)]
  private let symbolicHotKeysProvider: () -> [String: Any]?

  init(
    defaults: UserDefaults = .standard, bindings: [(String, Int)]? = nil,
    symbolicHotKeys: @escaping () -> [String: Any]? = SystemShortcutConflict.currentSymbolicHotKeys
  ) {
    self.defaults = defaults
    self.bindings = bindings ?? Self.keys
    self.symbolicHotKeysProvider = symbolicHotKeys
    let table = (bindings?.isEmpty == false) ? bindings! : Self.keys
    let initialCombos: [ShortcutCombo?]
    let initialChoices: [String]
    if let data = defaults.data(forKey: Self.bindingsKey),
      let decoded = try? JSONDecoder().decode([ShortcutCombo?].self, from: data),
      decoded.count == Self.commands.count
    {
      initialCombos = decoded
      initialChoices = decoded.map { $0?.keyLabel ?? "" }
    } else {
      let saved = defaults.stringArray(forKey: "shortcuts")
      let resolved = saved?.count == Self.commands.count ? saved! : Self.defaultChoices
      initialChoices = resolved
      initialCombos = resolved.map { key in
        guard !key.isEmpty, let code = table.first(where: { $0.0 == key })?.1 else { return nil }
        return ShortcutCombo(keyCode: code, modifiers: ShortcutCombo.defaultModifiers, keyLabel: key)
      }
    }
    combos = initialCombos
    choices = initialChoices
    lastSyncedChoices = initialChoices
    if self.bindings.isEmpty {
      refreshConflicts()
      return
    }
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
          DispatchQueue.main.async {
            guard owner.recordingIndex == nil else { return }
            owner.trigger(index)
          }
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

  func set(_ combo: ShortcutCombo?, for index: Int) {
    guard combos.indices.contains(index) else { return }
    combos[index] = combo
    choices[index] = combo?.keyLabel ?? ""
    lastSyncedChoices = choices
    persist()
    register()
  }

  func resetDefaults() {
    let table = bindings.isEmpty ? Self.keys : bindings
    choices = Self.defaultChoices
    combos = Self.defaultChoices.map { key in
      guard let code = table.first(where: { $0.0 == key })?.1 else { return nil }
      return ShortcutCombo(keyCode: code, modifiers: ShortcutCombo.defaultModifiers, keyLabel: key)
    }
    lastSyncedChoices = choices
    persist()
    register()
  }

  /// Assign macOS's familiar ⇧⌘4 (region) and ⇧⌘3 (display) directly without
  /// needing the keypress to bypass macOS's built-in screenshot interceptor.
  func useMacScreenshotDefaults() {
    combos[0] = ShortcutCombo(keyCode: kVK_ANSI_4, modifiers: UInt32(cmdKey | shiftKey), keyLabel: "4")
    combos[2] = ShortcutCombo(keyCode: kVK_ANSI_3, modifiers: UInt32(cmdKey | shiftKey), keyLabel: "3")
    choices[0] = "4"
    choices[2] = "3"
    lastSyncedChoices = choices
    persist()
    register()
  }

  func refreshConflicts() {
    let hotKeys = symbolicHotKeysProvider()
    var next = [Int: SystemShortcutConflict.BuiltIn]()
    for (i, combo) in combos.enumerated() {
      if let combo,
        let conflict = SystemShortcutConflict.activeScreenshotConflict(
          for: combo, symbolicHotKeys: hotKeys)
      {
        next[i] = conflict
      }
    }
    if next != systemConflicts { systemConflicts = next }
  }

  private func syncChoicesIfMutatedDirectly() {
    guard choices != lastSyncedChoices else { return }
    let table = bindings.isEmpty ? Self.keys : bindings
    for i in choices.indices where choices[i] != lastSyncedChoices[i] {
      let key = choices[i]
      if key.isEmpty {
        combos[i] = nil
      } else if let code = table.first(where: { $0.0 == key })?.1 {
        combos[i] = ShortcutCombo(
          keyCode: code, modifiers: ShortcutCombo.defaultModifiers, keyLabel: key)
      } else {
        combos[i] = nil
      }
    }
    lastSyncedChoices = choices
  }

  private func persist() {
    defaults.set(choices, forKey: "shortcuts")
    if let encoded = try? JSONEncoder().encode(combos) {
      defaults.set(encoded, forKey: Self.bindingsKey)
    }
  }

  func unregisterAll() {
    for ref in registered { UnregisterEventHotKey(ref) }
    registered = []
  }

  func register() {
    syncChoicesIfMutatedDirectly()
    unregisterAll()
    issues = []
    refreshConflicts()
    guard !bindings.isEmpty else {
      persist()
      return
    }
    var used = Set<ShortcutCombo>()
    for (i, combo) in combos.enumerated() {
      guard let combo else { continue }
      guard handler != nil, used.insert(combo).inserted else {
        issues.insert(i)
        continue
      }
      if systemConflicts[i] != nil {
        issues.insert(i)
        continue
      }
      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(combo.keyCode), combo.modifiers,
        EventHotKeyID(signature: 0x474c_4e54, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref)
      if status == noErr, let ref { registered.append(ref) } else { issues.insert(i) }
    }
    persist()
  }

  func label(for index: Int) -> String? {
    syncChoicesIfMutatedDirectly()
    guard combos.indices.contains(index), let combo = combos[index], !issues.contains(index),
      systemConflicts[index] == nil
    else { return nil }
    return combo.display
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

enum MediaRetention: Int, CaseIterable, Identifiable, Equatable {
  case never = 0
  case days7 = 7
  case days30 = 30
  case days90 = 90
  case days365 = 365

  static let key = "autoDeleteDays"

  var id: Int { rawValue }

  var days: Int? {
    self == .never ? nil : rawValue
  }

  var label: String {
    switch self {
    case .never: return "Off (keep forever)"
    case .days7: return "After 7 days"
    case .days30: return "After 30 days"
    case .days90: return "After 90 days"
    case .days365: return "After 365 days"
    }
  }

  static func current(defaults: UserDefaults = .standard) -> MediaRetention {
    MediaRetention(rawValue: defaults.integer(forKey: key)) ?? .never
  }

  static func set(_ value: MediaRetention, defaults: UserDefaults = .standard) {
    defaults.set(value.rawValue, forKey: key)
  }

  func cutoff(now: Date = Date()) -> Date? {
    guard let days else { return nil }
    return now.addingTimeInterval(-TimeInterval(days) * 86_400)
  }

  func isExpired(_ item: Capture, now: Date = Date()) -> Bool {
    guard let limit = cutoff(now: now) else { return false }
    return item.created < limit
  }

  /// Dedicated Lumado subdirectory inside `$TMPDIR` so temporary export cleanup
  /// only enumerates Lumado's own export folders rather than scanning the entire
  /// shared system `$TMPDIR`.
  static var temporaryExportsRoot: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "Lumado-Exports", isDirectory: true)
  }

  /// Lazily creates `temporaryExportsRoot` with private `0o700` permissions and
  /// creates a unique `Lumado-<UUID>` export folder inside it.
  static func makeTemporaryExportDirectory() throws -> URL {
    let fm = FileManager.default
    let root = temporaryExportsRoot
    if !fm.fileExists(atPath: root.path) {
      try fm.createDirectory(
        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let dir = root.appendingPathComponent("Lumado-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return dir
  }

  /// Removes stale temporary `Lumado-<UUID>` export directories older than `maxAge`.
  @discardableResult
  static func cleanTemporaryExports(
    in directory: URL = MediaRetention.temporaryExportsRoot,
    maxAge: TimeInterval = 86_400,
    now: Date = Date()
  ) -> Int {
    let fm = FileManager.default
    guard
      let entries = try? fm.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
        options: [.skipsHiddenFiles])
    else { return 0 }
    let limit = now.addingTimeInterval(-maxAge)
    var removed = 0
    for url in entries {
      let name = url.lastPathComponent
      guard name.hasPrefix("Lumado-") else { continue }
      let suffix = String(name.dropFirst("Lumado-".count))
      guard UUID(uuidString: suffix) != nil else { continue }
      guard
        let values = try? url.resourceValues(
          forKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]),
        values.isDirectory == true,
        let timestamp = values.contentModificationDate ?? values.creationDate,
        timestamp < limit
      else { continue }
      if (try? fm.removeItem(at: url)) != nil { removed += 1 }
    }
    return removed
  }
}

struct PreferencesView: View {
  @ObservedObject var shortcuts: Shortcuts
  let sharing: () -> Void
  let update: () -> Void
  @State var login: SMAppService.Status = .notRegistered
  @State var issue = ""
  @ObservedObject var access: MacAccess
  let setup: () -> Void
  var back: () -> Void = {}
  var openLibrary: () -> Void = {}
  var countExpired: (MediaRetention) -> Int = { _ in 0 }
  var cleanUpNow: (MediaRetention) -> Int = { _ in 0 }
  @AppStorage("afterCapture") var after = "preview"
  @AppStorage(DeleteConfirmation.key) var confirmBeforeDeleting = true
  @AppStorage(DockVisibility.key) var showInDock = true
  @AppStorage(MediaRetention.key) var autoDeleteDays = MediaRetention.never.rawValue
  @State private var expiredCount = 0
  @State private var cleanupMessage = ""
  @State private var keyMonitor: Any?
  @State private var loginRefreshTask: Task<Void, Never>?

  /// Reads `SMAppService.mainApp.status` off `@MainActor` so Settings polling
  /// never stalls the UI thread on XPC round-trips to `smd`.
  static func fetchLoginStatus() async -> SMAppService.Status {
    await Task.detached(priority: .utility) {
      SMAppService.mainApp.status
    }.value
  }
  private var retentionPolicy: MediaRetention {
    MediaRetention(rawValue: autoDeleteDays) ?? .never
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Button(action: back) {
          Label("Back to Lumado", systemImage: "chevron.left")
            .font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.sapphire)
        .accessibilityLabel("Back to Lumado")
        .help("Close Settings and return to Lumado")
        Spacer()
        Button("Open Library", action: openLibrary)
          .buttonStyle(.link)
          .font(.callout)
          .foregroundStyle(Color.actionBlue)
          .help("Open the Lumado library window")
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 10)
      Divider()
      ScrollView {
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
                login = value ? .enabled : .notRegistered
                issue = ""
                refreshLoginStatus(force: true)
              } catch { issue = error.localizedDescription }
            })).toggleStyle(SkyCheckbox())
        if login == .requiresApproval {
          Button("Approve Lumado in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !issue.isEmpty { Text(issue).foregroundStyle(Color.reviewInk) }
        Toggle("Confirm before deleting versions", isOn: $confirmBeforeDeleting)
          .toggleStyle(SkyCheckbox())
        HStack {
          Text("Auto-delete media")
          Spacer()
          Picker("Auto-delete media", selection: $autoDeleteDays) {
            ForEach(MediaRetention.allCases) { option in
              Text(option.label).tag(option.rawValue)
            }
          }.labelsHidden()
        }
        if retentionPolicy != .never {
          HStack(spacing: 8) {
            if expiredCount > 0 {
              Text(
                "\(expiredCount) \(expiredCount == 1 ? "capture" : "captures") older than \(retentionPolicy.rawValue) days ready to remove."
              )
              .font(.caption)
              .foregroundStyle(Color.secondaryInk)
              Spacer(minLength: 4)
              Button("Clean up now") {
                let removed = cleanUpNow(retentionPolicy)
                cleanupMessage =
                  removed > 0
                  ? "Removed \(removed) expired \(removed == 1 ? "capture" : "captures")."
                  : "Nothing to remove right now."
                expiredCount = countExpired(retentionPolicy)
              }
              .buttonStyle(.link)
              .font(.caption.weight(.medium))
              .foregroundStyle(Color.actionBlue)
            } else if !cleanupMessage.isEmpty {
              Text(cleanupMessage)
                .font(.caption)
                .foregroundStyle(Color.secondaryInk)
            } else {
              Text(
                "Local captures older than \(retentionPolicy.rawValue) days are deleted automatically. Shared links and saved copies aren’t affected."
              )
              .font(.caption)
              .foregroundStyle(Color.secondaryInk)
            }
          }
        }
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
        HStack {
          Label("Accessibility (Auto-scroll)", systemImage: "arrow.up.and.down.circle")
          Spacer()
          if access.state.accessibility {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.actionBlue)
              .accessibilityLabel("Allowed")
            Button("Settings…") {
              if let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
              {
                NSWorkspace.shared.open(url)
              }
            }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
              .accessibilityLabel("Open Accessibility settings")
          } else {
            Button("Allow…") {
              if !CGRequestPostEventAccess(),
                let url = URL(
                  string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
              {
                NSWorkspace.shared.open(url)
              }
              access.refresh()
            }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
              .accessibilityLabel("Allow Accessibility for auto-scroll")
          }
        }
        ForEach(MediaPermission.allCases, id: \.self) { device in
          DeviceAccessRow(access: access, device: device)
        }
        if !access.message.isEmpty { Text(access.message).font(.callout) }
      }
      Section {
        HStack(spacing: 10) {
          Text("Click a shortcut and press any key combo.")
            .font(.callout).foregroundStyle(Color.secondaryInk)
          Spacer(minLength: 4)
          Button("Use ⇧⌘4 / ⇧⌘3") {
            stopRecording()
            shortcuts.useMacScreenshotDefaults()
          }.buttonStyle(.link).foregroundStyle(Color.actionBlue).font(.callout)
            .help("Assign ⇧⌘4 to Capture region and ⇧⌘3 to Capture display")
          Button("Reset") {
            stopRecording()
            shortcuts.resetDefaults()
          }.buttonStyle(.link).foregroundStyle(Color.secondaryInk).font(.callout)
            .help("Restore default ⌥⇧⌘ shortcuts")
        }
        if !shortcuts.systemConflicts.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            let sorted = shortcuts.systemConflicts.keys.sorted()
            Text("To let Lumado use Apple’s screenshot shortcuts:")
              .font(.callout.weight(.semibold))
              .foregroundStyle(Color.reviewInk)
            VStack(alignment: .leading, spacing: 4) {
              Text("1. Click **Open Keyboard Shortcuts…** below (a floating guide stays next to System Settings).")
              Text("2. In the Keyboard Shortcuts popup’s **left sidebar**, click **Screenshots** (ignore Dock or Modifier Keys).")
              Text("3. Uncheck the matching Apple shortcut(s) and click **Done**:")
            }
            .font(.caption)
            .foregroundStyle(Color.stageInk)
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
              ForEach(sorted, id: \.self) { index in
                if let combo = shortcuts.combos[index], let builtIn = shortcuts.systemConflicts[index] {
                  Text("• \(combo.display) — uncheck “\(builtIn.name)”")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.stageInk)
                }
              }
            }
            .padding(.leading, 10)
            HStack(spacing: 10) {
              Button("Open Keyboard Shortcuts…") {
                ShortcutConflictGuideController.shared.show(shortcuts: shortcuts)
                SystemShortcutConflict.openKeyboardSettings()
              }.buttonStyle(PrimaryAction())
              Button("Check again") {
                shortcuts.register()
              }.buttonStyle(QuietAction())
            }
          }
          .padding(11)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.reviewInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
          .overlay(
            RoundedRectangle(cornerRadius: 10)
              .strokeBorder(Color.reviewInk.opacity(0.24), lineWidth: 1))
        }
        if let activeIndex = shortcuts.recordingIndex {
          VStack(alignment: .leading, spacing: 6) {
            Text(
              "macOS intercepts ⇧⌘3 and ⇧⌘4 while Apple’s built-in screenshots are on. Assign one directly:"
            )
            .font(.caption)
            .foregroundStyle(Color.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
              Button("Assign ⇧⌘4") {
                stopRecording()
                shortcuts.set(
                  ShortcutCombo(
                    keyCode: kVK_ANSI_4, modifiers: UInt32(cmdKey | shiftKey), keyLabel: "4"),
                  for: activeIndex)
              }.buttonStyle(QuietAction())
              Button("Assign ⇧⌘3") {
                stopRecording()
                shortcuts.set(
                  ShortcutCombo(
                    keyCode: kVK_ANSI_3, modifiers: UInt32(cmdKey | shiftKey), keyLabel: "3"),
                  for: activeIndex)
              }.buttonStyle(QuietAction())
              Button("Use both") {
                stopRecording()
                shortcuts.useMacScreenshotDefaults()
              }.buttonStyle(.link).foregroundStyle(Color.actionBlue).font(.caption.weight(.medium))
            }
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.actionBlue.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
          .overlay(
            RoundedRectangle(cornerRadius: 9)
              .strokeBorder(Color.actionBlue.opacity(0.2), lineWidth: 1))
        }
        ForEach(Shortcuts.commands.indices, id: \.self) { i in
          HStack(spacing: 8) {
            Text(Shortcuts.commands[i])
            Spacer()
            if shortcuts.systemConflicts[i] != nil {
              Button("Used by macOS — Fix…") {
                ShortcutConflictGuideController.shared.show(shortcuts: shortcuts)
                SystemShortcutConflict.openKeyboardSettings()
              }
              .buttonStyle(.link)
              .font(.caption.weight(.medium))
              .foregroundStyle(Color.reviewInk)
            } else if shortcuts.issues.contains(i) {
              Text("Unavailable").font(.caption.weight(.medium)).foregroundStyle(Color.reviewInk)
            }
            ShortcutRecorderRow(
              combo: shortcuts.combos[i],
              isRecording: shortcuts.recordingIndex == i,
              hasIssue: shortcuts.issues.contains(i) || shortcuts.systemConflicts[i] != nil,
              onStart: { startRecording(index: i) },
              onCancel: { stopRecording() },
              onClear: {
                stopRecording()
                shortcuts.set(nil, for: i)
              })
          }
        }
      } header: {
        Text("Global shortcuts")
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
      }
    }
      .frame(width: 510, height: 750).lumadoStage()
      .onAppear {
        expiredCount = countExpired(retentionPolicy)
        refreshLoginStatus(force: true)
      }
      .onChange(of: autoDeleteDays) { _, _ in
        cleanupMessage = ""
        expiredCount = countExpired(retentionPolicy)
      }
      .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
        refreshLoginStatus()
        access.refresh()
        expiredCount = countExpired(retentionPolicy)
        if !shortcuts.systemConflicts.isEmpty && shortcuts.recordingIndex == nil {
          let before = shortcuts.systemConflicts
          shortcuts.refreshConflicts()
          if shortcuts.systemConflicts != before { shortcuts.register() }
        }
      }
      .onDisappear {
        stopRecording()
        loginRefreshTask?.cancel()
        loginRefreshTask = nil
      }
  }

  private func refreshLoginStatus(force: Bool = false) {
    if force {
      loginRefreshTask?.cancel()
      loginRefreshTask = nil
    } else if loginRefreshTask != nil {
      return
    }
    loginRefreshTask = Task {
      let status = await Self.fetchLoginStatus()
      guard !Task.isCancelled else { return }
      loginRefreshTask = nil
      if login != status { login = status }
    }
  }

  private func startRecording(index: Int) {
    stopRecording()
    shortcuts.recordingIndex = index
    shortcuts.unregisterAll()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard let active = shortcuts.recordingIndex else { return event }
      let code = Int(event.keyCode)
      let mods = event.modifierFlags.intersection([.control, .option, .shift, .command])
      if code == kVK_Escape {
        stopRecording()
        return nil
      }
      if (code == kVK_Delete || code == kVK_ForwardDelete) && mods.isEmpty {
        stopRecording()
        shortcuts.set(nil, for: active)
        return nil
      }
      if let combo = ShortcutCombo.from(event: event) {
        stopRecording()
        shortcuts.set(combo, for: active)
        return nil
      }
      NSSound.beep()
      return nil
    }
  }

  private func stopRecording() {
    if let monitor = keyMonitor {
      NSEvent.removeMonitor(monitor)
      keyMonitor = nil
    }
    if shortcuts.recordingIndex != nil {
      shortcuts.recordingIndex = nil
      shortcuts.register()
    }
  }
}

private struct ShortcutRecorderRow: View {
  let combo: ShortcutCombo?
  let isRecording: Bool
  let hasIssue: Bool
  let onStart: () -> Void
  let onCancel: () -> Void
  let onClear: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      Button {
        if isRecording { onCancel() } else { onStart() }
      } label: {
        Text(isRecording ? "Press shortcut…" : (combo?.display ?? "Off"))
          .font(.system(size: 12.5, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(
            isRecording
              ? Color.sapphire
              : (combo == nil ? Color.secondaryInk : Color.stageInk))
          .frame(minWidth: 108, minHeight: 26)
          .padding(.horizontal, 8)
          .background(
            isRecording ? Color.sapphire.opacity(0.12) : Color.white.opacity(0.85),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .strokeBorder(
                isRecording
                  ? Color.sapphire
                  : (hasIssue ? Color.reviewInk.opacity(0.6) : Color.actionBlue.opacity(0.22)),
                lineWidth: isRecording ? 1.5 : 0.75))
      }
      .buttonStyle(.plain)
      .help(isRecording ? "Press any shortcut with ⌘ or ⌃, Delete to clear, or Esc to cancel" : "Click to record a custom shortcut")

      if combo != nil && !isRecording {
        Button(action: onClear) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(Color.secondaryInk.opacity(0.65))
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear shortcut")
        .help("Turn off this shortcut")
      }
    }
  }
}

struct TrackedShortcutConflict: Identifiable, Equatable {
  let index: Int
  let combo: ShortcutCombo
  let builtIn: SystemShortcutConflict.BuiltIn
  var id: Int { index }
}

/// Floats beside System Settings so users can follow the exact sidebar clicks
/// and watch each shortcut flip to a green checkmark as they uncheck Apple's defaults.
@MainActor final class ShortcutConflictGuideController {
  static let shared = ShortcutConflictGuideController()
  private var panel: NSPanel?

  static func trackedItems(from shortcuts: Shortcuts) -> [TrackedShortcutConflict] {
    shortcuts.systemConflicts.keys.sorted().compactMap { index in
      guard let combo = shortcuts.combos[index], let builtIn = shortcuts.systemConflicts[index]
      else { return nil }
      return TrackedShortcutConflict(index: index, combo: combo, builtIn: builtIn)
    }
  }

  func show(shortcuts: Shortcuts) {
    let tracked = Self.trackedItems(from: shortcuts)
    guard !tracked.isEmpty else {
      close()
      return
    }
    close()
    let p = NSPanel(
      contentRect: .zero,
      styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView],
      backing: .buffered, defer: false)
    p.appearance = NSAppearance(named: .aqua)
    p.title = "Switch Mac Screenshot Shortcuts"
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.isMovableByWindowBackground = true
    p.level = .floating
    p.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    let host = NSHostingView(
      rootView: ShortcutConflictGuideView(
        shortcuts: shortcuts,
        tracked: tracked,
        reopenSettings: { SystemShortcutConflict.openKeyboardSettings() },
        close: { [weak self] in self?.close() }))
    p.contentView = host
    p.setContentSize(host.fittingSize)
    let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
      ?? NSScreen.main
    if let area = screen?.visibleFrame {
      let origin = CGPoint(
        x: area.maxX - p.frame.width - 20,
        y: area.maxY - p.frame.height - 24)
      p.setFrameOrigin(origin)
    }
    panel = p
    p.orderFrontRegardless()
  }

  func close() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }
}

struct ShortcutConflictGuideView: View {
  @ObservedObject var shortcuts: Shortcuts
  let tracked: [TrackedShortcutConflict]
  let reopenSettings: () -> Void
  let close: () -> Void

  private var allResolved: Bool {
    tracked.allSatisfy { shortcuts.systemConflicts[$0.index] == nil }
  }

  private func isResolved(_ item: TrackedShortcutConflict) -> Bool {
    shortcuts.systemConflicts[item.index] == nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: allResolved ? "checkmark.circle.fill" : "keyboard")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(allResolved ? Color.sapphire : Color.actionBlue)
        Text(allResolved ? "Lumado shortcuts are active!" : "Turn off Apple’s default shortcuts")
          .font(.system(size: 15, weight: .semibold, design: .rounded))
          .foregroundStyle(Color.stageInk)
        Spacer(minLength: 4)
        Button(action: close) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 15))
            .foregroundStyle(Color.secondaryInk.opacity(0.65))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close guide")
      }

      if allResolved {
        let keys = tracked.map(\.combo.display).joined(separator: " and ")
        Text("You’re all set — \(keys) now trigger Lumado directly.")
          .font(.callout)
          .foregroundStyle(Color.stageInk)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          stepRow("1", "In the Keyboard Shortcuts popup’s **left sidebar**, click **Screenshots** (ignore Dock or Modifier Keys):")

          // Mini visual map of the macOS Keyboard Shortcuts sidebar so users spot Screenshots immediately.
          VStack(alignment: .leading, spacing: 2) {
            sidebarRow("Dock", icon: "dock.rectangle", highlighted: false)
            sidebarRow("Keyboard", icon: "keyboard", highlighted: false)
            sidebarRow("Input Sources", icon: "globe", highlighted: false)
            sidebarRow("Screenshots", icon: "camera.viewfinder", highlighted: true)
            sidebarRow("Spotlight", icon: "magnifyingglass", highlighted: false)
          }
          .padding(7)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.stageInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
          .overlay(
            RoundedRectangle(cornerRadius: 9)
              .strokeBorder(Color.actionBlue.opacity(0.18), lineWidth: 1))

          Text("If the popup isn’t open yet, click **Keyboard Shortcuts…** in System Settings first.")
            .font(.caption2)
            .foregroundStyle(Color.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)

          stepRow("2", "Uncheck these boxes, then click **Done**:")
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        ForEach(tracked) { item in
          let done = isResolved(item)
          HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "square")
              .font(.system(size: 13.5, weight: .semibold))
              .foregroundStyle(done ? Color.sapphire : Color.reviewInk)
            VStack(alignment: .leading, spacing: 1) {
              Text(item.builtIn.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(done ? Color.secondaryInk : Color.stageInk)
                .strikethrough(done)
              Text(done ? "\(item.combo.display) ready in Lumado" : "Uncheck \(item.combo.display)")
                .font(.caption2)
                .foregroundStyle(done ? Color.sapphire : Color.reviewInk)
            }
            Spacer(minLength: 4)
            Text(item.combo.display)
              .font(.system(size: 11.5, weight: .semibold))
              .monospacedDigit()
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(
                (done ? Color.sapphire : Color.reviewInk).opacity(0.12),
                in: RoundedRectangle(cornerRadius: 5))
              .foregroundStyle(done ? Color.sapphire : Color.reviewInk)
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .strokeBorder(
                (done ? Color.sapphire : Color.reviewInk).opacity(0.24), lineWidth: 1))
        }
      }

      HStack {
        if !allResolved {
          Button("Reopen Settings") { reopenSettings() }
            .buttonStyle(.link)
            .font(.callout)
            .foregroundStyle(Color.actionBlue)
        } else {
          Text("Updates automatically").font(.caption).foregroundStyle(Color.secondaryInk)
        }
        Spacer()
        Button(allResolved ? "Done" : "Close", action: close)
          .actionStyle(primary: allResolved)
      }
    }
    .padding(16)
    .frame(width: 344)
    .fixedSize(horizontal: false, vertical: true)
    .lumadoStage()
    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
      guard shortcuts.recordingIndex == nil else { return }
      let before = shortcuts.systemConflicts
      shortcuts.refreshConflicts()
      if shortcuts.systemConflicts != before {
        shortcuts.register()
      }
    }
  }

  private func stepRow(_ number: String, _ text: LocalizedStringKey) -> some View {
    HStack(alignment: .top, spacing: 7) {
      Text(number)
        .font(.system(size: 10.5, weight: .bold))
        .foregroundStyle(.white)
        .frame(width: 17, height: 17)
        .background(Color.actionBlue, in: Circle())
        .padding(.top, 1)
      Text(text)
        .font(.caption)
        .foregroundStyle(Color.stageInk)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func sidebarRow(_ title: String, icon: String, highlighted: Bool) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon)
        .font(.system(size: 10.5, weight: .semibold))
        .frame(width: 14)
      Text(title)
        .font(.system(size: 11.5, weight: highlighted ? .semibold : .regular))
      Spacer()
      if highlighted {
        Text("← Click here")
          .font(.system(size: 10.5, weight: .bold))
      }
    }
    .foregroundStyle(highlighted ? .white : Color.secondaryInk.opacity(0.8))
    .padding(.horizontal, 7)
    .padding(.vertical, highlighted ? 4 : 2)
    .background(
      highlighted ? Color.actionBlue : Color.clear,
      in: RoundedRectangle(cornerRadius: 5, style: .continuous))
  }
}

struct QuickLookCard: View {
  @ObservedObject var s: Studio
  var item: Capture
  let image: CGImage
  var copied = false
  var close: () -> Void

  /// Provide both a temporary PNG file URL (for chat/browser/Finder dropzones)
  /// and raw PNG data (for image-only pasteboards/apps) lazily off `@MainActor`.
  @MainActor static func dragProvider(
    for item: Capture, image: CGImage, uneditedPNGURL: URL? = nil,
    exportURL: @escaping @MainActor () throws -> URL
  ) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = item.title + ".png"
    let fastPNG = (item.image && item.art == Artwork()) ? uneditedPNGURL : nil
    let version = item.version
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.fileURL.identifier, visibility: .all
    ) { completion in
      if let fastPNG, PNGFileFastPath.isValidPNGFile(at: fastPNG) {
        Task.detached(priority: .userInitiated) {
          do {
            let dir = try MediaRetention.makeTemporaryExportDirectory()
            let url = dir.appendingPathComponent("Lumado-v\(version).png")
            do {
              try FileManager.default.copyItem(at: fastPNG, to: url)
              completion(url.dataRepresentation, nil)
            } catch {
              try? FileManager.default.removeItem(at: dir)
              throw error
            }
          } catch {
            completion(nil, error)
          }
        }
      } else {
        Task { @MainActor in
          do {
            let url = try exportURL()
            completion(url.dataRepresentation, nil)
          } catch {
            completion(nil, error)
          }
        }
      }
      return nil
    }
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.png.identifier, visibility: .all
    ) { completion in
      Task.detached(priority: .userInitiated) {
        do {
          if let fastPNG, PNGFileFastPath.isValidPNGFile(at: fastPNG),
            let data = try? Data(contentsOf: fastPNG, options: .mappedIfSafe)
          {
            completion(data, nil)
          } else {
            completion(try Raster.encode(image), nil)
          }
        } catch {
          completion(nil, error)
        }
      }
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
            s.dragProvider(for: item)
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
    if s.selected != item.id {
      s.selectAsync(item)
    } else {
      s.outgoing = nil
      s.reviewing = false
      s.comparing = false
    }
    s.onOpen()
  }
}
