import AppKit
import Combine
import QuartzCore
import SwiftUI

struct EditorCanvas: NSViewRepresentable {
  @ObservedObject var studio: Studio
  func makeNSView(context: Context) -> DrawingView { DrawingView(studio: studio) }
  func updateNSView(_ view: DrawingView, context: Context) {
    view.syncWithStudio()
    view.window?.invalidateCursorRects(for: view)
  }
}

@MainActor private final class CanvasImageHostView: NSView {
  let imageLayer = CALayer()
  override var wantsUpdateLayer: Bool { true }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    let rootLayer = CALayer()
    rootLayer.actions = [
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "sublayers": NSNull(),
    ]
    imageLayer.contentsGravity = .resize
    imageLayer.magnificationFilter = .linear
    imageLayer.minificationFilter = .trilinear
    imageLayer.actions = [
      "contents": NSNull(),
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "hidden": NSNull(),
      "contentsScale": NSNull(),
    ]
    rootLayer.addSublayer(imageLayer)
    self.layer = rootLayer
    self.wantsLayer = true
    self.layerContentsRedrawPolicy = .never
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor private final class CanvasOverlayView: NSView {
  weak var drawingView: DrawingView?
  override var isOpaque: Bool { false }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    drawingView?.drawOverlay(dirtyRect)
  }
}

@MainActor final class DrawingView: NSView {
  private struct UnderlayCacheKey: Equatable {
    let captureID: String?
    let baseID: ObjectIdentifier
    let crop: CGRect
    let nonSpotlightMarks: [Mark]
  }
  private struct PendingNudge {
    let captureID: String
    let index: Int
    var mark: Mark
  }

  let studio: Studio
  var draft: Mark?
  // Flatten non-Spotlight edits once per gesture, so moving the window
  // never exposes an unredacted original or stacks a second shadow.
  private var underlay: CGImage?
  private var cachedUnderlayKey: UnderlayCacheKey?
  private var cachedUnderlayImage: CGImage?
  private(set) var spotlightUnderlayRenderCount = 0
  var hasCachedSpotlightUnderlay: Bool { cachedUnderlayImage != nil }

  var dragOrigin = CGPoint.zero
  var initial: Mark?
  var resizing = false

  var nudgeDebounceInterval: TimeInterval = 0.18
  private var pendingNudge: PendingNudge?
  nonisolated(unsafe) private var nudgeWorkItem: DispatchWorkItem?
  nonisolated(unsafe) private var windowCloseObserver: NSObjectProtocol?
  var hasPendingNudge: Bool { pendingNudge != nil }

  private let imageHostView = CanvasImageHostView(frame: .zero)
  private let overlay = CanvasOverlayView(frame: .zero)
  var imageLayer: CALayer { imageHostView.imageLayer }
  var overlayView: NSView { overlay }

  private var lastLayerImageID: ObjectIdentifier?
  private var lastLayerFrame: CGRect = .zero
  private var lastLayerScale: CGFloat = 0
  private var lastOverlayDirtyRect: CGRect = .zero
  private var wasDrawingSpotlightOverlay = false
  private var lastSyncedBounds: CGRect = .zero
  private var lastSyncedActiveMark: Int?
  private var lastSyncedTool: Tool?
  private var lastSyncedCrop: CGRect?
  private var cancellables = Set<AnyCancellable>()

  var tool: Tool { studio.tool }
  var imageFrame: CGRect {
    guard let img = studio.preview else { return .zero }
    return bounds.fit(CGSize(width: img.width, height: img.height))
  }
  var originalFrame: CGRect {
    let frame = imageFrame
    let crop = studio.current?.art.crop ?? unitSquare
    let w = frame.width / crop.width
    let h = frame.height / crop.height
    return CGRect(x: frame.minX - crop.minX * w, y: frame.minY - crop.minY * h, width: w, height: h)
  }
  var factor: CGFloat { originalFrame.width / CGFloat(studio.base?.width ?? 1) }
  override var acceptsFirstResponder: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  init(studio: Studio) {
    self.studio = studio
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never

    overlay.drawingView = self
    imageHostView.autoresizingMask = [.width, .height]
    overlay.autoresizingMask = [.width, .height]
    addSubview(imageHostView)
    addSubview(overlay)

    setAccessibilityElement(true)
    setAccessibilityLabel("Image markup canvas")
    setAccessibilityRole(.group)
    setAccessibilityHelp(
      "Brackets select annotations. Arrows move a selection. Option and arrows move ten pixels. Delete removes it."
    )

    studio.flushPendingEdit()
    studio.onFlushPendingEdit = { [weak self] in
      self?.flushPendingNudge()
    }
    studio.onPendingMarkChanged = { [weak self] in
      guard let self else { return }
      if let pending = self.studio.pendingMarkOverride, pending.captureID == self.studio.selected {
        if pending.mark.kind == .spotlight, self.underlay == nil,
          let art = self.studio.current?.art, let base = self.studio.base
        {
          self.underlay = self.preSpotlightUnderlay(for: art, base: base)
        }
      } else if self.draft == nil {
        self.underlay = nil
      }
      self.syncImageLayer()
      self.invalidateOverlay()
    }

    studio.$selected.dropFirst().sink { [weak self] newSelected in
      guard let self else { return }
      if newSelected != self.cachedUnderlayKey?.captureID {
        self.clearUnderlayCache()
      }
      if let pending = self.pendingNudge, pending.captureID != newSelected {
        self.discardPendingNudge()
      }
    }.store(in: &cancellables)

    studio.$base.dropFirst().sink { [weak self] newBase in
      guard let self else { return }
      let newBaseID = newBase.map { ObjectIdentifier($0) }
      if newBaseID != self.cachedUnderlayKey?.baseID {
        self.clearUnderlayCache()
      }
    }.store(in: &cancellables)

    studio.$preview.dropFirst().sink { [weak self] newPreview in
      guard let self else { return }
      self.syncImageLayer(previewOverride: .some(newPreview))
    }.store(in: &cancellables)

    syncImageLayer()
  }

  required init?(coder: NSCoder) { fatalError() }

  deinit {
    nudgeWorkItem?.cancel()
    if let token = windowCloseObserver {
      NotificationCenter.default.removeObserver(token)
    }
  }

  override func layout() {
    super.layout()
    imageHostView.frame = bounds
    overlay.frame = bounds
    let boundsChanged = bounds != lastSyncedBounds
    lastSyncedBounds = bounds
    syncImageLayer()
    if boundsChanged && (!lastOverlayDirtyRect.isEmpty || draft != nil || studio.activeMark != nil) {
      invalidateOverlay(full: true)
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    imageHostView.frame = bounds
    overlay.frame = bounds
    let boundsChanged = bounds != lastSyncedBounds
    lastSyncedBounds = bounds
    syncImageLayer()
    if boundsChanged && (!lastOverlayDirtyRect.isEmpty || draft != nil || studio.activeMark != nil) {
      invalidateOverlay(full: true)
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      studio.flushPendingEdit()
    }
    if let token = windowCloseObserver {
      NotificationCenter.default.removeObserver(token)
      windowCloseObserver = nil
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      windowCloseObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.studio.flushPendingEdit()
        }
      }
    }
    syncImageLayer()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    syncImageLayer()
  }

  override func resignFirstResponder() -> Bool {
    studio.flushPendingEdit()
    return super.resignFirstResponder()
  }

  override func resetCursorRects() {
    addCursorRect(imageFrame, cursor: tool == .select ? .arrow : .crosshair)
  }

  func clearUnderlayCache() {
    cachedUnderlayKey = nil
    cachedUnderlayImage = nil
  }

  func syncWithStudio() {
    invalidateUnderlayCacheIfNeeded()
    let prevFrame = lastLayerFrame
    syncImageLayer()
    let crop = studio.current?.art.crop
    let activeChanged = studio.activeMark != lastSyncedActiveMark
    let toolChanged = studio.tool != lastSyncedTool
    let cropChanged = crop != lastSyncedCrop
    let frameChanged = lastLayerFrame != prevFrame
    lastSyncedActiveMark = studio.activeMark
    lastSyncedTool = studio.tool
    lastSyncedCrop = crop
    if frameChanged || cropChanged {
      invalidateOverlay(full: true)
    } else if activeChanged || toolChanged {
      invalidateOverlay()
    }
  }

  private func invalidateUnderlayCacheIfNeeded() {
    guard let key = cachedUnderlayKey else { return }
    let currentBaseID = studio.base.map { ObjectIdentifier($0) }
    if key.captureID != studio.selected || key.baseID != currentBaseID {
      clearUnderlayCache()
    }
  }

  private func preSpotlightUnderlay(for art: Artwork, base: CGImage) -> CGImage? {
    invalidateUnderlayCacheIfNeeded()
    let nonSpotlights = art.marks.filter { $0.kind != .spotlight }
    let key = UnderlayCacheKey(
      captureID: studio.selected,
      baseID: ObjectIdentifier(base),
      crop: art.crop,
      nonSpotlightMarks: nonSpotlights
    )
    if key == cachedUnderlayKey, let cached = cachedUnderlayImage {
      return cached
    }
    var background = art
    background.marks = nonSpotlights
    let rendered = try? background.render(base)
    spotlightUnderlayRenderCount += 1
    if let rendered {
      cachedUnderlayKey = key
      cachedUnderlayImage = rendered
    } else {
      clearUnderlayCache()
    }
    return rendered
  }

  private var displayedDraft: Mark? {
    if let draft { return draft }
    if let pending = studio.pendingMarkOverride, pending.captureID == studio.selected {
      return pending.mark
    }
    return nil
  }

  private func syncImageLayer(previewOverride: CGImage?? = nil) {
    let previewImage = previewOverride ?? studio.preview
    let displayed: CGImage?
    if let activeDraft = displayedDraft, activeDraft.kind == .spotlight {
      displayed = underlay ?? previewImage
    } else {
      displayed = previewImage
    }
    let frame: CGRect
    if let displayed, !bounds.isEmpty {
      frame = bounds.fit(CGSize(width: displayed.width, height: displayed.height))
    } else {
      frame = .zero
    }
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let imgID = displayed.map { ObjectIdentifier($0) }
    guard imgID != lastLayerImageID || frame != lastLayerFrame || scale != lastLayerScale else {
      return
    }
    lastLayerImageID = imgID
    lastLayerFrame = frame
    lastLayerScale = scale
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    imageHostView.imageLayer.contents = displayed
    imageHostView.imageLayer.frame = frame
    imageHostView.imageLayer.contentsScale = scale
    imageHostView.imageLayer.isHidden = (displayed == nil || frame.isEmpty)
    CATransaction.commit()
  }

  private func markOverlayRect(_ mark: Mark) -> CGRect {
    guard let base = studio.base else { return imageFrame }
    let b = mark.bounds(CGRect(x: 0, y: 0, width: base.width, height: base.height))
    let screen = CGRect(
      x: originalFrame.minX + b.minX * factor,
      y: originalFrame.minY + b.minY * factor,
      width: b.width * factor,
      height: b.height * factor
    )
    let pad: CGFloat
    switch mark.kind {
    case .arrow:
      pad = max(24, mark.width * factor * 7 + 12)
    case .text, .step:
      pad = max(28, mark.width * factor * 4 + 16)
    default:
      pad = max(20, mark.width * factor * 2 + 12)
    }
    return screen.insetBy(dx: -pad, dy: -pad)
  }

  private func computeOverlayDirtyRect() -> CGRect {
    let f = imageFrame
    guard !f.isEmpty else { return .zero }
    let activeDraft = displayedDraft
    var rect = CGRect.null
    if let activeDraft {
      rect = rect.union(markOverlayRect(activeDraft))
    }
    if tool == .select, let i = studio.activeMark,
      let marks = studio.current?.art.marks, marks.indices.contains(i)
    {
      rect = rect.union(hitBox(activeDraft ?? marks[i]).insetBy(dx: -14, dy: -14))
    }
    if rect.isNull { return .zero }
    return rect.intersection(f).integral
  }

  private var isDrawingSpotlightOverlay: Bool {
    guard let activeDraft = displayedDraft, activeDraft.kind == .spotlight,
      let marks = studio.current?.art.marks
    else {
      return false
    }
    if !activeDraft.box.isEmpty { return true }
    return marks.contains { $0.kind == .spotlight && !$0.box.isEmpty }
  }

  private func invalidateOverlay(full: Bool = false) {
    let newRect = computeOverlayDirtyRect()
    let spotlightActive = isDrawingSpotlightOverlay
    let spotlightToggled = spotlightActive != wasDrawingSpotlightOverlay
    wasDrawingSpotlightOverlay = spotlightActive

    if full || spotlightToggled {
      lastOverlayDirtyRect = newRect
      overlay.needsDisplay = true
      return
    }
    if lastOverlayDirtyRect.isEmpty && newRect.isEmpty {
      return
    }
    let dirty: CGRect
    if lastOverlayDirtyRect.isEmpty {
      dirty = newRect
    } else if newRect.isEmpty {
      dirty = lastOverlayDirtyRect
    } else {
      dirty = lastOverlayDirtyRect.union(newRect)
    }
    lastOverlayDirtyRect = newRect
    let clipped = dirty.intersection(bounds).integral
    if !clipped.isEmpty {
      overlay.setNeedsDisplay(clipped)
    }
  }

  func drawOverlay(_ dirtyRect: NSRect) {
    guard studio.preview != nil, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let f = imageFrame
    guard !f.isEmpty else { return }
    let activeDraft = displayedDraft
    ctx.saveGState()
    ctx.clip(to: f)
    if let activeDraft, activeDraft.kind == .spotlight, var marks = studio.current?.art.marks {
      if tool == .select, let i = studio.activeMark, marks.indices.contains(i) {
        marks[i] = activeDraft
      } else {
        marks.append(activeDraft)
      }
      Artwork.drawSpotlights(marks, in: originalFrame, visible: f, factor: factor)
    } else {
      activeDraft?.draw(originalFrame, factor: factor)
    }
    if let i = studio.activeMark, let marks = studio.current?.art.marks, marks.indices.contains(i),
      tool == .select
    {
      let box = hitBox(activeDraft ?? marks[i])
      NSColor.controlAccentColor.set()
      let border = NSBezierPath(rect: box)
      border.setLineDash([5, 3], count: 2, phase: 0)
      border.stroke()
      NSBezierPath(ovalIn: NSRect(x: box.maxX - 5, y: box.maxY - 5, width: 10, height: 10)).fill()
    }
    ctx.restoreGState()
  }

  private func scheduleNudgeFlush() {
    nudgeWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.flushPendingNudge()
      }
    }
    nudgeWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + nudgeDebounceInterval, execute: item)
  }

  private func discardPendingNudge() {
    nudgeWorkItem?.cancel()
    nudgeWorkItem = nil
    guard let pending = pendingNudge else { return }
    pendingNudge = nil
    if studio.pendingMarkOverride?.captureID == pending.captureID {
      studio.pendingMarkOverride = nil
    }
    if draft == pending.mark {
      draft = nil
    }
    if pending.mark.kind == .spotlight {
      underlay = nil
    }
    syncImageLayer()
    invalidateOverlay(full: true)
  }

  func flushPendingNudge() {
    nudgeWorkItem?.cancel()
    nudgeWorkItem = nil
    guard let pending = pendingNudge else { return }
    pendingNudge = nil
    if studio.pendingMarkOverride?.captureID == pending.captureID {
      studio.pendingMarkOverride = nil
    }
    let wasSpotlight = pending.mark.kind == .spotlight
    if draft == pending.mark {
      draft = nil
    }
    if wasSpotlight {
      underlay = nil
    }
    guard studio.selected == pending.captureID,
      var art = studio.current?.art,
      art.marks.indices.contains(pending.index)
    else {
      syncImageLayer()
      invalidateOverlay(full: true)
      return
    }
    art.marks[pending.index] = pending.mark
    let keepSelection = studio.tool == .select
    studio.edit(art)
    if keepSelection && studio.selected == pending.captureID && studio.tool == .select,
      let marks = studio.current?.art.marks, marks.indices.contains(pending.index)
    {
      studio.activeMark = pending.index
    }
    syncImageLayer()
    invalidateOverlay(full: true)
  }

  func hitBox(_ m: Mark) -> CGRect {
    guard let base = studio.base else { return .zero }
    let b = m.bounds(CGRect(x: 0, y: 0, width: base.width, height: base.height))
    return CGRect(
      x: originalFrame.minX + b.minX * factor, y: originalFrame.minY + b.minY * factor,
      width: b.width * factor, height: b.height * factor
    ).insetBy(dx: -5, dy: -5)
  }

  override func mouseDown(with event: NSEvent) {
    studio.flushPendingEdit()
    let p = convert(event.locationInWindow, from: nil)
    guard imageFrame.contains(p), let art = studio.current?.art else { return }
    window?.makeFirstResponder(self)
    dragOrigin = originalFrame.relative(p)
    initial = nil
    draft = nil
    if tool == .select {
      studio.activeMark = art.marks.indices.reversed().first {
        hitBox(art.marks[$0]).insetBy(dx: -5, dy: -5).contains(p)
      }
      if let i = studio.activeMark {
        let box = hitBox(art.marks[i])
        initial = art.marks[i]
        resizing = hypot(p.x - box.maxX, p.y - box.maxY) < 12
        if event.clickCount == 2 && initial?.kind == .text { enterText(art.marks[i], replace: i) }
      }
    } else {
      studio.activeMark = nil
      var mark = Mark(
        kind: tool, points: [dragOrigin], rgb: studio.strokeColor, width: studio.stroke)
      switch tool {
      case .text: enterText(mark)
      case .step:
        mark.label = String(art.marks.filter { $0.kind == .step }.count + 1)
        commit(mark)
      default: draft = mark
      }
    }
    underlay = nil
    if tool == .spotlight || initial?.kind == .spotlight, let base = studio.base,
      art.marks.contains(where: { $0.kind == .spotlight })
    {
      underlay = preSpotlightUnderlay(for: art, base: base)
    }
    syncImageLayer()
    invalidateOverlay()
  }

  func enterText(_ mark: Mark, replace: Int? = nil) {
    let dialog = NSAlert()
    dialog.messageText = "Text annotation"
    let input = NSTextField(string: mark.label)
    input.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
    dialog.accessoryView = input
    dialog.addButton(withTitle: "Apply")
    dialog.addButton(withTitle: "Cancel")
    dialog.window.initialFirstResponder = input
    if dialog.runLumadoModal() == .alertFirstButtonReturn, !input.stringValue.isEmpty,
      var art = studio.current?.art
    {
      var m = mark
      m.label = input.stringValue
      if let i = replace { art.marks[i] = m } else { art.marks.append(m) }
      studio.edit(art)
    }
    initial = nil
  }

  override func mouseDragged(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    let f = imageFrame
    let b = originalFrame.relative(
      .init(x: max(f.minX, min(f.maxX, p.x)), y: max(f.minY, min(f.maxY, p.y))))
    if let mark = initial, tool == .select {
      var changed = mark
      var dx = b.x - dragOrigin.x
      var dy = b.y - dragOrigin.y
      if mark.kind == .spotlight, !resizing, let crop = studio.current?.art.crop {
        dx = min(max(dx, min(0, crop.minX - mark.box.minX)), max(0, crop.maxX - mark.box.maxX))
        dy = min(max(dy, min(0, crop.minY - mark.box.minY)), max(0, crop.maxY - mark.box.maxY))
      }
      if resizing {
        let box = mark.bounds(unitSquare)
        if [.text, .step].contains(mark.kind) {
          changed.width = min(50, max(1, mark.width + dy * 50))
        } else {
          let sx = max(0.03, 1 + dx / max(0.0001, box.width))
          let sy = max(0.03, 1 + dy / max(0.0001, box.height))
          changed.points = mark.points.map {
            CGPoint(x: box.minX + ($0.x - box.minX) * sx, y: box.minY + ($0.y - box.minY) * sy)
          }
        }
      } else {
        changed.points = mark.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
      }
      draft = changed
    } else if tool == .pen {
      draft?.points.append(b)
    } else {
      draft?.points = [dragOrigin, b]
    }
    syncImageLayer()
    invalidateOverlay()
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      draft = nil
      initial = nil
      underlay = nil
      syncImageLayer()
      invalidateOverlay()
    }
    guard let draft, var art = studio.current?.art else { return }
    if draft.kind == .spotlight
      && (draft.box.width * originalFrame.width < 3 || draft.box.height * originalFrame.height < 3)
    {
      return
    }
    if tool == .select, let i = studio.activeMark, art.marks.indices.contains(i) {
      art.marks[i] = draft
      studio.edit(art)
      studio.activeMark = i
    } else if tool == .crop {
      guard draft.box.width * originalFrame.width >= 3, draft.box.height * originalFrame.height >= 3
      else { return }
      art.crop = draft.box.intersection(art.crop)
      studio.edit(art)
      studio.tool = .select
    } else if draft.points.count > 1 {
      commit(draft)
    }
  }

  func commit(_ mark: Mark) {
    guard var art = studio.current?.art else { return }
    art.marks.append(mark)
    studio.edit(art)
  }

  override func accessibilityValue() -> Any? {
    guard let marks = studio.current?.art.marks else { return nil }
    guard let index = studio.activeMark, marks.indices.contains(index) else {
      return "\(marks.count) annotations"
    }
    return "\(marks[index].kind.rawValue.capitalized) \(index + 1) of \(marks.count)"
  }

  override func keyDown(with event: NSEvent) {
    guard event.modifierFlags.intersection([.command, .control]).isEmpty else {
      studio.flushPendingEdit()
      super.keyDown(with: event)
      return
    }
    defer {
      NSAccessibility.post(element: self, notification: .valueChanged)
    }
    if let key = event.charactersIgnoringModifiers, key == "[" || key == "]",
      let marks = studio.current?.art.marks, !marks.isEmpty
    {
      studio.flushPendingEdit()
      let forward = key == "]"
      let current = studio.activeMark ?? (forward ? -1 : 0)
      draft = nil
      initial = nil
      underlay = nil
      studio.tool = .select
      studio.activeMark = (current + (forward ? 1 : -1) + marks.count) % marks.count
      syncImageLayer()
      invalidateOverlay()
    } else if let offset = Keyboard.step(event), tool == .select,
      let captureID = studio.selected, var art = studio.current?.art,
      let i = studio.activeMark, art.marks.indices.contains(i), let base = studio.base
    {
      if studio.hasPendingRestyle {
        studio.flushPendingEdit()
        guard let refreshed = studio.current?.art, refreshed.marks.indices.contains(i) else {
          return
        }
        art = refreshed
      }
      if let pending = pendingNudge, pending.captureID != captureID || pending.index != i {
        flushPendingNudge()
        guard let refreshed = studio.current?.art, refreshed.marks.indices.contains(i) else {
          return
        }
        art = refreshed
      }
      let currentMark = pendingNudge?.mark ?? art.marks[i]
      let dx = offset.x / CGFloat(base.width)
      let dy = offset.y / CGFloat(base.height)
      let movedPoints = currentMark.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
      guard
        movedPoints.contains(where: { art.crop.contains($0) })
          || currentMark.box.offsetBy(dx: dx, dy: dy).intersects(art.crop)
      else { return }
      var movedMark = currentMark
      movedMark.points = movedPoints
      if movedMark.kind == .spotlight && underlay == nil {
        underlay = preSpotlightUnderlay(for: art, base: base)
      }
      draft = movedMark
      pendingNudge = PendingNudge(captureID: captureID, index: i, mark: movedMark)
      studio.pendingMarkOverride = (captureID: captureID, index: i, mark: movedMark)
      syncImageLayer()
      invalidateOverlay()
      scheduleNudgeFlush()
    } else if event.keyCode == 51 || event.keyCode == 117 {
      flushPendingNudge()
      studio.deleteMark()
      syncImageLayer()
      invalidateOverlay()
    } else if event.keyCode == 53 {
      flushPendingNudge()
      draft = nil
      underlay = nil
      initial = nil
      studio.tool = .select
      studio.activeMark = nil
      syncImageLayer()
      invalidateOverlay()
    } else if let tool = Tool.allCases.first(where: {
      String($0.key) == event.charactersIgnoringModifiers
    }) {
      flushPendingNudge()
      studio.tool = tool
      studio.activeMark = nil
      syncImageLayer()
      invalidateOverlay()
    } else {
      flushPendingNudge()
      super.keyDown(with: event)
    }
  }
}
