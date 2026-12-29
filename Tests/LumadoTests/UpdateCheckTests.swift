import AppKit
import XCTest

@testable import Lumado

final class UpdateCheckTests: XCTestCase {
  private let release = """
    {
      "tag_name": "v1.10.0", "draft": false, "prerelease": false,
      "html_url": "https://example.org/untrusted",
      "assets": [
        {"name": "Lumado-1.10.0.dmg.sha256", "state": "uploaded", "size": 80},
        {"name": "Lumado-1.10.0.dmg", "state": "uploaded", "size": 5000}
      ]
    }
    """

  private func check(installed: String?, status: Int = 200, body: String? = nil) async -> MacUpdate {
    let config = ShareHTTPFixture.configuration([
      .init("GET", "https://api.github.com/repos/GregStarling/lumado/releases/latest",
            nil, status, body ?? release)
    ])
    let result = await MacUpdate.check(installed: installed, configuration: config)
    ShareHTTPFixture.verify()
    return result
  }

  func testManualCheckComparesVersionsNumericallyAndOnlyOffersTheMatchingRelease() async {
    let newer = await check(installed: "1.9.8")
    XCTAssertEqual(newer, .available(installed: "1.9.8", latest: "1.10.0"))
    XCTAssertEqual(newer.releasePage?.absoluteString,
                   "https://github.com/GregStarling/lumado/releases/tag/v1.10.0")
    let current = await check(installed: "1.10.0")
    XCTAssertEqual(current, .current("1.10.0"))
    XCTAssertNil(current.releasePage)
    let ahead = await check(installed: "1.10.1")
    XCTAssertEqual(ahead, .ahead(installed: "1.10.1", latest: "1.10.0"))
    XCTAssertNil(ahead.releasePage)
    let development = await check(installed: nil)
    XCTAssertEqual(development, .unversioned(latest: "1.10.0"))
  }

  func testIncompleteOrNonMacReleasesNeverReportCurrentOrOfferAnUpdate() async {
    for (find, replace) in [
      ("v1.10.0", "v1.10.0-beta"), ("v1.10.0", "v1.10/0"), ("v1.10.0", "windows-v1.10.0"),
      (#""draft": false"#, #""draft": true"#), (#""prerelease": false"#, #""prerelease": true"#),
      (#".dmg""#, #".exe""#), (#".dmg""#, #"-old.dmg""#), ("uploaded", "starter"), ("5000", "0"),
    ] {
      let body = release.replacingOccurrences(of: find, with: replace)
      let result = await check(installed: "1.9.0", body: body)
      XCTAssertEqual(result, .failed, body)
    }
  }

  func testOfflineRateLimitedAndMalformedResponsesHaveAManualFallback() async {
    for code in [0, 403, 429, 500] {
      let result = await check(installed: "1.10.0", status: code)
      XCTAssertEqual(result, .failed)
    }
    let invalid = await check(installed: "1.10.0", body: "<html>Unavailable</html>")
    XCTAssertEqual(invalid, .failed)
    XCTAssertEqual(invalid.releasePage?.absoluteString, "https://github.com/GregStarling/lumado/releases")
  }

  @MainActor func testLumadoMenuHasAnUpdateCommandWithoutASparkleFeed() async throws {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    let menu = delegate.mainMenu()
    let item = try XCTUnwrap(menu.items.first?.submenu?.item(withTitle: "Check for Updates…"))
    XCTAssertTrue(item.target === delegate)
    XCTAssertEqual(item.action, #selector(AppDelegate.checkForUpdates))
    XCTAssertTrue(item.isEnabled)
  }
}

#if canImport(Sparkle)
  import Sparkle

  extension UpdateCheckTests {
    @MainActor func testSingleUpdateChoiceApprovesOnlyOneRelaunch() async {
      _ = NSApplication.shared
      let driver = LumadoUpdateDriver(hostBundle: .main, delegate: nil)
      driver.canRelaunch = { true }
      var prompts = 0
      driver.present = { alert in
        prompts += 1
        XCTAssertEqual(alert.buttons.map(\.title), ["Update", "Not Now"])
        XCTAssertTrue(alert.informativeText.contains("reopen"))
        return .alertFirstButtonReturn
      }
      var choices = [SPUUserUpdateChoice]()
      driver.offer(version: "1.2.0") { choices.append($0) }
      driver.showReady { choices.append($0) }
      driver.showReady { choices.append($0) }
      XCTAssertEqual(prompts, 1)
      XCTAssertEqual(choices, [.install, .install, .skip])
    }

    @MainActor func testDeclineAndCanceledDownloadDoNotAuthorizeRelaunch() async {
      _ = NSApplication.shared
      let driver = LumadoUpdateDriver(hostBundle: .main, delegate: nil)
      driver.canRelaunch = { true }
      var choices = [SPUUserUpdateChoice]()
      driver.present = { _ in .alertSecondButtonReturn }
      driver.offer(version: "1.2.0") { choices.append($0) }
      driver.showReady { choices.append($0) }
      driver.present = { _ in .alertFirstButtonReturn }
      driver.offer(version: "1.2.0") { choices.append($0) }
      driver.dismissUpdateInstallation()
      driver.showReady { choices.append($0) }
      XCTAssertEqual(choices, [.dismiss, .skip, .install, .skip])
    }

    @MainActor func testRecordingCanBlockEitherTheOfferOrTheRelaunch() async {
      _ = NSApplication.shared
      let driver = LumadoUpdateDriver(hostBundle: .main, delegate: nil)
      var available = false
      driver.canRelaunch = { available }
      var messages = [String]()
      driver.present = { alert in
        messages.append(alert.messageText)
        return .alertFirstButtonReturn
      }
      var choices = [SPUUserUpdateChoice]()
      driver.offer(version: "1.2.0") { choices.append($0) }
      available = true
      driver.offer(version: "1.2.0") { choices.append($0) }
      available = false
      driver.showReady { choices.append($0) }
      XCTAssertEqual(choices, [.dismiss, .install, .skip])
      XCTAssertEqual(messages.count, 3)
      XCTAssertEqual(messages.first, messages.last)
    }
  }
#endif
