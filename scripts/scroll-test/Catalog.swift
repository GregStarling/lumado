// Only added to a disposable package by check-scroll-routing.sh. Compile the
// actual Screenshot code against a small in-memory display, never a live feed.
import AppKit

extension Screenshot {
  struct Application {
    let processID: pid_t
    let bundleIdentifier: String
    var applicationName: String? { bundleIdentifier }
  }
  struct Window {
    // Synthetic captures must never drive a real application.
    let windowID: CGWindowID = 0
    let isOnScreen = false
    let owningApplication: Application?
    let generation: Int
    let windowLayer: Int
    let frame: CGRect
    var title: String? { nil }
  }
  struct SCDisplay {
    let displayID: CGDirectDisplayID
    let frame: CGRect
  }
  struct SCShareableContent {
    @MainActor static var generation = 0
    @MainActor static var testDisplays: [SCDisplay]?
    let displays: [SCDisplay]
    let applications: [Application]
    let windows: [Window]

    @MainActor static func excludingDesktopWindows(
      _ exclude: Bool, onScreenWindowsOnly: Bool
    ) async throws -> Self {
      generation += 1
      let host = Application(processID: getpid(), bundleIdentifier: "fixture")
      let helper = Application(processID: -1, bundleIdentifier: "com.openai.sky.dive")
      let browser = Application(processID: -2, bundleIdentifier: "fixture.browser")
      let displays = testDisplays ?? NSScreen.screens.map {
        SCDisplay(displayID: $0.lumadoID, frame: CGRect(origin: .zero, size: $0.frame.size))
      }
      let arrow = CGRect(x: 24, y: 20, width: 28, height: 40)
      let bounds = displays.reduce(CGRect.null) { $0.union($1.frame) }
      // Both helpers are hidden during the catalog read. The ring becomes
      // visible during the sample. A page-owned layer must remain visible.
      let hidden = [
        Window(owningApplication: helper, generation: generation, windowLayer: 105, frame: arrow),
        Window(owningApplication: helper, generation: generation, windowLayer: 106, frame: bounds),
      ]
      let page = Window(owningApplication: browser, generation: generation, windowLayer: 106, frame: bounds)
      return Self(displays: displays, applications: [host, helper, browser],
                  windows: onScreenWindowsOnly ? [page] : [page] + hidden)
    }
  }
  struct SCContentFilter {
    let pointPixelScale: Float = 1
    let excluded: [Window]
    let hostExcluded: Bool
    let selected: CGDirectDisplayID?
    init(display: SCDisplay, excludingApplications: [Application], exceptingWindows: [Window]) {
      selected = display.displayID
      excluded = exceptingWindows
      hostExcluded = excludingApplications.map(\.processID) == [getpid()]
    }
    init(desktopIndependentWindow: Window) { selected = nil; excluded = []; hostExcluded = false }
  }
  final class SCStreamConfiguration {
    var showsCursor = true
    var width = 0
    var height = 0
  }
  @MainActor enum SCScreenshotManager {
    static var reads: [Bool] = []
    static var selected: [CGDirectDisplayID] = []
    static var generations: [Int] = []
    static func captureImage(
      contentFilter f: SCContentFilter, configuration c: SCStreamConfiguration
    ) async throws -> CGImage {
      let valid = !c.showsCursor && f.hostExcluded
        && f.excluded.map(\.windowLayer).sorted() == [105, 106]
        && f.excluded.allSatisfy { $0.owningApplication?.processID == -1 }
      if let id = f.selected { selected.append(id) }
      reads.append(valid)
      generations.append(f.excluded.first?.generation ?? 0)
      guard let ctx = CGContext(data: nil, width: 320, height: 320, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Problem("Test image") }
      ctx.setFillColor(CGColor(gray: 1, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
      ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
      ctx.setLineWidth(4)
      ctx.strokeEllipse(in: CGRect(x: 60, y: 145, width: 30, height: 30))
      if !valid { ctx.strokeEllipse(in: CGRect(x: 160, y: 145, width: 30, height: 30)) }
      return ctx.makeImage()!
    }
  }
}
