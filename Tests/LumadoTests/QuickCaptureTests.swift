import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest

@testable import Lumado

final class QuickCaptureTests: XCTestCase {
  @MainActor func testRecordAndGIFStayInQuickCaptureAndCloseBackToHome() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    let window = delegate.makeLauncher()
    delegate.launcher = window
    let content = window.contentView
    XCTAssertEqual(window.appearance?.name, .aqua)
    let recorder = try XCTUnwrap(delegate.recorder)
    let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
    delegate.performQuickAction(.video)
    XCTAssertTrue(recorder.showsSetup)
    XCTAssertFalse(recorder.options.gif)
    recorder.options.microphone = true
    delegate.performQuickAction(.gif)
    XCTAssertTrue(recorder.showsSetup)
    XCTAssertTrue(recorder.options.gif)
    XCTAssertTrue(window.contentView === content)
    XCTAssertFalse(NSApp.windows.contains { !windows.contains(ObjectIdentifier($0)) && $0.isVisible })
    XCTAssertFalse(try XCTUnwrap(window.delegate?.windowShouldClose?(window)))
    XCTAssertFalse(recorder.showsSetup)
    XCTAssertEqual(delegate.quickPopover.appearance?.name, .aqua)
    XCTAssertEqual(window.appearance?.name, .aqua)
    XCTAssertEqual(delegate.window.appearance?.name, .aqua)
    XCTAssertTrue(delegate.windowShouldClose(window))
    delegate.performQuickAction(.video)
    XCTAssertTrue(recorder.options.microphone)
    recorder.close()
    XCTAssertFalse(recorder.showsSetup)
    XCTAssertTrue(window.contentView === content)
    XCTAssertTrue(delegate.studio.items.isEmpty)
  }

  @MainActor func testTimedScreenshotCanCancelAndRechecksAccessAtFiveSeconds() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studio = try Studio(at: root)
    var granted = true
    var checks = 0
    let capture = Screenshot(studio, preflight: {
      checks += 1
      return granted
    }, request: { false })
    let timer = capture.countdown
    var panels = [NSPanel]()
    timer.present = { panels.append($0) }  // Never display controls over the user's desktop.
    var cancellations = 0
    var denied = 0
    capture.onCancelTimer = { cancellations += 1 }
    capture.onSettings = { denied += 1 }
    func start() async {
      capture.take(.area(nil, nil), mode: .screenshot, delayed: true)
      for _ in 0..<50 where capture.busy { await Task.yield() }
    }
    await start()
    let view = try XCTUnwrap(panels.first?.contentView as? NSHostingView<CountdownBar>)
    XCTAssertEqual(timer.remaining, 5)
    view.rootView.cancel()
    XCTAssertEqual(cancellations, 1)
    XCTAssertFalse(timer.isRunning)
    XCTAssertNil(panels.first?.contentView)
    let startTime = ContinuousClock.now
    await start()
    granted = false  // No real screen access, even at the end of the countdown.
    await start()
    XCTAssertEqual(panels.count, 2)
    XCTAssertEqual(checks, 2)
    var ticks = [Int]()
    // The panel closes before the capture task rechecks access on the main actor.
    while (timer.isRunning || capture.busy) && startTime.duration(to: .now) < .seconds(8) {
      if timer.isRunning, ticks.last != timer.remaining { ticks.append(timer.remaining) }
      try await Task.sleep(for: .milliseconds(40))
    }
    XCTAssertFalse(capture.busy)
    XCTAssertGreaterThan(checks, 2)
    XCTAssertEqual(ticks, [5, 4, 3, 2, 1])
    XCTAssertGreaterThanOrEqual(startTime.duration(to: .now), .seconds(5))
    XCTAssertNil(panels.last?.contentView)
    XCTAssertEqual(denied, 1)
    XCTAssertEqual(cancellations, 1)
    XCTAssertFalse(timer.isRunning)
    XCTAssertTrue(capture.overlays.isEmpty)
    XCTAssertTrue(studio.items.isEmpty)
  }

  @MainActor func testClickForFullScreenOnlyInQuickPicker() async throws {
    _ = NSApplication.shared
    let picker = RegionPicker(
      frame: CGRect(x: 0, y: 0, width: 400, height: 200), image: Fixture.card())
    let window = NSWindow(
      contentRect: picker.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = picker
    var results = [CGRect?]()
    picker.finish = { results.append($0) }
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click() {
      picker.mouseDown(with: mouse(.leftMouseDown, 100, 50))
      picker.mouseUp(with: mouse(.leftMouseUp, 100, 50))
    }
    click()
    XCTAssertTrue(results.isEmpty)
    picker.clickForDisplay = true
    click()
    picker.mouseDown(with: mouse(.leftMouseDown, 300, 150))
    picker.mouseDragged(with: mouse(.leftMouseDragged, 100, 50))
    picker.mouseUp(with: mouse(.leftMouseUp, 100, 50))
    picker.rightMouseDown(with: mouse(.rightMouseDown, 100, 50))
    XCTAssertEqual(results, [unitSquare, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), nil])
  }

  @MainActor func testQuickLookDragProviderIncludesFileURLAndPNG() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    defer {
      for job in studio.indexingJobs.values { job.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    let image = Fixture.card(width: 200, height: 100)
    studio.add(image, title: "Chat drop", showPreview: false)
    let item = try XCTUnwrap(studio.current)
    let provider = QuickLookCard.dragProvider(for: item, image: image) {
      try studio.exported(item)
    }
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.file-url"))
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.png"))
    let loadedURL = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
      provider.loadItem(forTypeIdentifier: "public.file-url") { value, error in
        if let error {
          cont.resume(throwing: error)
        } else if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
          cont.resume(returning: url)
        } else if let url = value as? URL {
          cont.resume(returning: url)
        } else {
          cont.resume(throwing: Problem("Missing file URL"))
        }
      }
    }
    defer { try? FileManager.default.removeItem(at: loadedURL.deletingLastPathComponent()) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: loadedURL.path))
    XCTAssertEqual(try Raster.load(loadedURL).width, 200)

    // Recent Captures & Library dragProvider provides both file URL and PNG for images.
    let recentProvider = studio.dragProvider(for: item)
    XCTAssertTrue(recentProvider.hasItemConformingToTypeIdentifier("public.file-url"))
    XCTAssertTrue(recentProvider.hasItemConformingToTypeIdentifier("public.png"))
    XCTAssertEqual(recentProvider.suggestedName, "Chat drop.png")
    let recentURL = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
      recentProvider.loadItem(forTypeIdentifier: "public.file-url") { value, error in
        if let error {
          cont.resume(throwing: error)
        } else if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
          cont.resume(returning: url)
        } else if let url = value as? URL {
          cont.resume(returning: url)
        } else {
          cont.resume(throwing: Problem("Missing file URL"))
        }
      }
    }
    defer { try? FileManager.default.removeItem(at: recentURL.deletingLastPathComponent()) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: recentURL.path))
    XCTAssertEqual(try Raster.load(recentURL).width, 200)
  }

  @MainActor func testDockMenuAndLoginLaunch() async throws {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    let menu = try XCTUnwrap(delegate.applicationDockMenu(app))
    let commands = menu.items.filter { !$0.isSeparatorItem }
    XCTAssertEqual(
      commands.map(\.title),
      [
        "Quick Capture", "Open Library", "Screenshot", "Screenshot in 5 Seconds", "Capture Window", "Full Screen",
        "Scrolling Screenshot", "Record Video", "Record GIF",
      ])
    XCTAssertEqual(
      commands.compactMap { $0.representedObject as? QuickCapture.Action },
      [.launcher, .library, .screenshot, .timedScreenshot, .window, .display, .scroll, .video, .gif])
    XCTAssertTrue(
      commands.allSatisfy {
        $0.target === delegate && $0.action == #selector(AppDelegate.dispatchQuickAction(_:))
      })
    XCTAssertFalse(AppDelegate.isLoginLaunch(nil))
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass),
      eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    XCTAssertFalse(AppDelegate.isLoginLaunch(event))
    event.setParam(
      NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
    XCTAssertTrue(AppDelegate.isLoginLaunch(event))
  }

  @MainActor func testDeleteConfirmationSuppressionAndQuickCaptureDelete() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "com.lumado.test.delete.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }
    delegate.studio.add(Fixture.card(width: 160, height: 120), title: "First", showPreview: false)
    delegate.studio.add(Fixture.card(width: 160, height: 120), title: "Second", showPreview: false)
    XCTAssertEqual(delegate.studio.items.count, 2)
    let newest = try XCTUnwrap(delegate.studio.items.first)
    let older = try XCTUnwrap(delegate.studio.items.last)

    XCTAssertTrue(DeleteConfirmation.shouldPrompt(defaults: defaults))
    let alert = DeleteConfirmation.makeAlert(for: older)
    XCTAssertTrue(alert.showsSuppressionButton)
    XCTAssertEqual(alert.suppressionButton?.title, "Don’t ask me again")

    // Cancelling with the checkbox checked must not delete or suppress future prompts.
    var deleted = 0
    DeleteConfirmation.resolve(
      response: .alertFirstButtonReturn, suppress: true, defaults: defaults
    ) { deleted += 1 }
    XCTAssertEqual(deleted, 0)
    XCTAssertTrue(DeleteConfirmation.shouldPrompt(defaults: defaults))

    // Confirming with suppression checked deletes and skips subsequent prompts.
    DeleteConfirmation.resolve(
      response: .alertSecondButtonReturn, suppress: true, defaults: defaults
    ) { deleted += 1 }
    XCTAssertEqual(deleted, 1)
    XCTAssertFalse(DeleteConfirmation.shouldPrompt(defaults: defaults))

    // Deleting a non-selected item via Quick Capture deletes immediately without changing selection.
    delegate.confirmQuickDelete(older, defaults: defaults)
    XCTAssertEqual(delegate.studio.items.map(\.id), [newest.id])
    XCTAssertEqual(delegate.studio.selected, newest.id)

    // Deleting the selected item clears it cleanly.
    delegate.confirmQuickDelete(newest, defaults: defaults)
    XCTAssertTrue(delegate.studio.items.isEmpty)
    XCTAssertNil(delegate.studio.selected)

    // Re-enabling confirmation in Settings restores the prompt.
    DeleteConfirmation.setPrompt(true, defaults: defaults)
    XCTAssertTrue(DeleteConfirmation.shouldPrompt(defaults: defaults))
  }

  @MainActor func testQuickPopoverSizingAndPreferredEdge() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    delegate.configureQuickPopover()
    XCTAssertEqual(delegate.quickPopover.contentSize, QuickCapture.size)
    let controller = try XCTUnwrap(delegate.quickPopover.contentViewController)
    XCTAssertEqual(controller.preferredContentSize, QuickCapture.size)
    XCTAssertEqual(controller.view.frame.size, QuickCapture.size)
    XCTAssertEqual(AppDelegate.popoverPreferredEdge(isFlipped: true), .maxY)
    XCTAssertEqual(AppDelegate.popoverPreferredEdge(isFlipped: false), .minY)
  }

  @MainActor func testShortcutLabelReflectsChoicesAndIssues() async throws {
    let suite = "com.lumado.test.shortcuts.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults, bindings: [])
    XCTAssertEqual(shortcuts.label(for: 0), "⌥⇧⌘1")
    XCTAssertEqual(shortcuts.label(for: 3), "⌥⇧⌘R")
    shortcuts.choices[0] = ""
    XCTAssertNil(shortcuts.label(for: 0))
    shortcuts.issues.insert(3)
    XCTAssertNil(shortcuts.label(for: 3))
  }

  @MainActor func testDockVisibilityDefaultsAndActivationPolicy() async throws {
    let suite = "com.lumado.test.dock.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    XCTAssertTrue(DockVisibility.showsInDock(defaults: defaults))
    XCTAssertEqual(DockVisibility.policy(showsInDock: true), .regular)
    XCTAssertEqual(DockVisibility.policy(showsInDock: false), .accessory)

    var applied = [NSApplication.ActivationPolicy]()
    DockVisibility.apply(showsInDock: false, defaults: defaults) { policy in
      applied.append(policy)
      return true
    }
    XCTAssertFalse(DockVisibility.showsInDock(defaults: defaults))
    XCTAssertEqual(applied, [.accessory])

    DockVisibility.apply(showsInDock: true, defaults: defaults) { policy in
      applied.append(policy)
      return true
    }
    XCTAssertTrue(DockVisibility.showsInDock(defaults: defaults))
    XCTAssertEqual(applied, [.accessory, .regular])
  }

  func testWindowCandidateGeometryAndFrontToBackHitTesting() throws {
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    // Quartz top-left (100, 50, 400x300) -> AppKit bottom-left y = 900 - (50 + 300) = 550
    let local = try XCTUnwrap(
      WindowCandidate.localFrame(
        window: CGRect(x: 100, y: 50, width: 400, height: 300), display: primary))
    XCTAssertEqual(local, CGRect(x: 100, y: 550, width: 400, height: 300))

    // Secondary display at negative X with partial edge overhang clips cleanly.
    let secondary = CGRect(x: -1280, y: 0, width: 1280, height: 720)
    let clipped = try XCTUnwrap(
      WindowCandidate.localFrame(
        window: CGRect(x: -1380, y: 20, width: 300, height: 200), display: secondary))
    XCTAssertEqual(clipped, CGRect(x: 0, y: 500, width: 200, height: 200))
    XCTAssertNil(
      WindowCandidate.localFrame(
        window: CGRect(x: 500, y: 50, width: 200, height: 200), display: secondary))

    // Front-to-back overlapping hit test.
    let front = WindowCandidate(
      id: 10, frame: CGRect(x: 100, y: 100, width: 200, height: 200), appName: "Safari",
      title: "Docs")
    let back = WindowCandidate(
      id: 20, frame: CGRect(x: 50, y: 50, width: 300, height: 300), appName: "Terminal",
      title: "")
    XCTAssertEqual(WindowCandidate.hit(at: CGPoint(x: 150, y: 150), in: [front, back]), front)
    XCTAssertEqual(WindowCandidate.hit(at: CGPoint(x: 70, y: 70), in: [front, back]), back)
    XCTAssertNil(WindowCandidate.hit(at: CGPoint(x: 10, y: 10), in: [front, back]))
    XCTAssertEqual(front.label, "Safari — Docs")
    XCTAssertEqual(back.label, "Terminal")
  }

  @MainActor func testSpacebarTogglesWindowPickerAndCapturesWindow() async throws {
    _ = NSApplication.shared
    let front = WindowCandidate(
      id: 101, frame: CGRect(x: 40, y: 40, width: 160, height: 120), appName: "Safari",
      title: "Lumado")
    let back = WindowCandidate(
      id: 202, frame: CGRect(x: 150, y: 40, width: 200, height: 120), appName: "Notes",
      title: "Todo")
    let picker = RegionPicker(
      frame: CGRect(x: 0, y: 0, width: 400, height: 200), image: Fixture.card(),
      windowCandidates: [front, back])
    picker.clickForDisplay = true
    let window = NSWindow(
      contentRect: picker.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = picker

    var regionResults = [CGRect?]()
    var windowResults = [CGWindowID]()
    var modeEvents = [Bool]()
    picker.finish = { regionResults.append($0) }
    picker.finishWindow = { windowResults.append($0) }
    picker.onToggleWindowMode = { modeEvents.append($0) }

    func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    // Cursor on empty wallpaper -> Space selects the front-most active window.
    picker.point = CGPoint(x: 5, y: 5)
    XCTAssertFalse(picker.windowMode)
    picker.keyDown(with: key(49))  // Space
    XCTAssertTrue(picker.windowMode)
    XCTAssertEqual(modeEvents, [true])
    XCTAssertEqual(picker.highlightedWindow, front)

    // Tab cycles to next window; Shift+Tab cycles back; Return captures it.
    picker.keyDown(with: key(48))  // Tab
    XCTAssertEqual(picker.highlightedWindow, back)
    picker.keyDown(with: key(36))  // Return
    XCTAssertEqual(windowResults, [202])
    XCTAssertTrue(regionResults.isEmpty)

    // Hovering and clicking a window captures the hovered window; clicking wallpaper does nothing.
    picker.mouseMoved(with: mouse(.mouseMoved, 80, 80))
    XCTAssertEqual(picker.highlightedWindow, front)
    picker.mouseDown(with: mouse(.leftMouseDown, 80, 80))
    picker.mouseUp(with: mouse(.leftMouseUp, 80, 80))
    XCTAssertEqual(windowResults, [202, 101])

    picker.mouseDown(with: mouse(.leftMouseDown, 5, 5))
    picker.mouseUp(with: mouse(.leftMouseUp, 5, 5))
    XCTAssertEqual(windowResults, [202, 101])

    // Space toggles back to region mode; Esc cancels cleanly.
    picker.keyDown(with: key(49))
    XCTAssertFalse(picker.windowMode)
    XCTAssertNil(picker.highlightedWindow)
    XCTAssertEqual(modeEvents, [true, false])
    picker.keyDown(with: key(53))  // Esc
    XCTAssertEqual(regionResults, [nil])

    // Scroll mode must ignore Spacebar window toggle.
    picker.scrollMode = true
    picker.keyDown(with: key(49))
    XCTAssertFalse(picker.windowMode)
  }

  @MainActor func testCustomShortcutCombosPersistenceAndMacOSConflictDetection() async throws {
    let suite = "com.lumado.test.customshortcuts.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // Event conversion: requires Command/Control or Function key.
    func keyEvent(_ code: Int, flags: NSEvent.ModifierFlags) -> NSEvent {
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: UInt16(code))!
    }
    XCTAssertNil(ShortcutCombo.from(event: keyEvent(kVK_ANSI_4, flags: [])))
    XCTAssertNil(ShortcutCombo.from(event: keyEvent(kVK_ANSI_4, flags: [.shift])))
    let cmdShift4 = try XCTUnwrap(
      ShortcutCombo.from(event: keyEvent(kVK_ANSI_4, flags: [.command, .shift])))
    XCTAssertEqual(cmdShift4.display, "⇧⌘4")
    let cmdShift3 = try XCTUnwrap(
      ShortcutCombo.from(event: keyEvent(kVK_ANSI_3, flags: [.command, .shift])))
    XCTAssertEqual(cmdShift3.display, "⇧⌘3")
    let f18 = try XCTUnwrap(ShortcutCombo.from(event: keyEvent(kVK_F18, flags: [])))
    XCTAssertEqual(f18.display, "F18")

    // Default macOS symbolic hotkeys (nil/absent) conflict with ⇧⌘3 and ⇧⌘4.
    XCTAssertEqual(
      SystemShortcutConflict.activeScreenshotConflict(for: cmdShift4, symbolicHotKeys: nil)?
        .symbolicID, "30")
    XCTAssertEqual(
      SystemShortcutConflict.activeScreenshotConflict(for: cmdShift3, symbolicHotKeys: [:])?
        .symbolicID, "28")

    // Disabling macOS's built-in ⇧⌘4 clears the conflict cleanly.
    let macHotKeys: [String: Any] = ["30": ["enabled": false]]
    XCTAssertNil(
      SystemShortcutConflict.activeScreenshotConflict(for: cmdShift4, symbolicHotKeys: macHotKeys))
    XCTAssertNotNil(
      SystemShortcutConflict.activeScreenshotConflict(for: cmdShift3, symbolicHotKeys: macHotKeys))

    // Shortcuts persistence & live conflict recheck when user disables Apple's shortcut.
    var simulatedAppleHotKeys: [String: Any] = [:]
    let shortcuts = Shortcuts(defaults: defaults, bindings: []) { simulatedAppleHotKeys }
    shortcuts.set(cmdShift4, for: 0)
    XCTAssertNotNil(shortcuts.systemConflicts[0])
    XCTAssertNil(shortcuts.label(for: 0))

    simulatedAppleHotKeys = ["30": ["enabled": false]]
    shortcuts.register()
    XCTAssertNil(shortcuts.systemConflicts[0])
    XCTAssertEqual(shortcuts.label(for: 0), "⇧⌘4")

    // Reopening from UserDefaults preserves the custom ⇧⌘4 combo.
    let reopened = Shortcuts(defaults: defaults, bindings: []) { simulatedAppleHotKeys }
    XCTAssertEqual(reopened.combos[0], cmdShift4)
    XCTAssertEqual(reopened.label(for: 0), "⇧⌘4")

    // Reset defaults restores ⌥⇧⌘1.
    reopened.resetDefaults()
    XCTAssertEqual(reopened.label(for: 0), "⌥⇧⌘1")
    XCTAssertEqual(reopened.label(for: 3), "⌥⇧⌘R")

    // One-click preset assigns macOS's ⇧⌘4 / ⇧⌘3 directly and surfaces conflicts until disabled.
    simulatedAppleHotKeys = [:]
    reopened.useMacScreenshotDefaults()
    XCTAssertEqual(reopened.combos[0]?.display, "⇧⌘4")
    XCTAssertEqual(reopened.combos[2]?.display, "⇧⌘3")
    XCTAssertEqual(reopened.systemConflicts[0]?.symbolicID, "30")
    XCTAssertEqual(reopened.systemConflicts[2]?.symbolicID, "28")

    let tracked = ShortcutConflictGuideController.trackedItems(from: reopened)
    XCTAssertEqual(tracked.map(\.combo.display), ["⇧⌘4", "⇧⌘3"])
    XCTAssertEqual(
      tracked.map(\.builtIn.name),
      ["Save picture of selected area as a file", "Save picture of screen as a file"])

    simulatedAppleHotKeys = ["28": ["enabled": false], "30": ["enabled": false]]
    reopened.register()
    XCTAssertTrue(reopened.systemConflicts.isEmpty)
    XCTAssertTrue(ShortcutConflictGuideController.trackedItems(from: reopened).isEmpty)
    XCTAssertEqual(reopened.label(for: 0), "⇧⌘4")
    XCTAssertEqual(reopened.label(for: 2), "⇧⌘3")
  }

  @MainActor func testSettingsKeepsLauncherAndNavigatesBackToOriginatingWindow() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "com.lumado.test.settingsnav.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    delegate.shortcuts = Shortcuts(defaults: defaults, bindings: [])
    let launcher = delegate.makeLauncher()
    delegate.launcher = launcher
    launcher.orderBack(nil)
    defer {
      delegate.prefs?.orderOut(nil)
      launcher.orderOut(nil)
      delegate.window.orderOut(nil)
    }

    // Opening Settings from Quick Capture must keep the launcher window open and return to it.
    XCTAssertTrue(launcher.isVisible)
    delegate.performQuickAction(.settings)
    let prefs = try XCTUnwrap(delegate.prefs)
    XCTAssertTrue(prefs.delegate === delegate)
    XCTAssertEqual(delegate.settingsReturnTarget, .launcher)
    XCTAssertTrue(launcher.isVisible)

    // Returning from Settings closes Settings and focuses Quick Capture.
    delegate.returnFromSettings()
    XCTAssertFalse(prefs.isVisible)
    XCTAssertTrue(launcher.isVisible)

    // Opening Settings from Library remembers Library as the return target.
    delegate.openSettings(returningTo: .library)
    XCTAssertEqual(delegate.settingsReturnTarget, .library)
    delegate.returnFromSettings()
    XCTAssertFalse(prefs.isVisible)
    XCTAssertTrue(delegate.window.isVisible)

    // Open Library shortcut from Settings closes Settings and opens Library.
    delegate.openSettings(returningTo: .launcher)
    delegate.openLibraryFromSettings()
    XCTAssertFalse(prefs.isVisible)
    XCTAssertTrue(delegate.window.isVisible)
  }

  @MainActor func testPopoverModeShowsOpenAppOnlyInPopover() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)

    let launcher = delegate.makeLauncher()
    let launcherHost = try XCTUnwrap(launcher.contentView as? NSHostingView<QuickCapture>)
    XCTAssertFalse(launcherHost.rootView.isPopover)

    delegate.configureQuickPopover()
    let popoverHost = try XCTUnwrap(
      delegate.quickPopover.contentViewController as? NSHostingController<QuickCapture>)
    XCTAssertTrue(popoverHost.rootView.isPopover)
  }

  @MainActor func testMediaRetentionOptionsDefaultsAndSafePruning() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let tempExports = FileManager.default.temporaryDirectory.appendingPathComponent(
      "TempExportTest-" + UUID().uuidString)
    let suite = "com.lumado.test.retention.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: tempExports)
    }

    // Defaults strictly to Off and offers 7, 30, 90, and 365 day options.
    XCTAssertEqual(MediaRetention.current(defaults: defaults), .never)
    XCTAssertEqual(MediaRetention.allCases.map(\.rawValue), [0, 7, 30, 90, 365])
    MediaRetention.set(.days30, defaults: defaults)
    XCTAssertEqual(MediaRetention.current(defaults: defaults), .days30)
    defaults.set(999, forKey: MediaRetention.key)
    XCTAssertEqual(MediaRetention.current(defaults: defaults), .never)

    // Seed captures at different ages: 2 days, 10 days, 45 days, 120 days, 400 days.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let delegate = AppDelegate()
    try delegate.bootstrap(at: root, isolated: true)
    defer { delegate.studio.indexingJobs.values.forEach { $0.cancel() } }
    let studio = try XCTUnwrap(delegate.studio)

    func addCapture(title: String, daysAgo: Double) throws -> Capture {
      let id = UUID().uuidString
      let item = Capture(
        id: id, group: id, version: 1,
        created: now.addingTimeInterval(-daysAgo * 86_400),
        title: title, suffix: "png", indexed: true)
      let image = Fixture.card(width: 120, height: 80)
      try studio.library.store(item, data: try Raster.encode(image))
      try studio.library.thumbnail(item, image: image)
      studio.items.insert(item, at: 0)
      return item
    }

    let c2 = try addCapture(title: "Fresh 2d", daysAgo: 2)
    let c10 = try addCapture(title: "Ten 10d", daysAgo: 10)
    let c45 = try addCapture(title: "FortyFive 45d", daysAgo: 45)
    let c120 = try addCapture(title: "HundredTwenty 120d", daysAgo: 120)
    let c400 = try addCapture(title: "Old 400d", daysAgo: 400)
    studio.select(c2)

    // Off policy deletes nothing.
    XCTAssertEqual(studio.pruneExpiredCaptures(for: .never, now: now), 0)
    XCTAssertEqual(studio.items.count, 5)

    // 365-day policy deletes only the 400-day capture and its files on disk.
    let oldOriginal = studio.library.original(c400)
    let oldThumb = studio.library.thumb(c400)
    XCTAssertTrue(FileManager.default.fileExists(atPath: oldOriginal.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: oldThumb.path))
    XCTAssertEqual(studio.pruneExpiredCaptures(for: .days365, now: now), 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: oldOriginal.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: oldThumb.path))
    XCTAssertEqual(Set(studio.items.map(\.id)), Set([c2.id, c10.id, c45.id, c120.id]))

    // 90-day policy respects protected IDs (e.g. pending upload) and active edits.
    XCTAssertEqual(
      studio.pruneExpiredCaptures(for: .days90, now: now, protectedIDs: [c120.id]), 0)
    XCTAssertEqual(studio.items.count, 4)

    // Selecting c120 with protectSelected keeps it while pruning unlocked 30-day items (c45).
    studio.select(c120)
    XCTAssertEqual(
      studio.pruneExpiredCaptures(for: .days30, now: now, protectSelected: true), 1)
    XCTAssertEqual(Set(studio.items.map(\.id)), Set([c2.id, c10.id, c120.id]))

    // Without protection, 7-day policy removes c10 and c120, leaving only c2 and updating selection.
    XCTAssertEqual(studio.pruneExpiredCaptures(for: .days7, now: now), 2)
    XCTAssertEqual(studio.items.map(\.id), [c2.id])
    XCTAssertEqual(studio.selected, c2.id)
    XCTAssertEqual(try studio.library.load().map(\.id), [c2.id])

    // Stale temporary Lumado-<UUID> export folders are cleaned, while fresh and unrelated folders stay.
    let fm = FileManager.default
    try fm.createDirectory(at: tempExports, withIntermediateDirectories: true)
    let staleExport = tempExports.appendingPathComponent("Lumado-" + UUID().uuidString)
    let freshExport = tempExports.appendingPathComponent("Lumado-" + UUID().uuidString)
    let unrelated = tempExports.appendingPathComponent("Lumado-not-a-uuid")
    for dir in [staleExport, freshExport, unrelated] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try fm.setAttributes(
      [.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: staleExport.path)
    try fm.setAttributes(
      [.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: freshExport.path)
    try fm.setAttributes(
      [.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: unrelated.path)

    XCTAssertEqual(MediaRetention.cleanTemporaryExports(in: tempExports, now: now), 1)
    XCTAssertFalse(fm.fileExists(atPath: staleExport.path))
    XCTAssertTrue(fm.fileExists(atPath: freshExport.path))
    XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
  }
}
