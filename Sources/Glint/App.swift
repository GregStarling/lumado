import AppKit
import SwiftUI

#if canImport(Sparkle)
  import Sparkle
#endif

@main struct GlintMain {
  @MainActor static func main() {
    let app = NSApplication.shared
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-fixtures" {
      app.setActivationPolicy(.prohibited)
      do {
        try Fixture.preview(at: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
      } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
      }
      return
    }
    let delegate = AppDelegate()
    let arguments = CommandLine.arguments.dropFirst()
    let accessibility = arguments.elementsEqual(["--accessibility-fixture"])
    if accessibility || arguments.elementsEqual(["--measure-idle"]) {
      app.setActivationPolicy(.prohibited)
      let fm = FileManager.default
      let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? fm.removeItem(at: root) }
      do {
        try delegate.bootstrap(at: root, isolated: true)
        withExtendedLifetime(delegate) {
          if accessibility {
            let window = delegate.window!
            window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.ignoresMouseEvents = true
            window.order(.below, relativeTo: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
              app.stop(nil)
              if let wake = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)
              {
                app.postEvent(wake, atStart: false)
              }
            }
            app.run()
            window.orderOut(nil)
          } else {
            print("Empty library loaded, measuring for 15 seconds")
            fflush(stdout)
            RunLoop.main.run(until: Date().addingTimeInterval(15))
          }
        }
      } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
      }
      return
    }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor final class DropTarget: NSView {
  var handle: (NSPasteboard) -> Void = { _ in }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    handle(sender.draggingPasteboard)
    return true
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  var studio: Studio!
  var capturer: Screenshot!
  var recorder: RecordingController!
  var sharing: SharingController!
  var shortcuts: Shortcuts!
  var status: NSStatusItem!
  var window: NSWindow!
  var prefs: NSWindow?
  var flyout: NSPanel?
  var pins = [NSPanel]()
  #if canImport(Sparkle)
    var updater: SPUStandardUpdaterController?
  #endif
  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let root = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("Glint")
      try bootstrap(at: root)
    } catch {
      NSAlert(error: error).runModal()
      NSApp.terminate(nil)
    }
  }
  // The idle benchmark starts the same local controllers and empty library
  // in a fresh directory without touching global shortcuts, login or the menu bar.
  func bootstrap(at root: URL, isolated: Bool = false) throws {
    studio = try Studio(at: root)
    let s = studio!
    recorder = RecordingController(directory: root.appendingPathComponent("recordings")) { url in
      let old = s.selected
      s.ingest(url)
      if s.selected == old { throw Problem(s.failure ?? "Import failed.") }
    }
    sharing = SharingController(directory: root) { id, url in s.shared(id, url: url) }
    capturer = Screenshot(s)
    if !isolated {
      capturer.onSettings = { [weak self] in self?.settings() }
      s.onCapture = { [weak self] region, prior in self?.shoot(.area(region, prior)) }
      s.onWindow = { [weak self] in self?.shoot(.window) }
      s.onFull = { [weak self] in self?.shoot(.full) }
      s.onRecord = { [weak self] in self?.record() }
      s.onTrim = { [weak self] url in self?.recorder.trim(url) }
      s.onShare = { [weak self] url, item in
        NSApp.activate(ignoringOtherApps: true)
        self?.sharing.share(file: url, captureID: item.id, title: item.title, groupID: item.group)
      }
      s.onQueue = { [weak self] in self?.sharing.showQueue() }
      s.dismissPreview = { [weak self] in
        self?.flyout?.orderOut(nil)
        self?.flyout = nil
      }
      s.onPreview = { [weak self] item in self?.preview(item) }
      s.onImport = { [weak self] in self?.choose() }
      s.onPin = { [weak self] image in self?.pin(image) }
      s.onSettings = { [weak self] in self?.settings() }
      s.onOpen = { [weak self] in self?.open() }
    }
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered,
      defer: false)
    window.title = "Glint"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: Workspace(s: s).frame(minWidth: 820, minHeight: 520))
    window.contentMinSize = NSSize(width: 820, height: 520)
    window.setContentSize(NSSize(width: 1120, height: 700))
    window.center()
    if isolated {
      window.contentView?.layoutSubtreeIfNeeded()
      return
    }
    shortcuts = Shortcuts()
    shortcuts.trigger = { [weak self] index in self?.performCommand(index) }
    window.setFrameAutosaveName("Glint Library")
    #if canImport(Sparkle)
      if Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
        Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
      {
        updater = SPUStandardUpdaterController(
          startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
      }
    #endif
    menus()
    if !UserDefaults.standard.bool(forKey: "welcomed") {
      open()
      UserDefaults.standard.set(true, forKey: "welcomed")
    }
    recorder.offerRecovery()
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if recorder?.deferQuit() == true { return .terminateLater }
    return .terminateNow
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    open()
    return true
  }
  func application(_ sender: NSApplication, open urls: [URL]) { urls.forEach { studio.ingest($0) } }
  func open() {
    flyout?.orderOut(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }
  func shoot(_ target: Screenshot.Target) {
    flyout?.orderOut(nil)
    capturer.take(target)
  }
  @objc func record() {
    NSApp.activate(ignoringOtherApps: true)
    recorder.show()
  }
  @objc func settings() {
    if prefs == nil {
      var update: (() -> Void)?
      #if canImport(Sparkle)
        if let updater { update = { updater.checkForUpdates(nil) } }
      #endif
      let p = NSWindow(
        contentViewController: NSHostingController(
          rootView: PreferencesView(
            shortcuts: shortcuts, sharing: { [weak self] in self?.sharing.showSettings() },
            update: update)))
      p.title = "Glint Settings"
      p.isReleasedWhenClosed = false
      p.styleMask = [.titled, .closable]
      p.center()
      prefs = p
    }
    NSApp.activate(ignoringOtherApps: true)
    prefs?.makeKeyAndOrderFront(nil)
  }
  @objc func choose() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    if panel.runModal() == .OK { panel.urls.forEach { studio.ingest($0) } }
  }
  @objc func pasteFile() { studio.paste() }
  func performCommand(_ index: Int) {
    switch index {
    case 0: shoot(.area(nil, nil))
    case 1: shoot(.window)
    case 2: shoot(.full)
    case 3: record()
    case 4: open()
    case 5: settings()
    case 6:
      NSApp.activate(ignoringOtherApps: true)
      sharing.showSettings()
    case 7:
      NSApp.activate(ignoringOtherApps: true)
      sharing.showQueue()
    case 8: recorder.stop()
    case 9: choose()
    case 10: pasteFile()
    default: break
    }
  }
  @objc func dispatchItem(_ sender: NSMenuItem) { performCommand(sender.tag) }
  func menuNeedsUpdate(_ menu: NSMenu) {
    for item in menu.items
    where item.tag >= 0 && item.tag < 5 && item.action == #selector(dispatchItem(_:)) {
      let choice = shortcuts.choices[item.tag]
      item.title =
        Shortcuts.commands[item.tag]
        + (choice.isEmpty || shortcuts.issues.contains(item.tag) ? "" : "     ⌥⇧⌘" + choice)
    }
  }
  func dropTarget(frame: CGRect) -> DropTarget {
    let drop = DropTarget(frame: frame)
    drop.autoresizingMask = [.width, .height]
    drop.registerForDraggedTypes([.fileURL, .png, .tiff])
    drop.handle = { [weak self] pb in self?.studio.paste(pb) }
    return drop
  }
  func menus() {
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = status.button {
      button.image = NSImage(
        systemSymbolName: "viewfinder.circle.fill", accessibilityDescription: "Glint")
      button.toolTip = "Glint"
      button.addSubview(dropTarget(frame: button.bounds))
    }
    let menu = NSMenu()
    let names =
      Shortcuts.commands + [
        "Settings…", "Sharing destinations…", "Uploads…", "Stop recording", "Open file…",
        "Paste image or file",
      ]
    for i in [0, 1, 2, 3, 8, 4, 9, 10, 7, 6, 5] {
      if [4, 7].contains(i) { menu.addItem(.separator()) }
      let m = menu.addItem(
        withTitle: names[i], action: #selector(dispatchItem(_:)), keyEquivalent: "")
      m.tag = i
      m.target = self
    }
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Quit Glint", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    menu.delegate = self
    status.menu = menu
    let main = NSMenu()
    let app = NSMenu(title: "Glint")
    let edit = NSMenu(title: "Edit")
    main.addItem(withTitle: "Glint", action: nil, keyEquivalent: "").submenu = app
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    app.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target =
      self
    app.addItem(withTitle: "Import…", action: #selector(choose), keyEquivalent: "o").target = self
    app.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    app.addItem(
      withTitle: "Quit Glint", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    for (name, sel, key) in [
      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
      ("Select All", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: name, action: NSSelectorFromString(sel), keyEquivalent: key)
    }
    NSApp.mainMenu = main
  }
  @objc func paste(_ sender: Any?) { studio.paste() }
  @objc func copy(_ sender: Any?) { if let item = studio.current { studio.copy(item) } }
  func preview(_ item: Capture) {
    switch UserDefaults.standard.string(forKey: "afterCapture") {
    case "copy":
      studio.copy(item)
      return
    case "editor":
      open()
      return
    default: break
    }
    flyout?.orderOut(nil)
    guard let image = studio.preview,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else {
      open()
      return
    }
    let f = screen.visibleFrame
    let p = NSPanel(
      contentRect: NSRect(x: f.maxX - 308, y: f.minY + 20, width: 288, height: 192),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .floating
    p.hidesOnDeactivate = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.isReleasedWhenClosed = false
    p.contentView = NSHostingView(
      rootView: QuickLookCard(
        s: studio, item: item, image: image, close: { [weak p] in p?.orderOut(nil) }))
    p.orderFrontRegardless()
    flyout = p
    Task { [weak p] in
      try? await Task.sleep(for: .seconds(7))
      while let p, p.isVisible, p.frame.contains(NSEvent.mouseLocation) {
        try? await Task.sleep(for: .seconds(1))
      }
      p?.orderOut(nil)
    }
  }
  func pin(_ image: CGImage) {
    let size = CGRect(x: 0, y: 0, width: 480, height: 360).fit(
      CGSize(width: image.width, height: image.height)
    ).size
    let p = NSPanel(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
    p.level = .floating
    p.hidesOnDeactivate = false
    p.title = "Glint · Pinned"
    p.isReleasedWhenClosed = false
    p.contentAspectRatio = size
    let view = NSImageView()
    view.image = NSImage(cgImage: image, size: size)
    view.imageScaling = .scaleProportionallyUpOrDown
    p.contentView = view
    p.center()
    p.orderFrontRegardless()
    pins.removeAll { !$0.isVisible }
    pins.append(p)
  }
}
