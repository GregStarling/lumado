import AppKit

@MainActor
enum MenuBar {
  static let icon: NSImage? = {
    let url = Bundle.main.url(forResource: "MenuBird", withExtension: "svg")
      ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/MenuBird.svg")
    if let bird = NSImage(contentsOf: url) {
      bird.isTemplate = true
      return bird
    }
    return NSImage(systemSymbolName: "viewfinder.circle.fill", accessibilityDescription: "Lumado")?
      .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
  }()


  static let name = "LumadoCapture"
  static func positionKey(_ name: String) -> String { "NSStatusItem Preferred Position " + name }

  // A newly added item normally goes to the far left of the extras. On a
  // crowded MacBook this can be behind the camera, even when isVisible is true.
  static func initialDistance(rightArea: CGRect?) -> Int? {
    guard let area = rightArea, area.width >= 100 else { return nil }
    return min(275, Int(area.width * 0.4))
  }

  static func configure(
    _ item: NSStatusItem, rightArea: CGRect?, defaults: UserDefaults = .standard
  ) {
    // Keep an older placement saved by Command-dragging the unnamed item.
    if let original = item.autosaveName, defaults.object(forKey: positionKey(original)) != nil {
      return
    }
    if let distance = initialDistance(rightArea: rightArea) {
      // AppKit has no public position setter. Supply a volatile app-local
      // hint only. A position saved by the user always wins, and macOS can
      // ignore this convention. Never set global or Control Center defaults.
      defaults.register(defaults: [positionKey(name): distance])
    }
    item.autosaveName = name
  }

  static func clearsCamera(_ frame: CGRect, left: CGRect?, right: CGRect?) -> Bool {
    guard !frame.isEmpty else { return false }
    guard let left, let right else { return true }
    return [left, right].contains {
      $0.minX <= frame.minX && frame.maxX <= $0.maxX && $0.intersects(frame)
    }
  }
}

@MainActor final class DropTarget: NSView {
  var handle: (NSPasteboard) -> Bool = { _ in false }
  static let types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func accepts(_ sender: NSDraggingInfo) -> Bool {
    sender.draggingSourceOperationMask.contains(.copy)
      && sender.draggingPasteboard.availableType(from: Self.types) != nil
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let accepted = accepts(sender)
    (superview as? NSStatusBarButton)?.highlight(accepted)
    return accepted ? .copy : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    (superview as? NSStatusBarButton)?.highlight(false)
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { (superview as? NSStatusBarButton)?.highlight(false) }
    return accepts(sender) && handle(sender.draggingPasteboard)
  }
}
