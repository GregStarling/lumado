import SwiftUI

// Synthetic inputs only. This path never starts services, reads history or obtains capture permissions.
enum Fixture {
  static func card(width: Int = 1440, height: Int = 720, palette: Int = 0) -> CGImage {
    let ctx = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    ctx.scaleBy(x: CGFloat(width) / 1440, y: CGFloat(height) / 720)
    let first =
      palette == 1
      ? NSColor(srgbRed: 0.92, green: 0.65, blue: 0.5, alpha: 1)
      : NSColor(srgbRed: 0.08, green: 0.49, blue: 0.49, alpha: 1)
    let last =
      palette == 1
      ? NSColor(srgbRed: 0.52, green: 0.19, blue: 0.15, alpha: 1)
      : NSColor(srgbRed: 0.035, green: 0.12, blue: 0.24, alpha: 1)
    NSGradient(starting: first, ending: last)!.draw(
      in: CGRect(x: 0, y: 0, width: 1440, height: 720), angle: -37)
    func line(_ str: String, _ y: CGFloat, _ font: NSFont) {
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.white,
      ]
      (str as NSString).draw(
        at: NSPoint(x: 720 - (str as NSString).size(withAttributes: attributes).width / 2, y: y),
        withAttributes: attributes)
    }
    line("S T U D I O    /    0 7", 495, .systemFont(ofSize: 22, weight: .medium))
    line(palette == 1 ? "Early light" : "Quiet hours", 300, NSFont(name: "Georgia", size: 116)!)
    line("Browse collection  →", 207, .systemFont(ofSize: 31, weight: .medium))
    return ctx.makeImage()!
  }
  static func privateCard() -> CGImage {
    let ctx = CGContext(
      data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for (i, line) in ["Contact details", "alex@example.com", "(415) 555-0198"].enumerated() {
      (line as NSString).draw(
        at: CGPoint(x: 300, y: 420 - i * 130),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: 56, weight: i == 0 ? .bold : .regular),
          .foregroundColor: NSColor.darkGray,
        ])
    }
    return ctx.makeImage()!
  }
  @MainActor static func preview(at url: URL) throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: temp) }
    let s = try Studio(at: temp)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1120, height: 650), styleMask: .borderless,
      backing: .buffered, defer: false)
    let host = NSHostingView(rootView: Workspace(s: s, window: window))
    window.contentView = host
    func snap(_ name: String, width: Int = 1120, height: Int = 650, dark: Bool = false) throws {
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.setContentSize(NSSize(width: width, height: height))
      host.frame = CGRect(x: 0, y: 0, width: width, height: height)
      RunLoop.main.run(until: Date().addingTimeInterval(0.28))
      host.layoutSubtreeIfNeeded()
      let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
      host.cacheDisplay(in: host.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: url.appendingPathComponent(name + ".png"))
    }
    let recorder = RecordingController(directory: temp) { _ in }
    let access = MacAccess(read: { AccessState() })
    func quick(_ name: String, dark: Bool = false, query: String = "", granted: Bool = false) throws {
      let access = MacAccess(read: { AccessState(screen: granted) })
      let view = NSHostingView(
        rootView: QuickCapture(
          studio: s, recorder: recorder, access: access, perform: { _ in }, query: query))
      let panel = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 408, height: 510),
        styleMask: .borderless, backing: .buffered, defer: false)
      panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      panel.contentView = view
      RunLoop.main.run(until: Date().addingTimeInterval(0.28))
      view.layoutSubtreeIfNeeded()
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: url.appendingPathComponent(name + ".png"))
    }
    func panelShot<V: View>(_ content: V, _ name: String, dark: Bool = false) throws {
      let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
      let panel = NSWindow(
        contentRect: CGRect(origin: .zero, size: view.fittingSize),
        styleMask: .borderless, backing: .buffered, defer: false)
      panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      panel.contentView = view
      RunLoop.main.run(until: Date().addingTimeInterval(0.24))
      panel.setContentSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: url.appendingPathComponent(name + ".png"))
    }
    func guide(_ name: String, dark: Bool = false) throws {
      try panelShot(AccessGuide(access: access, done: {}), name, dark: dark)
    }
    let suite = "Lumado.Fixture." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let keys = Shortcuts(defaults: defaults, bindings: [])
    try panelShot(
      PreferencesView(
        shortcuts: keys, sharing: {}, update: {}, login: .notRegistered,
        access: access, setup: {}
      ).defaultAppStorage(defaults), "Settings")
    let conflictKeys = Shortcuts(defaults: defaults, bindings: []) { [:] }
    conflictKeys.useMacScreenshotDefaults()
    try panelShot(
      PreferencesView(
        shortcuts: conflictKeys, sharing: {}, update: {}, login: .notRegistered,
        access: access, setup: {}
      ).defaultAppStorage(defaults), "SettingsConflict")
    try panelShot(
      ShortcutConflictGuideView(
        shortcuts: conflictKeys,
        tracked: ShortcutConflictGuideController.trackedItems(from: conflictKeys),
        reopenSettings: {}, close: {}),
      "ShortcutGuide")
    let sharing = SharingController(directory: temp) { _, _ in }
    try panelShot(
      SharePreferences(controller: sharing, draft: ShareSettings())
        .frame(width: 560, height: 650), "Destinations")
    try panelShot(ShareList(controller: sharing).frame(width: 560, height: 380), "Uploads")
    try panelShot(TeamSetup(controller: sharing), "Connect")
    try panelShot(
      SharePreferences(controller: sharing, draft: ShareSettings(destination: .s3))
        .frame(width: 560, height: 650), "Storage")
    try panelShot(ShareList(controller: sharing).frame(width: 490, height: 240), "UploadsSmall")
    let dialog = NSAlert()
    dialog.messageText = "Text annotation"
    let input = NSTextField(string: "Check this area")
    input.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
    dialog.accessoryView = input
    dialog.addButton(withTitle: "Apply")
    dialog.addButton(withTitle: "Cancel")
    dialog.styleForLumado()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    if let view = dialog.window.contentView {
      view.layoutSubtreeIfNeeded()
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: url.appendingPathComponent("AnnotationDialog.png"))
    }
    try guide("Access")
    try guide("AccessDark", dark: true)
    try quick("QuickEmpty")
    try snap("Empty")
    try quick("QuickAfterSetup", granted: true)
    try snap("EmptyAfterSetup", width: 820, height: 520)
    s.add(card(), title: "Navigation", showPreview: false)
    s.add(card(palette: 1), title: "Cover study", showPreview: false)
    let region = Region(display: 1, rect: unitSquare)
    s.add(
      card(palette: 1), title: "Homepage — Revised headline for mobile", region: region,
      showPreview: false)
    s.add(card(), region: region, prior: s.current, showPreview: false)
    s.edit(
      Artwork(marks: [
        Mark(
          kind: .rectangle, points: [CGPoint(x: 0.363, y: 0.25), CGPoint(x: 0.637, y: 0.367)],
          width: 8)
      ]))
    try quick("QuickCapture")
    try quick("QuickDark", dark: true)
    s.notice = "Copied to clipboard"
    try quick("Copied")
    s.notice = ""
    try quick("NoResults", query: "unmatched query")
    try snap("Editor")
    if let item = s.current, let image = s.preview {
      try panelShot(QuickLookCard(s: s, item: item, image: image, close: {}), "Preview")
    }
    try snap("Compact", width: 820, dark: true)
    try snap("Minimum", width: 820, height: 520)
    s.comparing = true
    try snap("Versions")
    if let item = s.current {
      let comparison = try s.delivery(item, comparing: s.previous)
      if let image = comparison.image {
        try Raster.encode(image).write(to: url.appendingPathComponent("Comparison.png"))
      }
      try panelShot(DeliveryView(s: s, export: comparison).lumadoStage(), "SendPair")
      s.outgoing = comparison
      try snap("ShareWindow", width: 820, height: 520)
      s.outgoing = nil
      s.stacked = true
      try snap("Stacked", width: 820)
    }
    s.comparing = false
    s.tool = .spotlight
    s.edit(
      Artwork(marks: [
        Mark(
          kind: .spotlight, points: [CGPoint(x: 0.26, y: 0.37), CGPoint(x: 0.74, y: 0.63)],
          rgb: s.strokeColor, width: 7)
      ]))
    try snap("Spotlight")
    try snap("SpotlightCompact", width: 820, dark: true)
    let contacts = privateCard()
    s.add(contacts, title: "Sample contacts", showPreview: false)
    if let item = s.current {
      let hits = try PrivacyScan.read(contacts).suggestions
      s.scans[item.id] = hits
      s.reviewing = true
      try snap("ReviewWindow", width: 820, height: 520)
      s.reviewing = false
      try panelShot(PrivacyReview(s: s).lumadoStage(), "Privacy")
      try panelShot(DeliveryView(s: s, export: try s.delivery(item)).lumadoStage(), "Share")
    }
    try quick("MoreCaptures")
    try quick("Matched", query: "Homepage")
    recorder.options.microphone = true
    recorder.show()
    try quick("Recorder")
    recorder.options.gif = true
    try quick("GIF", dark: true)
    recorder.close()
    try panelShot(CountdownBar(timer: ScreenshotCountdown(), cancel: {}), "Timer")
    let scroll = try ScrollSession(first: contacts) { _ in }
    scroll.configure(
      ScrollDriver(allowed: { true }, requestAccess: {}, onTarget: { true }, advance: { false }))
    try panelShot(ScrollBar(session: scroll), "Scrolling")
    scroll.toggleAutomatic()
    try panelShot(ScrollBar(session: scroll), "ScrollingPaused")
    for job in s.indexingJobs.values { job.cancel() }
  }
}
