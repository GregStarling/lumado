import AppKit
import ScreenCaptureKit

extension NSScreen {
  var lumadoID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
}
extension Region {
  func crop(_ image: CGImage) throws -> CGImage {
    guard let output = image.cropping(to: rect.imagePixels(in: image)) else {
      throw Problem("Select a larger area on one display.")
    }
    return output
  }
}

@MainActor final class Screenshot {
  let s: Studio
  var overlays = [NSWindow]()
  var busy = false
  let countdown = ScreenshotCountdown()
  var onCancelTimer: () -> Void = {}
  private(set) var scrolling: ScrollSession?
  var onScrollStart: () -> Void = {}
  var onSettings: () -> Void = {}
  private let preflight: () -> Bool
  private let request: () -> Bool
  init(
    _ s: Studio, preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    request: @escaping () -> Bool = CGRequestScreenCaptureAccess
  ) {
    self.s = s
    self.preflight = preflight
    self.request = request
  }
  enum Target {
    case area(Region?, Capture?)
    case full, window
  }
  enum SelectionMode {
    case region, screenshot, annotate, scroll

    // These two Skydive windows are separately composited on the display.
    // showsCursor only controls the system cursor. Match the owner, layer
    // and geometry so page graphics and unrelated windows remain visible.
    func excludesPointer(owner: String?, layer: Int, frame: CGRect, display: CGRect) -> Bool {
      guard self == .scroll, owner == "com.openai.sky.dive", frame.intersects(display) else {
        return false
      }
      switch layer {
      case 105: return frame.width <= 128 && frame.height <= 128  // Small arrow
      case 106: return frame.contains(display)  // Full-screen pointer and click ring
      default: return false
      }
    }

    func catalog() async throws -> SCShareableContent {
      // A pointer layer can be hidden while the user selects the region.
      try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: self != .scroll)
    }
  }

  func take(_ target: Target, mode: SelectionMode = .region, delayed: Bool = false) {
    if let scrolling {
      scrolling.bringForward()
      return
    }
    guard !busy else { return }
    if delayed && countdown.isRunning { return }
    countdown.cancel()
    busy = true
    Task {
      defer { busy = false }
      do {
        guard preflight() || request() else {
          throw Problem("Allow Screen Recording for Lumado in System Settings, then reopen Lumado.")
        }
        if delayed {
          guard overlays.isEmpty else { return }
          countdown.start(onCancel: onCancelTimer) { [weak self] in
            self?.take(target, mode: mode)
          }
          return
        }
        let catalog = try await mode.catalog()
        switch target {
        case .area(let region?, let prior):
          guard let display = catalog.displays.first(where: { $0.displayID == region.display })
          else {
            throw Problem(
              "The previous display is disconnected. Reconnect it or select another area.")
          }
          let img = try await frame(display, catalog: catalog)
          s.add(try region.crop(img), region: region, prior: prior)
        case .area(nil, _):
          var frames = [(NSScreen, CGImage)]()
          for screen in NSScreen.screens {
            if let display = catalog.displays.first(where: { $0.displayID == screen.lumadoID }) {
              let img = try await frame(display, catalog: catalog, mode: mode)
              frames.append((screen, img))
            }
          }
          guard !frames.isEmpty else { throw Problem("No displays available.") }
          // Only scroll a regular app window from the original capture.
          var windows = Set<Int>()
          if mode == .scroll {
            for window in catalog.windows where window.isOnScreen && window.windowLayer == 0 {
              guard let pid = window.owningApplication?.processID, pid > 0, pid != getpid()
              else { continue }
              windows.insert(Int(window.windowID))
            }
          }
          show(frames, mode: mode, scrollWindows: windows)
        case .full:
          let mouse = NSEvent.mouseLocation
          let id = NSScreen.screens.first(where: { $0.frame.contains(mouse) })?.lumadoID
          guard
            let display = catalog.displays.first(where: { $0.displayID == id })
              ?? catalog.displays.first
          else { throw Problem("No display found.") }
          let image = try await frame(display, catalog: catalog)
          s.add(
            image, title: "Display", region: Region(display: display.displayID, rect: unitSquare))
        case .window:
          let windows = catalog.windows.filter {
            $0.windowLayer == 0
              && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
              && $0.frame.width > 30 && $0.frame.height > 30
          }
          guard !windows.isEmpty else { throw Problem("Open a visible window to capture it.") }
          let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 390, height: 28))
          for (i, window) in windows.enumerated() {
            let title = window.title ?? ""
            let appName = window.owningApplication?.applicationName ?? "Window"
            menu.addItem(
              withTitle: title.isEmpty ? "\(i + 1). \(appName)" : "\(i + 1). \(appName) — \(title)"
            )
          }
          let alert = NSAlert()
          alert.messageText = "Capture a window"
          alert.accessoryView = menu
          alert.addButton(withTitle: "Capture")
          alert.addButton(withTitle: "Cancel")
          NSApp.activate(ignoringOtherApps: true)
          guard alert.runLumadoModal() == .alertFirstButtonReturn else { return }
          let w = windows[menu.indexOfSelectedItem]
          let filter = SCContentFilter(desktopIndependentWindow: w)
          let image = try await render(filter, points: w.frame.size)
          s.add(image, title: w.owningApplication?.applicationName ?? "Window")
        }
      } catch {
        dismiss()
        if !preflight() {
          onSettings()
        } else {
          s.failure = error.localizedDescription
          s.onOpen()
        }
      }
    }
  }
  static func displayFilter(
    _ display: SCDisplay, catalog: SCShareableContent, mode: SelectionMode
  ) -> SCContentFilter {
    let mine = catalog.applications.filter {
      $0.processID == ProcessInfo.processInfo.processIdentifier
    }
    let pointers = catalog.windows.filter {
      mode.excludesPointer(
        owner: $0.owningApplication?.bundleIdentifier, layer: $0.windowLayer,
        frame: $0.frame, display: display.frame)
    }
    // For an excluded-app filter, exceptions owned by other apps are
    // excluded too. Never add one of Lumado's own windows back.
    return SCContentFilter(
      display: display, excludingApplications: mine, exceptingWindows: pointers)
  }

  func frame(
    _ display: SCDisplay, catalog: SCShareableContent, mode: SelectionMode = .region
  ) async throws -> CGImage {
    let filter = Self.displayFilter(display, catalog: catalog, mode: mode)
    return try await render(filter, points: display.frame.size)
  }
  func render(_ filter: SCContentFilter, points: CGSize) async throws -> CGImage {
    let config = SCStreamConfiguration()
    config.showsCursor = false
    let scale = CGFloat(filter.pointPixelScale)
    config.width = Int(points.width * scale)
    config.height = Int(points.height * scale)
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }
  func saveSelection(
    _ image: CGImage, region: Region, mode: SelectionMode, scrollWindows: Set<Int> = []
  ) throws {
    if mode == .scroll {
      let first = try region.crop(image)
      guard let screen = NSScreen.screens.first(where: { $0.lumadoID == region.display }) else {
        throw Problem("Choose a connected display.")
      }
      let session = try ScrollSession(first: first) { [weak self] result in
        guard let self else { return }
        scrolling = nil
        if let result {
          s.add(result, title: "Scrolling screenshot", showPreview: false)
          s.onOpen()
        }
      }
      scrolling = session
      onScrollStart()
      let originalFrame = screen.frame
      let originalScale = screen.backingScaleFactor
      let driver = ScrollDriver.live(screen: screen, region: region, windows: scrollWindows)
      session.show(on: screen, region: region, driver: driver) { [weak self] in
        guard let self, self.preflight(),
          let display = NSScreen.screens.first(where: { $0.lumadoID == region.display }),
          display.frame == originalFrame, display.backingScaleFactor == originalScale
        else { throw Problem("Display changed.") }
        // Refresh window IDs for every sample, including the final read.
        // A cursor helper can reappear or recreate a layer mid-scroll.
        let content = try await SelectionMode.scroll.catalog()
        guard let target = content.displays.first(where: { $0.displayID == region.display })
        else { throw Problem("Display unavailable.") }
        guard content.applications.contains(where: { $0.processID == getpid() })
        else { throw Problem("Cannot exclude the controls.") }
        let frame = try await self.frame(target, catalog: content, mode: .scroll)
        return try region.crop(frame)
      }
      return
    }
    let previous = s.selected
    s.add(try region.crop(image), region: region, showPreview: mode != .annotate)
    if mode == .annotate && s.selected != previous {
      s.tool = .arrow
      s.onOpen()
    }
  }
  func show(
    _ frames: [(NSScreen, CGImage)], mode: SelectionMode = .region, scrollWindows: Set<Int> = []
  ) {
    dismiss()
    NSApp.activate(ignoringOtherApps: true)
    for (screen, image) in frames {
      let panel = RegionWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      panel.level = .screenSaver
      panel.isReleasedWhenClosed = false
      panel.acceptsMouseMovedEvents = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      let selector = RegionPicker(
        frame: NSRect(origin: .zero, size: screen.frame.size), image: image)
      selector.scrollMode = mode == .scroll
      selector.clickForDisplay = mode == .annotate || mode == .screenshot
      let id = screen.lumadoID
      selector.finish = { [weak self] rect in
        self?.dismiss()
        guard let rect, let self else { return }
        let region = Region(display: id, rect: rect)
        do {
          try saveSelection(image, region: region, mode: mode, scrollWindows: scrollWindows)
        } catch {
          s.failure = error.localizedDescription
          s.onOpen()
        }
      }
      panel.contentView = selector
      panel.makeFirstResponder(selector)
      panel.orderFrontRegardless()
      if screen.frame.contains(NSEvent.mouseLocation) { panel.makeKey() }
      overlays.append(panel)
    }
  }
  func dismiss() {
    overlays.forEach { $0.orderOut(nil) }
    overlays = []
  }
}
final class RegionWindow: NSWindow { override var canBecomeKey: Bool { true } }
final class RegionPicker: NSView {
  let image: CGImage
  private var keyboardSelection = false
  var scrollMode = false
  var clickForDisplay = false {
    didSet {
      setAccessibilityHelp(
        (clickForDisplay ? "Click for the full display or drag to select. " : "")
          + Keyboard.selectionHelp)
    }
  }
  var anchor: CGPoint?
  var point = CGPoint.zero
  var finish: ((CGRect?) -> Void)?
  init(frame: CGRect, image: CGImage) {
    self.image = image
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Screenshot area")
    setAccessibilityHelp(Keyboard.selectionHelp)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
  var selection: CGRect {
    let start = anchor ?? point
    return CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
      .standardized.intersection(bounds)
  }
  var magnifierFrame: CGRect {
    let width: CGFloat = 186
    let height: CGFloat = 102
    let x = point.x + width + 22 <= bounds.maxX ? point.x + 18 : point.x - width - 18
    let y = point.y > 124 ? point.y - height - 14 : point.y + 18
    let frame = CGRect(x: x, y: y, width: width, height: height)
    guard let anchor, frame.intersects(selection) else { return frame }

    // Near a corner, use the space on the outside of the drag, keeping the
    // cursor and the pixel count visible even for a nearly full-screen area.
    let below = point.y < anchor.y
    let room = below ? point.y - bounds.minY : bounds.maxY - point.y
    let h = min(height, max(64, room - 20))
    let edge = below
      ? max(bounds.minY + 6, point.y - h - 14)
      : min(bounds.maxY - h - 6, point.y + 14)
    return CGRect(x: x, y: edge, width: width, height: h)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.draw(image, in: bounds)
    NSColor.black.withAlphaComponent(0.27).setFill()
    bounds.fill()
    if anchor != nil {
      ctx.saveGState()
      ctx.clip(to: selection)
      ctx.draw(image, in: bounds)
      ctx.restoreGState()
      SelectionOverlay.outline(selection)
    }
    if (scrollMode || clickForDisplay) && anchor == nil {
      let help =
        (scrollMode
        ? "Select content to auto-scroll — Esc to cancel"
        : "Drag to select, click for full screen, or Esc to cancel") as NSString
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: SelectionOverlay.ink,
      ]
      let size = help.size(withAttributes: attributes)
      let origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 80)
      SelectionOverlay.plate(CGRect(origin: origin, size: size).insetBy(dx: -15, dy: -10))
      help.draw(at: origin, withAttributes: attributes)
    }
    let sx = CGFloat(image.width) / bounds.width
    let sy = CGFloat(image.height) / bounds.height
    let px = Int(point.x * sx)
    let py = Int((bounds.height - point.y) * sy)
    let plate = magnifierFrame
    let pos = plate.origin
    SelectionOverlay.plate(plate)
    let lens = CGRect(x: pos.x + 6, y: pos.y + 34, width: plate.width - 12, height: plate.height - 40)
    ctx.saveGState()
    NSBezierPath(roundedRect: lens, xRadius: 7, yRadius: 7).addClip()
    ctx.interpolationQuality = .none
    ctx.translateBy(x: lens.midX - point.x * sx * 6, y: lens.midY - point.y * sy * 6)
    ctx.scaleBy(x: sx * 6, y: sy * 6)
    ctx.draw(image, in: bounds)
    ctx.restoreGState()
    SelectionOverlay.outline(CGRect(x: lens.midX - 3, y: lens.midY - 3, width: 6, height: 6))
    let label =
      anchor == nil
      ? "\(px), \(py)   Esc" : "\(Int(selection.width*sx)) × \(Int(selection.height*sy)) px"
    (label as NSString).draw(
      at: CGPoint(x: pos.x + 12, y: pos.y + 10),
      withAttributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: SelectionOverlay.ink,
      ])
  }
  override func mouseMoved(with event: NSEvent) {
    guard !keyboardSelection else { return }
    point = convert(event.locationInWindow, from: nil)
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    keyboardSelection = false
    setAccessibilityValue(nil)
    mouseMoved(with: event)
    anchor = point
  }
  override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseUp(with event: NSEvent) {
    mouseMoved(with: event)
    if clickForDisplay && !keyboardSelection && anchor == point && event.clickCount == 1 {
      finish?(unitSquare)
      return
    }
    confirm()
  }
  private func confirm() {
    let r = selection
    guard r.width >= 1, r.height >= 1 else {
      anchor = nil
      return
    }
    finish?(
      CGRect(
        x: r.minX / bounds.width, y: r.minY / bounds.height, width: r.width / bounds.width,
        height: r.height / bounds.height))
  }
  override func rightMouseDown(with event: NSEvent) { finish?(nil) }
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 53: finish?(nil)
    case 36, 76: confirm()
    default:
      guard let rect = Keyboard.selection(event, current: selection, bounds: bounds, minimum: 1)
      else {
        super.keyDown(with: event)
        return
      }
      keyboardSelection = true
      anchor = rect.origin
      point = CGPoint(x: rect.maxX, y: rect.maxY)
      Keyboard.describe(rect, in: self)
      needsDisplay = true
    }
  }
}
