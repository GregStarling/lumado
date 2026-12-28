import AppKit

enum Keyboard {
  static let selectionHelp =
    "Arrow keys move the selection. Shift and arrows resize it. Option moves ten points. Return confirms. Escape cancels."

  static func step(_ event: NSEvent) -> CGPoint? {
    guard event.modifierFlags.intersection([.control, .command]).isEmpty else { return nil }
    let delta: CGFloat = event.modifierFlags.contains(.option) ? 10 : 1
    switch event.keyCode {
    case 123: return CGPoint(x: -delta, y: 0)
    case 124: return CGPoint(x: delta, y: 0)
    case 125: return CGPoint(x: 0, y: -delta)
    case 126: return CGPoint(x: 0, y: delta)
    default: return nil
    }
  }

  static func selection(_ event: NSEvent, current: CGRect, bounds: CGRect, minimum: CGFloat)
    -> CGRect?
  {
    guard let offset = step(event), min(bounds.width, bounds.height) >= minimum else { return nil }
    var rect = current
    if rect.width < minimum || rect.height < minimum {
      let w = max(minimum, floor(bounds.width / 2))
      let h = max(minimum, floor(bounds.height / 2))
      rect = CGRect(
        x: floor(bounds.midX - w / 2), y: floor(bounds.midY - h / 2), width: w, height: h)
    }
    if event.modifierFlags.contains(.shift) {
      rect.size.width = min(bounds.maxX - rect.minX, max(minimum, rect.width + offset.x))
      rect.size.height = min(bounds.maxY - rect.minY, max(minimum, rect.height + offset.y))
    } else {
      rect.origin.x = max(bounds.minX, min(bounds.maxX - rect.width, rect.minX + offset.x))
      rect.origin.y = max(bounds.minY, min(bounds.maxY - rect.height, rect.minY + offset.y))
    }
    return rect
  }

  @MainActor static func describe(_ rect: CGRect, in view: NSView) {
    view.setAccessibilityValue(
      "\(Int(rect.width)) by \(Int(rect.height)) points, left \(Int(rect.minX)), top \(Int(view.bounds.maxY - rect.maxY))"
    )
    NSAccessibility.post(element: view, notification: .valueChanged)
  }
}
