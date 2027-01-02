import AppKit
import SwiftUI

#if canImport(Sparkle)
  import Sparkle
#endif

@main struct LumadoMain {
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
            delegate.studio.ensureInitialSelection()
            let window = delegate.ensureLibraryWindow()
            let fixture = NSHostingController(
              rootView: QuickCapture(
                studio: delegate.studio, recorder: delegate.recorder, access: delegate.access
              ) { action in
                if action == .video || action == .gif {
                  delegate.performQuickAction(action)
                }
              })
            let panel = NSWindow(contentViewController: fixture)
            panel.title = "Lumado Quick Capture"
            panel.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            panel.ignoresMouseEvents = true
            panel.order(.below, relativeTo: 0)
            let guide = NSWindow(
              contentViewController: NSHostingController(
                rootView: AccessGuide(access: delegate.access, done: {})))
            guide.title = "Lumado Access"
            guide.level = panel.level
            guide.ignoresMouseEvents = true
            guide.order(.below, relativeTo: 0)
            defer {
              guide.orderOut(nil)
              panel.orderOut(nil)
            }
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
    app.setActivationPolicy(DockVisibility.policy(showsInDock: DockVisibility.showsInDock()))
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSPopoverDelegate {
  var studio: Studio!
  private var pendingOpenURLs = [URL]()
  var capturer: Screenshot!
  var recorder: RecordingController!
  var sharing: SharingController!
  var shortcuts: Shortcuts!
  var status: NSStatusItem!
  private var isIsolated = false
  private var libraryWindow: NSWindow?
  var hasLibraryWindow: Bool { libraryWindow != nil }
  var window: NSWindow! { ensureLibraryWindow() }
  var launcher: NSWindow?
  let quickPopover = NSPopover()
  private var statusMenu: NSMenu?
  enum SettingsReturnTarget: Equatable {
    case launcher
    case library
  }
  var prefs: NSWindow?
  var settingsReturnTarget: SettingsReturnTarget = .launcher
  private var updateWindow: NSWindow?
  var access: MacAccess!
  private var guide: NSPanel?
  private var accessTimer: Timer?
  private var retentionTimer: Timer?
  var flyout: NSPanel?
  var pins = [NSPanel]()
  #if canImport(Sparkle)
    private var updater: SPUUpdater?
  #endif
  // A click in Finder or the Dock should always show Quick Capture, even after
  // onboarding. A login-item launch can stay in the background.
  static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventID == kAEOpenApplication else { return false }
    return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
      == keyAELaunchedAsLogInItem
      || event.attributeDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let loginLaunch = Self.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
    do {
      let root = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("Lumado")
      do {
        try LibraryMigration.prepare(root)
      } catch {
        let alert = NSAlert()
        alert.messageText = "Couldn’t import the earlier library"
        alert.informativeText = error.localizedDescription
          + "\n\nYour earlier files are unchanged. Lumado will try again next time you open it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Open Without Importing")
        if alert.runLumadoModal() != .alertSecondButtonReturn {
          NSApp.terminate(nil)
          return
        }
      }
      try bootstrap(at: root, eagerSelect: false)
      let openingFiles = openPendingFiles()
      if !loginLaunch && !openingFiles { showLauncher() }
      recorder.offerRecovery()
    } catch {
      NSAlert(error: error).runLumadoModal()
      NSApp.terminate(nil)
    }
  }
  // The idle benchmark starts the same local controllers and empty library
  // in a fresh directory without touching global shortcuts, login or the menu bar.
  func bootstrap(at root: URL, isolated: Bool = false, eagerSelect: Bool = false) throws {
    isIsolated = isolated
    access =
      isolated
      ? MacAccess(read: { AccessState() }, request: { _ in }, open: { _ in false }) : MacAccess()
    studio = try Studio(at: root, eagerSelect: eagerSelect)
    let s = studio!
    recorder = RecordingController(directory: root.appendingPathComponent("recordings")) { url in
      let old = s.selected
      s.ingest(url)
      if s.selected == old { throw Problem(s.failure ?? "Import failed.") }
    }
    recorder.onCaptions = { [weak s] in
      guard let s, let item = s.current, item.movie else { return }
      s.autoTranscribe = true
      s.captioning = item
    }
    sharing = SharingController(directory: root) { id, url in s.shared(id, url: url) }
    capturer = Screenshot(s)
    quickPopover.appearance = NSAppearance(named: .aqua)
    if !isolated {
      recorder.onShowSetup = { [weak self] in
        guard let self, !quickPopover.isShown else { return }
        showLauncher()
      }
      recorder.onLeaveSetup = { [weak self] in self?.hideLauncher() }
      capturer.onCancelTimer = { [weak self] in self?.showLauncher() }
      capturer.onScrollStart = { [weak self] in self?.libraryWindow?.orderOut(nil) }
      capturer.onSettings = { [weak self] in self?.showAccessGuide() }
      recorder.onScreenSetup = { [weak self] in self?.showAccessGuide() }
      s.onCapture = { [weak self] region, prior in self?.shoot(.area(region, prior)) }
      s.onScroll = { [weak self] in self?.performQuickAction(.scroll) }
      s.onWindow = { [weak self] in self?.shoot(.window) }
      s.onFull = { [weak self] in self?.shoot(.full) }
      s.onRecord = { [weak self] in self?.record() }
      s.onTrim = { [weak self] url in self?.recorder.trim(url) }
      s.destination = { [weak self] in self?.sharing.settings ?? ShareSettings() }
      s.onLinkSettings = { [weak self] in self?.sharing.showSettings() }
      s.onShare = { [weak self] url, item in
        NSApp.activate(ignoringOtherApps: true)
        self?.sharing.share(file: url, captureID: item.id, title: item.title, groupID: item.group)
      }
      s.onQueue = { [weak self] in self?.sharing.showQueue() }
      s.dismissPreview = { [weak self] in
        self?.dismissFlyout()
      }
      s.onPreview = { [weak self] item in self?.preview(item) }
      s.onImport = { [weak self] in self?.choose() }
      s.onPin = { [weak self] image in self?.pin(image) }
      s.onSettings = { [weak self] in self?.openSettings(returningTo: .library) }
      s.onOpen = { [weak self] in self?.open() }
    }
    if isolated { return }
    shortcuts = Shortcuts()
    shortcuts.trigger = { [weak self] index in self?.performCommand(index) }
    menus()
    _ = runRetentionCleanup()
    retentionTimer?.invalidate()
    retentionTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      Task { @MainActor in
        _ = self?.runRetentionCleanup()
      }
    }
  }
  @discardableResult
  func ensureLibraryWindow() -> NSWindow {
    if let existing = libraryWindow { return existing }
    let s = studio!
    s.ensureInitialSelection()
    let created = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered,
      defer: false)
    created.title = "Lumado"
    created.appearance = NSAppearance(named: .aqua)
    created.isReleasedWhenClosed = false
    created.contentView = NSHostingView(
      rootView: Workspace(s: s, window: created).frame(minWidth: 820, minHeight: 520))
    created.contentMinSize = NSSize(width: 820, height: 520)
    created.setContentSize(NSSize(width: 1120, height: 700))
    created.center()
    if isIsolated {
      created.contentView?.layoutSubtreeIfNeeded()
    } else {
      created.setFrameAutosaveName("Lumado Library")
    }
    libraryWindow = created
    return created
  }
  func applicationWillTerminate(_ notification: Notification) {
    studio?.flushPendingWritesSync()
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if recorder?.deferQuit() == true { return .terminateLater }
    return .terminateNow
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if studio != nil { showLauncher() }
    return true
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    // Launch Services can deliver files before applicationDidFinishLaunching.
    pendingOpenURLs.append(contentsOf: urls.filter(\.isFileURL))
    if studio != nil { _ = openPendingFiles() }
  }

  func openPendingFiles() -> Bool {
    guard let studio, !pendingOpenURLs.isEmpty else { return false }
    let files = pendingOpenURLs
    pendingOpenURLs.removeAll()
    files.forEach(studio.ingest)
    return true
  }
  private func quickView(isPopover: Bool = false) -> QuickCapture {
    QuickCapture(
      studio: studio, recorder: recorder, access: access, shortcuts: shortcuts,
      isPopover: isPopover
    ) { [weak self] action in
      self?.performQuickAction(action)
    }
  }
  func makeLauncher() -> NSWindow {
    let result = NSWindow(
      contentRect: CGRect(origin: .zero, size: QuickCapture.size),
      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    result.title = "Lumado Quick Capture"
    result.appearance = NSAppearance(named: .aqua)
    result.isReleasedWhenClosed = false
    result.delegate = self
    result.contentView = NSHostingView(rootView: quickView(isPopover: false))
    result.collectionBehavior = [.moveToActiveSpace]
    result.center()
    return result
  }
  func showLauncher() {
    capturer.countdown.cancel()
    access.refresh()
    quickPopover.close()
    if launcher == nil {
      launcher = makeLauncher()
      launcher?.setFrameAutosaveName("Lumado Quick Capture")
    }
    NSApp.activate(ignoringOtherApps: true)
    if launcher?.isMiniaturized == true { launcher?.deminiaturize(nil) }
    launcher?.makeKeyAndOrderFront(nil)
  }
  private func hideLauncher() {
    if recorder.showsSetup { recorder.close() }
    quickPopover.close()
    launcher?.orderOut(nil)
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if sender === launcher, recorder.showsSetup {
      recorder.close()
      return false
    }
    return true
  }
  func popoverDidClose(_ notification: Notification) {
    if recorder.showsSetup && launcher?.isVisible != true { recorder.close() }
    if !quickPopover.isShown { quickPopover.contentViewController = nil }
  }
  @objc func showQuickPopover(_ sender: NSStatusBarButton) {
    if quickPopover.isShown {
      quickPopover.close()
      return
    }
    if NSApp.currentEvent?.type == .rightMouseUp
      || NSApp.currentEvent?.modifierFlags.contains(.control) == true
    {
      statusMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
      return
    }
    presentQuickPopover(sender)
  }
  @objc func locateMenuBarItem() {
    guard let button = status?.button, let window = button.window, let screen = window.screen,
      window.occlusionState.contains(.visible),
      MenuBar.clearsCamera(
        button.accessibilityFrame(), left: screen.auxiliaryTopLeftArea,
        right: screen.auxiliaryTopRightArea)
    else {
      showLauncher()
      studio.notify("Menu bar full? Drop files here instead.")
      return
    }
    presentQuickPopover(button)
  }
  static func popoverPreferredEdge(isFlipped: Bool) -> NSRectEdge {
    isFlipped ? .maxY : .minY
  }
  func configureQuickPopover() {
    let controller = NSHostingController(rootView: quickView(isPopover: true))
    controller.sizingOptions = .preferredContentSize
    controller.preferredContentSize = QuickCapture.size
    controller.safeAreaRegions = []
    controller.view.frame = CGRect(origin: .zero, size: QuickCapture.size)
    controller.view.layoutSubtreeIfNeeded()
    quickPopover.delegate = self
    quickPopover.behavior = .transient
    quickPopover.animates = false
    quickPopover.contentSize = QuickCapture.size
    quickPopover.contentViewController = controller
  }
  private func presentQuickPopover(_ sender: NSStatusBarButton) {
    capturer.countdown.cancel()
    launcher?.orderOut(nil)
    access.refresh()
    configureQuickPopover()
    quickPopover.show(
      relativeTo: sender.bounds, of: sender,
      preferredEdge: Self.popoverPreferredEdge(isFlipped: sender.isFlipped))
    quickPopover.contentViewController?.view.window?.makeKey()
    if !quickPopover.isShown { showLauncher() }
  }
  func performQuickAction(_ action: QuickCapture.Action) {
    switch action {
    case .video, .gif, .updates, .delete, .settings: break
    default: hideLauncher()
    }
    switch action {
    case .screenshot, .timedScreenshot:
      flyout?.orderOut(nil)
      capturer.take(.area(nil, nil), mode: .screenshot, delayed: action == .timedScreenshot)
    case .scroll:
      flyout?.orderOut(nil)
      capturer.take(.area(nil, nil), mode: .scroll)
    case .window: shoot(.window)
    case .display: shoot(.full)
    case .video, .gif:
      if recorder.phase == .setup { recorder.options.gif = action == .gif }
      record()
    case .stop: recorder.stop()
    case .launcher: showLauncher()
    case .locate: locateMenuBarItem()
    case .library: open()
    case .settings:
      quickPopover.close()
      openSettings(returningTo: .launcher)
    case .updates: checkForUpdates()
    case .setup: showAccessGuide()
    case .uploads: performCommand(7)
    case .sharing: performCommand(6)
    case .paste: studio.paste()
    case .importFile: choose()
    case .quit: NSApp.terminate(nil)
    case .open(let item):
      if item.id != studio.selected { studio.selectAsync(item) }
      studio.comparing = false
      open()
    case .save(let item):
      NSApp.activate(ignoringOtherApps: true)
      studio.save(item)
    case .share(let item): studio.presentDelivery(item)
    case .recapture(let item):
      if let region = item.region { shoot(.area(region, item)) }
    case .delete(let item):
      confirmQuickDelete(item)
    }
  }
  func confirmQuickDelete(_ item: Capture, defaults: UserDefaults = .standard) {
    let host = launcher?.isVisible == true ? launcher : nil
    DeleteConfirmation.request(for: item, in: host, defaults: defaults) { [weak self] in
      self?.studio.remove(item)
    }
  }
  func open() {
    capturer.countdown.cancel()
    hideLauncher()
    dismissFlyout()
    NSApp.activate(ignoringOtherApps: true)
    let w = ensureLibraryWindow()
    if w.isMiniaturized { w.deminiaturize(nil) }
    w.makeKeyAndOrderFront(nil)
  }
  func shoot(_ target: Screenshot.Target) {
    hideLauncher()
    dismissFlyout()
    capturer.take(target)
  }
  @objc func record() {
    capturer.countdown.cancel()
    dismissFlyout()
    if recorder.phase != .setup { hideLauncher() }
    recorder.show()
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    access?.refresh()
    if let shortcuts, !shortcuts.systemConflicts.isEmpty, shortcuts.recordingIndex == nil {
      shortcuts.register()
    }
  }
  func showAccessGuide() {
    access.refresh()
    if guide == nil {
      let controller = NSHostingController(
        rootView: AccessGuide(access: access) { [weak self] in
          self?.guide?.close()
          self?.showLauncher()
        })
      controller.sizingOptions = .preferredContentSize
      let panel = NSPanel(contentViewController: controller)
      panel.appearance = NSAppearance(named: .aqua)
      panel.title = "Lumado Access"
      panel.styleMask = [.titled, .closable, .utilityWindow]
      panel.isReleasedWhenClosed = false
      panel.level = .floating
      panel.hidesOnDeactivate = false
      panel.isMovableByWindowBackground = false
      panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      panel.delegate = self
      panel.setContentSize(controller.view.fittingSize)
      if let screen = NSScreen.main {
        let area = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.minX + 16, y: area.midY - panel.frame.height / 2))
      }
      panel.setFrameAutosaveName("Lumado Screen Access")
      guide = panel
      accessTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        Task { @MainActor in
          guard let self, let panel = self.guide, let view = panel.contentView else { return }
          self.access.refresh()
          let ideal = view.fittingSize
          if abs(view.frame.height - ideal.height) > 1 { panel.setContentSize(ideal) }
        }
      }
    }
    NSApp.activate(ignoringOtherApps: true)
    guide?.makeKeyAndOrderFront(nil)
    if !access.state.screen { access.openPane() }
  }
  func windowWillClose(_ notification: Notification) {
    guard let closed = notification.object as? NSWindow else { return }
    if let prefs, closed === prefs {
      self.prefs = nil
      closed.delegate = nil
      closed.contentViewController = nil
      if settingsReturnTarget == .library, libraryWindow?.isVisible == true {
        libraryWindow?.makeKeyAndOrderFront(nil)
      } else if launcher?.isVisible == true {
        launcher?.makeKeyAndOrderFront(nil)
      }
    }
    if let updateWindow, closed === updateWindow {
      self.updateWindow = nil
      closed.delegate = nil
      closed.contentViewController = nil
    }
    if let guide, closed === guide {
      accessTimer?.invalidate()
      accessTimer = nil
      self.guide = nil
      closed.delegate = nil
      closed.contentViewController = nil
    }
    if let idx = pins.firstIndex(where: { $0 === closed }) {
      let panel = pins.remove(at: idx)
      panel.delegate = nil
      (panel.contentView as? NSImageView)?.image = nil
      panel.contentView = nil
    }
  }
  // An update download can finish while a capture is still in memory.
  // Recheck both the screenshot and recorder before allowing a relaunch.
  var canRelaunchForUpdate: Bool {
    guard let capturer, !capturer.busy, capturer.overlays.isEmpty,
      !capturer.countdown.isRunning, capturer.scrolling == nil,
      let phase = recorder?.phase
    else { return false }
    return phase == .setup || phase == .recovery
  }
  @objc func checkForUpdates() {
    NSApp.activate(ignoringOtherApps: true)
    if let updateWindow {
      updateWindow.makeKeyAndOrderFront(nil)
      return
    }
    #if canImport(Sparkle)
      if Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil {
        if updater == nil {
          let driver = LumadoUpdateDriver(hostBundle: .main, delegate: nil)
          driver.present = { $0.runLumadoModal() }
          driver.feedUnavailable = { [weak self] in self?.showPublicRelease() }
          driver.canRelaunch = { [weak self] in self?.canRelaunchForUpdate == true }
          let candidate = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
          do {
            try candidate.start()
            updater = candidate
          } catch {
            NSAlert(error: error).runLumadoModal()
            return
          }
        }
        updater?.checkForUpdates()
        return
      }
    #endif
    showPublicRelease()
  }
  private func showPublicRelease() {
    if updateWindow == nil {
      let view = UpdateCheckView { [weak self] in self?.updateWindow?.close() }
      let panel = NSWindow(contentViewController: NSHostingController(rootView: view))
      panel.title = "Lumado Updates"
      panel.appearance = NSAppearance(named: .aqua)
      panel.styleMask = [.titled, .closable]
      panel.isReleasedWhenClosed = false
      panel.delegate = self
      panel.center()
      updateWindow = panel
    }
    updateWindow?.makeKeyAndOrderFront(nil)
  }
  func pendingShareCaptureIDs() -> Set<String> {
    guard let sharing else { return [] }
    return Set(sharing.jobs.filter { $0.link == nil }.map(\.captureID))
  }

  func expiredCaptureCount(for policy: MediaRetention, now: Date = Date()) -> Int {
    guard let studio else { return 0 }
    return studio.expiredCaptures(
      for: policy, now: now, protectedIDs: pendingShareCaptureIDs(),
      protectSelected: libraryWindow?.isVisible == true
    ).count
  }

  @discardableResult
  func runRetentionCleanup(
    policy: MediaRetention? = nil,
    now: Date = Date(),
    defaults: UserDefaults = .standard,
    cleanTempExports: Bool = true
  ) -> Int {
    guard let studio else { return 0 }
    let activePolicy = policy ?? MediaRetention.current(defaults: defaults)
    if activePolicy == .never {
      if cleanTempExports {
        let cleanupNow = now
        Task.detached(priority: .utility) {
          _ = MediaRetention.cleanTemporaryExports(now: cleanupNow)
        }
      }
      return 0
    }
    return studio.pruneExpiredCaptures(
      for: activePolicy,
      now: now,
      protectedIDs: pendingShareCaptureIDs(),
      protectSelected: libraryWindow?.isVisible == true,
      cleanTempExports: cleanTempExports)
  }

  private func dismissSettings() {
    guard let p = prefs else { return }
    prefs = nil
    p.delegate = nil
    p.orderOut(nil)
    p.contentViewController = nil
  }

  func returnFromSettings() {
    dismissSettings()
    switch settingsReturnTarget {
    case .library: open()
    case .launcher: showLauncher()
    }
  }

  func openLibraryFromSettings() {
    dismissSettings()
    open()
  }

  func openSettings(returningTo target: SettingsReturnTarget? = nil) {
    if let target {
      settingsReturnTarget = target
    } else if libraryWindow?.isKeyWindow == true {
      settingsReturnTarget = .library
    } else {
      settingsReturnTarget = .launcher
    }
    quickPopover.close()
    access.refresh()
    if prefs == nil {
      let p = NSWindow(
        contentViewController: NSHostingController(
          rootView: PreferencesView(
            shortcuts: shortcuts, sharing: { [weak self] in self?.sharing.showSettings() },
            update: { [weak self] in self?.checkForUpdates() }, access: access,
            setup: { [weak self] in self?.showAccessGuide() },
            back: { [weak self] in self?.returnFromSettings() },
            openLibrary: { [weak self] in self?.openLibraryFromSettings() },
            countExpired: { [weak self] policy in self?.expiredCaptureCount(for: policy) ?? 0 },
            cleanUpNow: { [weak self] policy in
              self?.runRetentionCleanup(policy: policy) ?? 0
            })))
      p.appearance = NSAppearance(named: .aqua)
      p.title = "Lumado Settings"
      p.isReleasedWhenClosed = false
      p.styleMask = [.titled, .closable]
      p.delegate = self
      p.center()
      prefs = p
    }
    NSApp.activate(ignoringOtherApps: true)
    prefs?.makeKeyAndOrderFront(nil)
  }

  @objc func settings() {
    openSettings()
  }
  @objc func choose() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    if panel.runModal() == .OK { studio.ingest(panel.urls) }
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
    if let copy = menu.items.first(where: { $0.action == #selector(copy(_:)) }) {
      // Leave text fields and other responders in control of their own Copy command.
      let copiesCapture = NSApp.target(forAction: #selector(copy(_:))) as? AppDelegate === self
      copy.title = copiesCapture && studio.copyIncludesBoth ? "Copy Both Versions" : "Copy"
    }
    for item in menu.items
    where item.tag >= 0 && item.tag < 5 && item.action == #selector(dispatchItem(_:)) {
      let badge = shortcuts.label(for: item.tag)
      item.title = Shortcuts.commands[item.tag] + (badge.map { "     " + $0 } ?? "")
    }
  }
  func dropTarget(frame: CGRect) -> DropTarget {
    let drop = DropTarget(frame: frame)
    drop.autoresizingMask = [.width, .height]
    drop.registerForDraggedTypes(DropTarget.types)
    drop.handle = { [weak self] pb in
      guard let studio = self?.studio else { return false }
      if let files = pb.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        files.count > 1
      {
        let hasRegularFile = files.contains {
          (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        studio.ingest(files)
        return hasRegularFile
      }
      let before = studio.items.count
      studio.paste(pb)
      return studio.items.count > before
    }
    return drop
  }
  // Dock shortcuts and the Capture menu use the same actions as the launcher.
  @objc func dispatchQuickAction(_ sender: NSMenuItem) {
    if let action = sender.representedObject as? QuickCapture.Action {
      performQuickAction(action)
    }
  }
  func quickMenu() -> NSMenu {
    let menu = NSMenu(title: "Capture")
    var entries: [(QuickCapture.Action, String)] = [
      (.launcher, "Quick Capture"), (.library, "Open Library"), (.screenshot, "Screenshot"),
      (.timedScreenshot, "Screenshot in 5 Seconds"),
      (.window, "Capture Window"), (.display, "Full Screen"),
      (.scroll, "Scrolling Screenshot"),
      (.video, "Record Video"), (.gif, "Record GIF"),
    ]
    if recorder?.phase == .recording || recorder?.phase == .paused {
      entries.append((.stop, "Stop Recording"))
    }
    for (action, name) in entries {
      if action == .screenshot || action == .video { menu.addItem(.separator()) }
      let item = menu.addItem(
        withTitle: name, action: #selector(dispatchQuickAction(_:)), keyEquivalent: "")
      item.representedObject = action
      item.target = self
    }
    return menu
  }
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { quickMenu() }
  func menus() {
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    MenuBar.configure(status, rightArea: NSScreen.screens.first?.auxiliaryTopRightArea)
    if let button = status.button {
      button.image = MenuBar.icon
      button.setAccessibilityLabel("Lumado")
      button.toolTip = "Lumado Quick Capture — drop files to import"
      button.target = self
      button.action = #selector(showQuickPopover(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.addSubview(dropTarget(frame: button.bounds))
    }
    let menu = NSMenu()
    let openApp = menu.addItem(
      withTitle: "Open App", action: #selector(dispatchQuickAction(_:)), keyEquivalent: "")
    openApp.target = self
    openApp.representedObject = QuickCapture.Action.launcher
    menu.addItem(.separator())
    let names =
      Shortcuts.commands + [
        "Settings…", "Sharing destinations…", "Uploads…", "Stop recording", "Open file…",
        "Paste image or file",
      ]
    for i in [0, 1, 2, 3, 8, 4, 9, 10, 7, 6, 5] {
      if i == 1 {
        let timer = menu.addItem(
          withTitle: "Screenshot in 5 Seconds", action: #selector(dispatchQuickAction(_:)),
          keyEquivalent: "")
        timer.target = self
        timer.representedObject = QuickCapture.Action.timedScreenshot
      }
      if [4, 7].contains(i) { menu.addItem(.separator()) }
      let m = menu.addItem(
        withTitle: names[i], action: #selector(dispatchItem(_:)), keyEquivalent: "")
      m.tag = i
      m.target = self
    }
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: ""
    ).target = self
    menu.addItem(
      withTitle: "Quit Lumado", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    menu.delegate = self
    statusMenu = menu
    NSApp.mainMenu = mainMenu()
  }
  func mainMenu() -> NSMenu {
    let main = NSMenu()
    let app = NSMenu(title: "Lumado")
    let edit = NSMenu(title: "Edit")
    edit.delegate = self
    main.addItem(withTitle: "Lumado", action: nil, keyEquivalent: "").submenu = app
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    main.addItem(withTitle: "Capture", action: nil, keyEquivalent: "").submenu = quickMenu()
    app.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target =
      self
    app.addItem(
      withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: ""
    ).target = self
    app.addItem(
      withTitle: "Find Lumado in Menu Bar", action: #selector(locateMenuBarItem), keyEquivalent: ""
    ).target = self
    app.addItem(withTitle: "Import…", action: #selector(choose), keyEquivalent: "o").target = self
    app.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    app.addItem(
      withTitle: "Quit Lumado", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    for (name, sel, key) in [
      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
      ("Select All", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: name, action: NSSelectorFromString(sel), keyEquivalent: key)
    }
    return main
  }
  @objc func paste(_ sender: Any?) { studio.paste() }
  @objc func copy(_ sender: Any?) { studio.copyCurrent() }
  func dismissFlyout(_ target: NSPanel? = nil) {
    guard let panel = target ?? flyout else { return }
    if target == nil || flyout === panel {
      flyout = nil
    }
    panel.orderOut(nil)
    panel.contentView = nil
  }

  func preview(_ item: Capture) {
    let mode = UserDefaults.standard.string(forKey: "afterCapture")
    var copiedAutomatically = false
    switch mode {
    case "copy":
      studio.copy(item)
      copiedAutomatically = true
    case "editor":
      open()
      return
    default: break
    }
    dismissFlyout()
    guard let image = studio.preview,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else {
      if !copiedAutomatically { open() }
      return
    }
    let f = screen.visibleFrame
    let p = NSPanel(
      contentRect: NSRect(x: f.maxX - 308, y: f.minY + 20, width: 288, height: 212),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .floating
    p.hidesOnDeactivate = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.isReleasedWhenClosed = false
    p.appearance = NSAppearance(named: .aqua)
    p.contentView = NSHostingView(
      rootView: QuickLookCard(
        s: studio, item: item, image: image, copied: copiedAutomatically,
        close: { [weak self, weak p] in self?.dismissFlyout(p) }))
    p.orderFrontRegardless()
    flyout = p
    let dwell = copiedAutomatically ? 4 : 8
    Task { [weak self, weak p] in
      try? await Task.sleep(for: .seconds(dwell))
      while let p, p.isVisible,
        p.frame.contains(NSEvent.mouseLocation) || NSEvent.pressedMouseButtons != 0
      {
        try? await Task.sleep(for: .milliseconds(500))
      }
      self?.dismissFlyout(p)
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
    p.title = "Lumado Pinned"
    p.isReleasedWhenClosed = false
    p.delegate = self
    p.contentAspectRatio = size
    let view = NSImageView()
    view.image = NSImage(cgImage: image, size: size)
    view.imageScaling = .scaleProportionallyUpOrDown
    p.contentView = view
    p.center()
    p.orderFrontRegardless()
    for closed in pins where !closed.isVisible {
      closed.delegate = nil
      (closed.contentView as? NSImageView)?.image = nil
      closed.contentView = nil
    }
    pins.removeAll { !$0.isVisible }
    pins.append(p)
  }
}
