// Run in a disposable copy of the Mac release with only the fictional pages from samples.mjs.
import SwiftUI
import XCTest
@testable import Lumado

final class Samples: XCTestCase {
  @MainActor func testWebsiteExamples() async throws {
    let root = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["SAMPLE_ROOT"]))
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let studio = try Studio(at: root.appendingPathComponent(UUID().uuidString))
    let size = CGSize(width: 1120, height: 650)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    let view = NSHostingView(rootView: Workspace(s: studio, window: window))
    window.contentView = view

    func snap(_ name: String, _ title: String, _ tool: Tool, _ coords: [Double],
              prior: Capture? = nil) async throws {
      let image = try Raster.load(root.appendingPathComponent("inputs/\(name).png"))
      studio.add(image, title: title, region: Region(display: 1, rect: unitSquare),
                 prior: prior, showPreview: false)
      studio.tool = tool
      studio.toolbarWidth = 16
      if !coords.isEmpty {
        let points = stride(from: 0, to: coords.count, by: 2).map {
          CGPoint(x: coords[$0] / 820, y: 1 - coords[$0+1] / 444)
        }
        let mark = Mark(kind: tool, points: points, rgb: studio.strokeColor, width: 16)
        studio.edit(Artwork(marks: [mark]))
      }
      for _ in 0..<100 where studio.indexing {
        try await Task.sleep(for: .milliseconds(100))
      }
      XCTAssertNil(studio.failure)
      XCTAssertFalse(studio.indexing)
      try export(name)
    }

    func export(_ name: String) throws {
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      try png.write(to: root.appendingPathComponent("export/\(name).png"))
    }

    try await snap("trail", "Trail map", .arrow, [535, 231, 342, 282])
    try await snap("chart", "Weekly bookings", .ellipse, [351, 244, 464, 416])
    try await snap("booking", "Booking summary", .ellipse, [411, 306, 794, 435])
    let before = try XCTUnwrap(studio.current)
    try await snap("fixed", "Booking summary", .select, [], prior: before)
    studio.comparing = true
    try await Task.sleep(for: .milliseconds(400))
    try export("compare")
    let after = try XCTUnwrap(studio.current)
    let pair = try XCTUnwrap(studio.delivery(after, comparing: before).image)
    try Raster.encode(pair).write(to: root.appendingPathComponent("export/comparison.png"))
    studio.comparing = false
    try await snap("meet", "Lakeside meeting point", .ellipse, [63, 292, 209, 422])
    try await snap("receipt", "Travel receipt", .redact, [537, 220, 779, 283])
  }
}
