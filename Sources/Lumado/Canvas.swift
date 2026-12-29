import AppKit
import SwiftUI

struct EditorCanvas: NSViewRepresentable {
  @ObservedObject var studio: Studio
  func makeNSView(context: Context) -> DrawingView { DrawingView(studio: studio) }
  func updateNSView(_ view: DrawingView, context: Context) {
    view.needsDisplay = true
    view.window?.invalidateCursorRects(for: view)
  }
}
@MainActor final class DrawingView: NSView {
  let studio: Studio
  var draft: Mark?
  // Flatten non-Spotlight edits once per gesture, so moving the window
  // never exposes an unredacted original or stacks a second shadow.
  private var underlay: CGImage?
  var dragOrigin = CGPoint.zero
  var initial: Mark?
  var resizing = false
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
  init(studio: Studio) {
    self.studio = studio
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityLabel("Image markup canvas")
    setAccessibilityRole(.group)
    setAccessibilityHelp(
      "Brackets select annotations. Arrows move a selection. Option and arrows move ten pixels. Delete removes it."
    )
  }
  required init?(coder: NSCoder) { fatalError() }
  override func resetCursorRects() {
    addCursorRect(imageFrame, cursor: tool == .select ? .arrow : .crosshair)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let img = studio.preview, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let f = imageFrame
    ctx.interpolationQuality = .high
    ctx.clip(to: f)
    if let draft, draft.kind == .spotlight, var marks = studio.current?.art.marks {
      ctx.draw(underlay ?? img, in: f)
      if tool == .select, let i = studio.activeMark, marks.indices.contains(i) {
        marks[i] = draft
      } else {
        marks.append(draft)
      }
      Artwork.drawSpotlights(marks, in: originalFrame, visible: f, factor: factor)
    } else {
      ctx.draw(img, in: f)
      draft?.draw(originalFrame, factor: factor)
    }
    if let i = studio.activeMark, let marks = studio.current?.art.marks, marks.indices.contains(i),
      tool == .select
    {
      let box = hitBox(draft ?? marks[i])
      NSColor.controlAccentColor.set()
      let border = NSBezierPath(rect: box)
      border.setLineDash([5, 3], count: 2, phase: 0)
      border.stroke()
      NSBezierPath(ovalIn: NSRect(x: box.maxX - 5, y: box.maxY - 5, width: 10, height: 10)).fill()
    }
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
      var background = art
      background.marks.removeAll { $0.kind == .spotlight }
      underlay = try? background.render(base)
    }
    needsDisplay = true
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
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    defer {
      draft = nil
      initial = nil
      underlay = nil
      needsDisplay = true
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
      super.keyDown(with: event)
      return
    }
    defer {
      needsDisplay = true
      NSAccessibility.post(element: self, notification: .valueChanged)
    }
    if let key = event.charactersIgnoringModifiers, key == "[" || key == "]",
      let marks = studio.current?.art.marks, !marks.isEmpty
    {
      let forward = key == "]"
      let current = studio.activeMark ?? (forward ? -1 : 0)
      draft = nil
      initial = nil
      studio.tool = .select
      studio.activeMark = (current + (forward ? 1 : -1) + marks.count) % marks.count
    } else if let offset = Keyboard.step(event), tool == .select, var art = studio.current?.art,
      let i = studio.activeMark, art.marks.indices.contains(i), let base = studio.base
    {
      let dx = offset.x / CGFloat(base.width)
      let dy = offset.y / CGFloat(base.height)
      let moved = art.marks[i].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
      guard
        moved.contains(where: { art.crop.contains($0) })
          || art.marks[i].box.offsetBy(dx: dx, dy: dy).intersects(art.crop)
      else { return }
      art.marks[i].points = moved
      studio.edit(art)
      studio.activeMark = i
    } else if event.keyCode == 51 || event.keyCode == 117 {
      studio.deleteMark()
    } else if event.keyCode == 53 {
      draft = nil
      underlay = nil
      initial = nil
      studio.tool = .select
      studio.activeMark = nil
    } else if let tool = Tool.allCases.first(where: {
      String($0.key) == event.charactersIgnoringModifiers
    }) {
      studio.tool = tool
      studio.activeMark = nil
    } else {
      super.keyDown(with: event)
    }
  }
}
