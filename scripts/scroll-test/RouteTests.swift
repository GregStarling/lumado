import AppKit
import XCTest
@testable import Glint

final class RouteTests: XCTestCase {
  @MainActor func testHiddenRingAtSelectionTimerAndFinish() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let studio = try Studio(at: dir)
    let capture = Screenshot(studio, preflight: { true }, request: { false })
    defer {
      capture.dismiss()
      capture.scrolling?.finish(false)
      studio.indexingJobs.values.forEach { $0.cancel() }
      try? FileManager.default.removeItem(at: dir)
    }
    typealias Recorder = Screenshot.SCScreenshotManager
    Recorder.reads = []
    Recorder.generations = []
    capture.take(.area(nil, nil), mode: .scroll)
    for _ in 0..<100 where capture.busy { try await Task.sleep(for: .milliseconds(10)) }
    let picker = try XCTUnwrap(capture.overlays.first?.contentView as? RegionPicker)
    XCTAssertTrue(picker.scrollMode)
    let start = Recorder.reads.count
    _ = try XCTUnwrap(Recorder.reads.first)
    XCTAssertTrue(Recorder.reads.allSatisfy { $0 }, "First display read leaked a helper")
    picker.finish?(CGRect(x: 0, y: 0, width: 1, height: 1))
    let session = try XCTUnwrap(capture.scrolling)
    for _ in 0..<100 where Recorder.reads.count == start {
      try await Task.sleep(for: .milliseconds(20))
    }
    let timed = Recorder.reads.count
    XCTAssertGreaterThan(timed, start)
    XCTAssertTrue(Recorder.reads.dropFirst(start).allSatisfy { $0 }, "Timed read leaked a helper")
    session.requestFinish()
    for _ in 0..<100 where capture.scrolling != nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(capture.scrolling)
    XCTAssertGreaterThan(Recorder.reads.count, timed)
    XCTAssertTrue(Recorder.reads.dropFirst(timed).allSatisfy { $0 }, "Final read leaked a helper")
    let generations = Recorder.generations.dropFirst(start - 1)
    for (prior, next) in zip(generations, generations.dropFirst()) {
      XCTAssertGreaterThan(next, prior, "A sample reused the previous pointer IDs")
    }
    XCTAssertEqual(studio.items.count, 1)
    let file = studio.library.original(try XCTUnwrap(studio.current))
    let image = try Raster.load(file)
    let pixels = NSBitmapImageRep(cgImage: image)
    func red(_ x: Int) throws -> CGFloat {
      let color = try XCTUnwrap(pixels.colorAt(x: x, y: 160)?.usingColorSpace(.sRGB))
      return color.redComponent
    }
    XCTAssertLessThan(try red(60), 0.1, "Page artwork should remain")
    XCTAssertGreaterThan(try red(160), 0.99, "Pointer layer should be absent")
  }
}
