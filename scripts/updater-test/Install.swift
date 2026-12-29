import AppKit
import Sparkle

// Test-only executable. It runs in the disposable copy, never in the shipped
// app. It links Lumado's real library and artwork code, without the capture,
// hotkey, device, sharing, or login services.
@main
final class Install: LumadoUpdateDriver, NSApplicationDelegate {
  let host = Bundle.main
  private var updater: SPUUpdater!
  private var version = ""
  private var root: URL!
  private var identity = ""

  static func main() {
    let app = NSApplication.shared
    let delegate = Install(hostBundle: .main, delegate: nil)
    app.setActivationPolicy(.prohibited)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func finish(_ result: String) -> Never {
    let destination = root.appendingPathComponent("result.txt")
    try? result.write(to: destination, atomically: true, encoding: .utf8)
    exit(result == "PASS" ? 0 : 1)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let identifier = host.bundleIdentifier, identifier.hasPrefix("app.lumado.qa."),
      let build = host.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
      ["1", "2"].contains(build),
      let path = host.object(forInfoDictionaryKey: "LumadoProbeDirectory") as? String,
      let feed = host.object(forInfoDictionaryKey: "SUFeedURL") as? String,
      let url = URL(string: feed), url.host == "127.0.0.1", url.scheme == "http"
    else { exit(2) }
    identity = identifier
    version = build
    root = URL(fileURLWithPath: path, isDirectory: true)
    guard
      host.bundleURL.standardizedFileURL.path
        == root.appendingPathComponent("old/Lumado.app").standardizedFileURL.path,
      (try? String(contentsOf: root.appendingPathComponent("identity"), encoding: .utf8))
        == identifier
    else { exit(2) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
      self.finish("Timed out on build " + self.version)
    }
    do {
      try checkData()
      canRelaunch = { true }
      present = { [unowned self] alert in
        let click = self.root.appendingPathComponent("update-click")
        guard self.version == "1", alert.messageText == "Lumado 1.0.2 is available",
          alert.buttons.map({ $0.title }) == ["Update", "Not Now"],
          !FileManager.default.fileExists(atPath: click.path)
        else { self.finish("Unexpected update prompt: " + alert.messageText) }
        do { try Data("Update".utf8).write(to: click, options: .withoutOverwriting) }
        catch { self.finish(error.localizedDescription) }
        return .alertFirstButtonReturn
      }
      updater = SPUUpdater(
        hostBundle: host, applicationBundle: host, userDriver: self, delegate: nil)
      try updater.start()
      updater.checkForUpdates()
    } catch { finish(String(describing: error)) }
  }

  private func checkData() throws {
    let library = try Library(at: root.appendingPathComponent("library"))
    let reference = root.appendingPathComponent("sample.png")
    let defaults = UserDefaults.standard
    let style = Artwork(marks: [
      Mark(
        kind: .spotlight, points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.7, y: 0.8)],
        rgb: [1, 0.35, 0.55])
    ])
    let existing = try library.load()
    if version == "1" {
      guard existing.isEmpty else { finish("Expected an empty test library") }
      let context = CGContext(
        data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
      let image = context.makeImage()!
      let item = Capture(
        group: identity, version: 1, title: "Local sample", suffix: "png", art: style)
      try library.store(item, data: Raster.encode(image))
      try Raster.encode(style.render(image)).write(to: reference)
      defaults.set("editor", forKey: "afterCapture")
      defaults.set(item.id, forKey: "probeItem")
      guard defaults.synchronize() else { finish("Cannot persist test preferences") }
    } else {
      guard existing.count == 1, let item = existing.first, item.group == identity,
        item.art == style,
        item.id == defaults.string(forKey: "probeItem"),
        defaults.string(forKey: "afterCapture") == "editor"
      else { finish("Library or preferences changed on relaunch") }
      let original = try Raster.load(library.original(item))
      guard try Raster.encode(item.art.render(original)) == Data(contentsOf: reference) else {
        finish("Edited sample changed after upgrading")
      }
    }
    try String(getpid()).write(
      to: root.appendingPathComponent("pid-" + version), atomically: true, encoding: .utf8)
  }

  override func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    let reason = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
    guard version == "2", reason?.int32Value == SPUNoUpdateFoundReason.onLatestVersion.rawValue
    else {
      finish(String(describing: error))
    }
    acknowledgement()
    UserDefaults.standard.removePersistentDomain(forName: identity)
    finish("PASS")
  }
  override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    finish(String(describing: error as NSError))
  }
}
