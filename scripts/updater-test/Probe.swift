import CryptoKit
import Foundation
import Sparkle

func fail(_ reason: String) -> Never {
  fputs("Updater probe failed: \(reason)\n", stderr)
  exit(1)
}

func run(_ command: String, _ arguments: String...) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: command)
  process.arguments = arguments
  try process.run()
  process.waitUntilExit()
  if process.terminationStatus != 0 { fail("\(command) exited \(process.terminationStatus)") }
}

let base = "http://127.0.0.1:\(CommandLine.arguments[1])"
let bundleID = "app.lumado.qa.\(UUID().uuidString)"
let feed = "\(base)/appcast.xml"

func prepare() throws {
  // Use a new signing key per run. Only the public key and signatures leave this function.
  let key = Curve25519.Signing.PrivateKey()
  try run("/usr/bin/ditto", "old/Lumado.app", "new/Lumado.app")
  let install = CommandLine.arguments.dropFirst(2).elementsEqual(["--install"])
  if install {
    try bundleID.write(toFile: "identity", atomically: true, encoding: .utf8)
  }
  for (name, version) in [("old", "1"), ("new", "2")] {
    let bundle = "\(name)/Lumado.app"
    let plist = URL(fileURLWithPath: "\(bundle)/Contents/Info.plist")
    guard
      var info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: plist),
        format: nil) as? [String: Any]
    else { fail("unreadable bundle settings") }
    if install {
      let fm = FileManager.default
      // The original main executable is sealed to its real Info.plist. Only
      // the fixture host should be present after switching bundle identity.
      try fm.removeItem(atPath: bundle + "/Contents/MacOS/Lumado")
      try fm.copyItem(atPath: "InstallProbe", toPath: bundle + "/Contents/MacOS/InstallProbe")
      info["CFBundleExecutable"] = "InstallProbe"
      info["CFBundleName"] = "Lumado Upgrade Test"
      info["LSUIElement"] = true
      info["LumadoProbeDirectory"] = fm.currentDirectoryPath
    }
    info["CFBundleIdentifier"] = bundleID
    info["CFBundleVersion"] = version
    info["CFBundleShortVersionString"] = "1.0.\(version)"
    info["SUEnableAutomaticChecks"] = false
    info["SUDefaultsDomain"] = bundleID
    info["SUFeedURL"] = feed
    info["SUPublicEDKey"] = key.publicKey.rawRepresentation.base64EncodedString()
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: plist)
    try run("/usr/bin/codesign", "--force", "--sign", "-", bundle)
  }
  try run("/usr/bin/ditto", "-c", "-k", "--keepParent", "new/Lumado.app", "Lumado.zip")
  let archive = try Data(contentsOf: URL(fileURLWithPath: "Lumado.zip"))
  let signature = try key.signature(for: archive).base64EncodedString()
  let xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Lumado QA</title>
        <sparkle:bundleIdentifier>\(bundleID)</sparkle:bundleIdentifier>
        <item>
          <title>Lumado 1.0.2</title>
          <sparkle:version>2</sparkle:version>
          <sparkle:shortVersionString>1.0.2</sparkle:shortVersionString>
          <enclosure url="\(base)/Lumado.zip" length="\(archive.count)" type="application/zip"
                     sparkle:edSignature="\(signature)" />
        </item>
      </channel>
    </rss>

    """
  func signedFeed(_ content: String) throws -> Data {
    let signature = try key.signature(for: Data(content.utf8)).base64EncodedString()
    let footer =
      "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(content.utf8.count)\n-->"
    return Data((content + footer).utf8)
  }
  try Data(xml.utf8).write(to: URL(fileURLWithPath: "appcast.xml"))
  let other = xml.replacingOccurrences(of: bundleID, with: "app.lumado.other")
  try signedFeed(other).write(to: URL(fileURLWithPath: "other.xml"))
  try signedFeed(xml).write(to: URL(fileURLWithPath: "signed.xml"))
}

final class Probe: NSObject, SPUUpdaterDelegate {
  private var activeUpdater: SPUUpdater?
  var feedVerified = false
  enum Phase { case unsigned, wrongBundle, outdated, current }
  var phase = Phase.unsigned

  func check(_ path: String) throws {
    guard let app = Bundle(path: path), app.bundleIdentifier == bundleID,
      app.object(forInfoDictionaryKey: "SUFeedURL") as? String == feed,
      app.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        == (phase == .current ? "2" : "1")
    else { fail("incorrect bundle at \(path)") }
    let driver = SPUStandardUserDriver(hostBundle: app, delegate: nil)
    let updater = SPUUpdater(
      hostBundle: app, applicationBundle: app, userDriver: driver, delegate: self)
    activeUpdater = updater
    try updater.start()
    updater.checkForUpdateInformation()
  }

  func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
    feedVerified = appcast.signingValidationStatus == .succeeded
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    guard phase == .outdated, feedVerified, item.signingValidationStatus == .succeeded,
      item.versionString == "2", let url = item.fileURL, url.absoluteString == "\(base)/Lumado.zip",
      let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any],
      let encoded = enclosure["sparkle:edSignature"] as? String,
      let signature = Data(base64Encoded: encoded),
      let publicKey = updater.hostBundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
      let bytes = Data(base64Encoded: publicKey)
    else { fail("unexpected update or unsigned feed") }
    print("Sparkle verified the signed appcast and selected build 2 for build 1.")
    // The information-only check avoids starting Sparkle’s installer and progress app.
    // Verify the archive independently using the metadata Sparkle gave us.
    Task { @MainActor in
      do {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url,
          data.count == item.contentLength, key.isValidSignature(signature, for: data)
        else { fail("ZIP did not match the signed appcast") }
        try data.write(to: URL(fileURLWithPath: "received.zip"))
        try run("/usr/bin/ditto", "-x", "-k", "received.zip", "received")
        try run("/usr/bin/codesign", "--verify", "--deep", "--strict", "received/Lumado.app")
        print("CryptoKit verified the \(data.count)-byte ZIP. Extracted app passed codesign.")
        phase = .current
        feedVerified = false
        try check("received/Lumado.app")
      } catch { fail(String(describing: error)) }
    }
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
    let reason = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
    guard phase == .current, feedVerified,
      reason?.int32Value == SPUNoUpdateFoundReason.onLatestVersion.rawValue
    else { fail(String(describing: error)) }
    print("Sparkle verified the appcast again and reported build 2 is current.")
    exit(0)
  }

  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    guard let error = error as NSError? else { return }
    guard error.domain == SUSparkleErrorDomain,
      error.code == SUError.appcastParseError.rawValue,
      let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError,
      cause.domain == SUSparkleErrorDomain
    else { fail(String(describing: error)) }
    let next: String
    switch phase {
    case .unsigned where cause.code == SUError.validationError.rawValue:
      print("Sparkle rejected the unsigned appcast.")
      next = "other.xml"
      phase = .wrongBundle
    case .wrongBundle
    where cause.code == SUError.appcastParseError.rawValue
      && cause.localizedDescription.contains("SURequireFeedBundleIdentifier"):
      print("Sparkle rejected the signed appcast for a different bundle.")
      next = "signed.xml"
      phase = .outdated
    default:
      fail(String(describing: error))
    }
    do {
      try Data(contentsOf: URL(fileURLWithPath: next))
        .write(to: URL(fileURLWithPath: "appcast.xml"), options: .atomic)
      updater.checkForUpdateInformation()
    } catch { fail(String(describing: error)) }
  }
}

let probe = Probe()
do {
  try prepare()
  try probe.check("old/Lumado.app")
  RunLoop.main.run()
  fail("run loop exited unexpectedly")
} catch { fail(String(describing: error)) }
