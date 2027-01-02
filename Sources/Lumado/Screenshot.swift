import AppKit
import ScreenCaptureKit

extension NSScreen {
  var lumadoID: CGDirectDisplayID {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
}
extension Region {
  func crop(_ image: CGImage) throws -> CGImage {
    guard let output = image.croppedDetached(to: rect.imagePixels(in: image)) else {
      throw Problem("Select a larger area on one display.")
    }
    return output
  }
}

struct WindowCandidate: Equatable {
  let id: CGWindowID
  let frame: CGRect
  let appName: String
  let title: String

  var label: String {
    title.isEmpty ? appName : "\(appName) — \(title)"
  }

  /// Convert a Quartz top-left window frame into a display's local AppKit bottom-left coordinates.
  static func localFrame(window: CGRect, display: CGRect) -> CGRect? {
    let clipped = window.intersection(display)
    guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
    return CGRect(
      x: clipped.minX - display.minX,
      y: display.height - (clipped.maxY - display.minY),
      width: clipped.width,
      height: clipped.height)
  }

  /// Return the front-most window containing `point` (candidates are ordered front-to-back).
  static func hit(at point: CGPoint, in candidates: [Self]) -> Self? {
    candidates.first { $0.frame.contains(point) }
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
    case region, screenshot, window, scroll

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

  private static func frontToBackWindows(from catalog: SCShareableContent) -> [SCWindow] {
    let pid = ProcessInfo.processInfo.processIdentifier
    let eligible = catalog.windows.filter {
      $0.isOnScreen && $0.windowLayer == 0
        && $0.owningApplication?.processID != pid
        && $0.frame.width > 30 && $0.frame.height > 30
    }
    guard
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return eligible }
    var rank = [CGWindowID: Int]()
    for (index, info) in list.enumerated() {
      if let number = info[kCGWindowNumber as String] as? NSNumber {
        rank[CGWindowID(number.uint32Value)] = index
      }
    }
    return eligible.sorted { lhs, rhs in
      (rank[lhs.windowID] ?? Int.max) < (rank[rhs.windowID] ?? Int.max)
    }
  }

  private static func candidates(for display: SCDisplay, from windows: [SCWindow])
    -> [WindowCandidate]
  {
    windows.compactMap { window in
      guard let local = WindowCandidate.localFrame(window: window.frame, display: display.frame)
      else { return nil }
      return WindowCandidate(
        id: window.windowID,
        frame: local,
        appName: window.owningApplication?.applicationName ?? "Window",
        title: window.title ?? "")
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
          var frames = [(NSScreen, SCDisplay, CGImage)]()
          for screen in NSScreen.screens {
            if let display = catalog.displays.first(where: { $0.displayID == screen.lumadoID }) {
              let img = try await frame(display, catalog: catalog, mode: mode)
              frames.append((screen, display, img))
            }
          }
          guard !frames.isEmpty else { throw Problem("No displays available.") }
          let ordered = Self.frontToBackWindows(from: catalog)
          var windows = Set<Int>()
          if mode == .scroll {
            for window in ordered {
              guard let pid = window.owningApplication?.processID, pid > 0, pid != getpid()
              else { continue }
              windows.insert(Int(window.windowID))
            }
          }
          show(frames, mode: mode, scrollWindows: windows, pickableWindows: ordered)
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
          let ordered = Self.frontToBackWindows(from: catalog)
          guard !ordered.isEmpty else { throw Problem("Open a visible window to capture it.") }
          var frames = [(NSScreen, SCDisplay, CGImage)]()
          for screen in NSScreen.screens {
            if let display = catalog.displays.first(where: { $0.displayID == screen.lumadoID }) {
              let img = try await frame(display, catalog: catalog, mode: .window)
              frames.append((screen, display, img))
            }
          }
          guard !frames.isEmpty else { throw Problem("No displays available.") }
          show(frames, mode: .window, pickableWindows: ordered)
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
    s.add(try region.crop(image), region: region, showPreview: true)
  }
  private func captureWindow(_ window: SCWindow) {
    Task {
      do {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await render(filter, points: window.frame.size)
        s.add(image, title: window.owningApplication?.applicationName ?? "Window")
      } catch {
        s.failure = error.localizedDescription
        s.onOpen()
      }
    }
  }

  func show(
    _ frames: [(NSScreen, SCDisplay, CGImage)], mode: SelectionMode = .region,
    scrollWindows: Set<Int> = [], pickableWindows: [SCWindow] = []
  ) {
    let entries = frames.map { screen, display, image in
      (screen, image, mode == .scroll ? [] : Self.candidates(for: display, from: pickableWindows))
    }
    showPanels(entries, mode: mode, scrollWindows: scrollWindows, pickableWindows: pickableWindows)
  }

  func showPanels(
    _ frames: [(NSScreen, CGImage, [WindowCandidate])], mode: SelectionMode = .region,
    scrollWindows: Set<Int> = [], pickableWindows: [SCWindow] = []
  ) {
    dismiss()
    NSApp.activate(ignoringOtherApps: true)
    let byID = Dictionary(uniqueKeysWithValues: pickableWindows.map { ($0.windowID, $0) })
    let mouse = NSEvent.mouseLocation
    var pickers = [RegionPicker]()
    for (screen, image, candidates) in frames {
      let panel = RegionWindow(
        contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
      panel.level = .screenSaver
      panel.isReleasedWhenClosed = false
      panel.acceptsMouseMovedEvents = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      let selector = RegionPicker(
        frame: NSRect(origin: .zero, size: screen.frame.size), image: image,
        windowCandidates: candidates, windowMode: mode == .window)
      selector.scrollMode = mode == .scroll
      selector.clickForDisplay = mode == .screenshot
      if screen.frame.contains(mouse) {
        selector.point = CGPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY)
        if mode == .window { selector.selectInitialWindow() }
      }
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
      selector.finishWindow = { [weak self] windowID in
        self?.dismiss()
        guard let self, let target = byID[windowID] else { return }
        self.captureWindow(target)
      }
      panel.contentView = selector
      panel.makeFirstResponder(selector)
      panel.orderFrontRegardless()
      if screen.frame.contains(mouse) { panel.makeKey() }
      overlays.append(panel)
      pickers.append(selector)
    }
    for picker in pickers {
      picker.onToggleWindowMode = { [weak self, weak picker] enabled in
        guard let self, let picker else { return }
        for panel in self.overlays {
          if let other = panel.contentView as? RegionPicker, other !== picker {
            other.setWindowMode(enabled, broadcast: false)
          }
        }
      }
    }
  }
  func dismiss() {
    for panel in overlays {
      if let picker = panel.contentView as? RegionPicker {
        picker.finish = nil
        picker.finishWindow = nil
        picker.onToggleWindowMode = nil
        picker.releaseBackdrop()
      }
      panel.orderOut(nil)
      panel.contentView = nil
    }
    overlays = []
  }
}
final class RegionWindow: NSWindow { override var canBecomeKey: Bool { true } }
final class RegionPicker: NSView {
  private final class BackdropView: NSView {
    private let dimLayer = CALayer()
    init(frame: CGRect, image: CGImage) {
      super.init(frame: frame)
      wantsLayer = true
      autoresizingMask = [.width, .height]
      if let layer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        layer.contentsGravity = .resize
        dimLayer.backgroundColor = CGColor(gray: 0, alpha: 0.27)
        dimLayer.frame = bounds
        dimLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.addSublayer(dimLayer)
        CATransaction.commit()
      }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      dimLayer.frame = bounds
      CATransaction.commit()
    }
    func clearContents() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.contents = nil
      CATransaction.commit()
    }
  }

  private final class OverlayView: NSView {
    weak var owner: RegionPicker?
    init(frame: CGRect, owner: RegionPicker) {
      self.owner = owner
      super.init(frame: frame)
      wantsLayer = true
      autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      owner?.drawOverlay(in: dirtyRect)
    }
  }

  let image: CGImage
  let windowCandidates: [WindowCandidate]
  private var backdropView: BackdropView?
  private var overlayView: OverlayView?
  private var keyboardSelection = false
  var scrollMode = false
  private(set) var windowMode = false
  private(set) var highlightedWindow: WindowCandidate?
  var canPickWindow: Bool { !scrollMode && !windowCandidates.isEmpty }
  var clickForDisplay = false {
    didSet {
      setAccessibilityHelp(
        (clickForDisplay ? "Click for the full display or drag to select. " : "")
          + (canPickWindow ? "Press Space to pick a window. " : "")
          + Keyboard.selectionHelp)
    }
  }
  var anchor: CGPoint?
  var point = CGPoint.zero
  var finish: ((CGRect?) -> Void)?
  var finishWindow: ((CGWindowID) -> Void)?
  var onToggleWindowMode: ((Bool) -> Void)?

  init(
    frame: CGRect, image: CGImage, windowCandidates: [WindowCandidate] = [],
    windowMode: Bool = false
  ) {
    self.image = image
    self.windowCandidates = windowCandidates
    self.windowMode = windowMode && !windowCandidates.isEmpty
    super.init(frame: frame)
    wantsLayer = true
    let backdrop = BackdropView(frame: bounds, image: image)
    let overlay = OverlayView(frame: bounds, owner: self)
    backdropView = backdrop
    overlayView = overlay
    addSubview(backdrop)
    addSubview(overlay)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Screenshot area")
    setAccessibilityHelp(
      (self.windowMode
        ? "Click a window to capture, Tab to cycle windows, Space for region selection, Escape to cancel."
        : Keyboard.selectionHelp))
  }
  required init?(coder: NSCoder) { fatalError() }
  override var wantsUpdateLayer: Bool { true }
  override var needsDisplay: Bool {
    didSet {
      if needsDisplay { overlayView?.needsDisplay = true }
    }
  }
  func releaseBackdrop() {
    backdropView?.clearContents()
  }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: windowMode ? .pointingHand : .crosshair)
  }

  func selectInitialWindow() {
    guard windowMode else { return }
    highlightedWindow = WindowCandidate.hit(at: point, in: windowCandidates) ?? windowCandidates.first
    needsDisplay = true
  }

  func setWindowMode(_ enabled: Bool, broadcast: Bool = true) {
    let target = enabled && canPickWindow
    guard target != windowMode else { return }
    windowMode = target
    anchor = nil
    keyboardSelection = false
    if target {
      highlightedWindow =
        WindowCandidate.hit(at: point, in: windowCandidates) ?? windowCandidates.first
      if let highlightedWindow {
        setAccessibilityValue(highlightedWindow.label)
        NSAccessibility.post(element: self, notification: .valueChanged)
      }
    } else {
      highlightedWindow = nil
      setAccessibilityValue(nil)
    }
    window?.invalidateCursorRects(for: self)
    needsDisplay = true
    if broadcast { onToggleWindowMode?(target) }
  }

  func cycleWindow(step: Int) {
    guard windowMode, !windowCandidates.isEmpty else { return }
    keyboardSelection = true
    let count = windowCandidates.count
    let nextIndex: Int
    if let current = highlightedWindow, let idx = windowCandidates.firstIndex(of: current) {
      nextIndex = (idx + step % count + count) % count
    } else {
      nextIndex = step >= 0 ? 0 : count - 1
    }
    highlightedWindow = windowCandidates[nextIndex]
    if let highlightedWindow {
      setAccessibilityValue(highlightedWindow.label)
      NSAccessibility.post(element: self, notification: .valueChanged)
    }
    needsDisplay = true
  }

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

  private func drawHelpBanner(_ text: String) {
    let help = text as NSString
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: SelectionOverlay.ink,
    ]
    let size = help.size(withAttributes: attributes)
    let origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 80)
    SelectionOverlay.plate(CGRect(origin: origin, size: size).insetBy(dx: -15, dy: -10))
    help.draw(at: origin, withAttributes: attributes)
  }

  func croppedRectForViewRect(_ rect: CGRect) -> (cropPixels: CGRect, destRect: CGRect)? {
    guard bounds.width > 0, bounds.height > 0, image.width > 0, image.height > 0 else { return nil }
    let clipped = rect.intersection(bounds)
    guard !clipped.isNull, !clipped.isEmpty else { return nil }
    let sx = CGFloat(image.width) / bounds.width
    let sy = CGFloat(image.height) / bounds.height
    let leftPx = max(0, floor(clipped.minX * sx) - 1)
    let rightPx = min(CGFloat(image.width), ceil(clipped.maxX * sx) + 1)
    let topPx = max(0, floor((bounds.height - clipped.maxY) * sy) - 1)
    let bottomPx = min(CGFloat(image.height), ceil((bounds.height - clipped.minY) * sy) + 1)
    guard rightPx > leftPx, bottomPx > topPx else { return nil }
    let cropPixels = CGRect(x: leftPx, y: topPx, width: rightPx - leftPx, height: bottomPx - topPx)
    let destRect = CGRect(
      x: leftPx / sx,
      y: bounds.height - bottomPx / sy,
      width: cropPixels.width / sx,
      height: cropPixels.height / sy)
    return (cropPixels, destRect)
  }

  func croppedRectForLens(_ lens: CGRect) -> (cropPixels: CGRect, destRect: CGRect)? {
    guard bounds.width > 0, bounds.height > 0, image.width > 0, image.height > 0,
      lens.width > 0, lens.height > 0
    else { return nil }
    let sx = CGFloat(image.width) / bounds.width
    let sy = CGFloat(image.height) / bounds.height
    let centerPxX = point.x * sx
    let centerPxY = (bounds.height - point.y) * sy
    let leftPx = max(0, floor(centerPxX - lens.width / 12) - 1)
    let rightPx = min(CGFloat(image.width), ceil(centerPxX + lens.width / 12) + 1)
    let topPx = max(0, floor(centerPxY - lens.height / 12) - 1)
    let bottomPx = min(CGFloat(image.height), ceil(centerPxY + lens.height / 12) + 1)
    guard rightPx > leftPx, bottomPx > topPx else { return nil }
    let cropPixels = CGRect(x: leftPx, y: topPx, width: rightPx - leftPx, height: bottomPx - topPx)
    let destRect = CGRect(
      x: lens.midX + (leftPx - centerPxX) * 6,
      y: lens.midY + (centerPxY - bottomPx) * 6,
      width: cropPixels.width * 6,
      height: cropPixels.height * 6)
    return (cropPixels, destRect)
  }

  private func drawCropped(_ rect: CGRect, in ctx: CGContext) {
    guard let mapping = croppedRectForViewRect(rect),
      let cropped = image.cropping(to: mapping.cropPixels)
    else { return }
    ctx.draw(cropped, in: mapping.destRect)
  }

  override func draw(_ dirtyRect: NSRect) {
    drawOverlay(in: dirtyRect)
  }

  func drawOverlay(in dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    if windowMode {
      if let target = highlightedWindow {
        ctx.saveGState()
        ctx.clip(to: target.frame)
        drawCropped(target.frame, in: ctx)
        NSColor(srgbRed: 0.125, green: 0.335, blue: 0.846, alpha: 0.14).setFill()
        target.frame.fill()
        ctx.restoreGState()
        SelectionOverlay.outline(target.frame)

        // Show the target app/window name on a crisp Lumado badge.
        let raw = target.label
        let caption = (raw.count > 54 ? "\(raw.prefix(51))…" : raw) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
          .foregroundColor: SelectionOverlay.ink,
        ]
        let sz = caption.size(withAttributes: attrs)
        let bx = max(
          bounds.minX + 20, min(bounds.maxX - sz.width - 20, target.frame.midX - sz.width / 2))
        let by = max(
          bounds.minY + 20, min(bounds.maxY - 120, target.frame.midY - sz.height / 2))
        let badge = CGRect(x: bx, y: by, width: sz.width, height: sz.height).insetBy(dx: -14, dy: -8)
        SelectionOverlay.plate(badge)
        caption.draw(at: CGPoint(x: bx, y: by), withAttributes: attrs)
      }
      drawHelpBanner("Click a window to capture — Space for region, Tab to cycle, Esc to cancel")
      return
    }
    if anchor != nil {
      let rect = selection
      ctx.saveGState()
      ctx.clip(to: rect)
      drawCropped(rect, in: ctx)
      ctx.restoreGState()
      SelectionOverlay.outline(rect)
    }
    if (scrollMode || clickForDisplay || canPickWindow) && anchor == nil {
      let help: String
      if scrollMode {
        help = "Select content to auto-scroll — Esc to cancel"
      } else if clickForDisplay && canPickWindow {
        help = "Drag to select, Space for window, click for full screen, or Esc"
      } else if clickForDisplay {
        help = "Drag to select, click for full screen, or Esc to cancel"
      } else {
        help = "Drag to select, Space for window, or Esc to cancel"
      }
      drawHelpBanner(help)
    }
    guard bounds.width > 0, bounds.height > 0 else { return }
    let sx = CGFloat(image.width) / bounds.width
    let sy = CGFloat(image.height) / bounds.height
    let px = Int(point.x * sx)
    let py = Int((bounds.height - point.y) * sy)
    let plate = magnifierFrame
    let pos = plate.origin
    SelectionOverlay.plate(plate)
    let lens = CGRect(x: pos.x + 6, y: pos.y + 34, width: plate.width - 12, height: plate.height - 40)
    if let mapping = croppedRectForLens(lens),
      let cropped = image.cropping(to: mapping.cropPixels)
    {
      ctx.saveGState()
      NSBezierPath(roundedRect: lens, xRadius: 7, yRadius: 7).addClip()
      ctx.interpolationQuality = .none
      ctx.draw(cropped, in: mapping.destRect)
      ctx.restoreGState()
    }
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
    if windowMode {
      keyboardSelection = false
      point = convert(event.locationInWindow, from: nil)
      let hit = WindowCandidate.hit(at: point, in: windowCandidates)
      if hit != highlightedWindow {
        highlightedWindow = hit
        needsDisplay = true
      }
      return
    }
    guard !keyboardSelection else { return }
    point = convert(event.locationInWindow, from: nil)
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    keyboardSelection = false
    if windowMode {
      point = convert(event.locationInWindow, from: nil)
      highlightedWindow = WindowCandidate.hit(at: point, in: windowCandidates)
      needsDisplay = true
      return
    }
    setAccessibilityValue(nil)
    mouseMoved(with: event)
    anchor = point
  }
  override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseUp(with event: NSEvent) {
    if windowMode {
      point = convert(event.locationInWindow, from: nil)
      if let target = WindowCandidate.hit(at: point, in: windowCandidates) ?? highlightedWindow {
        finishWindow?(target.id)
      }
      return
    }
    mouseMoved(with: event)
    if clickForDisplay && !keyboardSelection && anchor == point && event.clickCount == 1 {
      finish?(unitSquare)
      return
    }
    confirm()
  }
  private func confirm() {
    if windowMode {
      if let target = highlightedWindow ?? windowCandidates.first {
        finishWindow?(target.id)
      }
      return
    }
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
    case 49:
      if canPickWindow {
        setWindowMode(!windowMode)
      } else {
        super.keyDown(with: event)
      }
    case 48 where windowMode:
      cycleWindow(step: event.modifierFlags.contains(.shift) ? -1 : 1)
    case 123 where windowMode, 126 where windowMode:
      cycleWindow(step: -1)
    case 124 where windowMode, 125 where windowMode:
      cycleWindow(step: 1)
    default:
      guard !windowMode else {
        super.keyDown(with: event)
        return
      }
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
