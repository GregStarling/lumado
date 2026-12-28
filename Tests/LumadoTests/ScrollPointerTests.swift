import AppKit
import XCTest

@testable import Lumado

final class ScrollPointerTests: XCTestCase {
  private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
  private let arrow = CGRect(x: 705, y: 700, width: 28, height: 40)
  private let helper = "com.openai.sky.dive"

  func testExcludeBothObservedPointerLayersOnlyWhileScrolling() {
    for mode in [Screenshot.SelectionMode.scroll, .region, .screenshot, .annotate] {
      for (level, bounds) in [(105, arrow), (106, display)] {
        XCTAssertEqual(
          mode.excludesPointer(owner: helper, layer: level, frame: bounds, display: display),
          mode == .scroll)
      }
    }
  }

  func testKeepPageWindowsAndOtherOverlays() {
    let mode = Screenshot.SelectionMode.scroll
    for owner: String? in [nil, "", "com.google.Chrome", "com.openai.sky.dive.other", "app.lumado.desktop"] {
      XCTAssertFalse(mode.excludesPointer(owner: owner, layer: 105, frame: arrow, display: display))
      XCTAssertFalse(mode.excludesPointer(owner: owner, layer: 106, frame: display, display: display))
    }
    for (level, bounds) in [
      (0, display), (102, display), (104, arrow), (105, display), (106, arrow),
      (105, arrow.offsetBy(dx: 2000, dy: 0)), (106, display.offsetBy(dx: 100, dy: 0)),
    ] {
      XCTAssertFalse(
        mode.excludesPointer(owner: helper, layer: level, frame: bounds, display: display))
    }
  }

  func testSecondaryDisplayAndMovingPointer() {
    let mode = Screenshot.SelectionMode.scroll
    let second = display.offsetBy(dx: -display.width, dy: -120)
    let crossing = arrow.offsetBy(dx: -arrow.midX, dy: 0)
    XCTAssertTrue(mode.excludesPointer(owner: helper, layer: 105, frame: crossing, display: second))
    XCTAssertTrue(mode.excludesPointer(owner: helper, layer: 106, frame: second, display: second))
    XCTAssertFalse(mode.excludesPointer(owner: helper, layer: 106, frame: display, display: second))
  }
}
