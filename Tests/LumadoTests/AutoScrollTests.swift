import AppKit
import XCTest

@testable import Lumado

extension ScrollTests {
  func testScrollTargetUsesDisplayPointsAndTopLeftQuartzCoordinates() throws {
    let target = ScrollTarget(
      selection: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.4),
      screen: CGRect(x: -1200, y: 320, width: 1200, height: 1000),
      display: CGRect(x: -1200, y: -420, width: 1200, height: 1000))
    XCTAssertEqual(target.center, CGPoint(x: -900, y: 1020))
    let event = try XCTUnwrap(target.wheel())
    XCTAssertEqual(event.type, .scrollWheel)
    XCTAssertEqual(event.location.x, -900, accuracy: 0.01)
    XCTAssertEqual(event.location.y, -120, accuracy: 0.01)
    XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -160)
    XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0)
    XCTAssertTrue(event.flags.isEmpty)
  }

  @MainActor func testAutoScrollWaitsForMovementAndFinishesAtBottomOnce() throws {
    let source = page()
    var results = [CGImage?]()
    var steps = 0
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0) }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { true },
        advance: {
          steps += 1
          return true
        }))
    // A slow draw must not trigger a second step or an early finish.
    for top in [0, 0, 0, 160, 320, 480, 640, 640, 800, 960, 1120, 1200, 1200, 1200] {
      XCTAssertTrue(session.accept(frame(source, top)))
    }
    XCTAssertEqual(steps, 9)
    XCTAssertTrue(results.isEmpty)
    XCTAssertFalse(session.accept(frame(source, 1200)))
    XCTAssertFalse(session.automatic)
    session.requestFinish()
    session.finish(false)
    XCTAssertFalse(session.accept(frame(source, 1200)))
    XCTAssertEqual(steps, 9)
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(try Raster.encode(XCTUnwrap(results.first ?? nil)), try Raster.encode(source))
  }

  @MainActor func testBlockedOrObscuredTargetDoesNotSaveOrKeepScrolling() throws {
    let source = page()
    var steps = 0
    var onTarget = true
    var results = [Int?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0?.height) }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { onTarget },
        advance: {
          steps += 1
          return true
        }))
    for _ in 0..<5 { session.accept(frame(source, 0)) }
    XCTAssertFalse(session.automatic)
    XCTAssertEqual(steps, 1)
    XCTAssertTrue(results.isEmpty)
    session.toggleAutomatic()
    session.accept(frame(source, 0))
    onTarget = false
    session.accept(frame(source, 160))
    XCTAssertEqual(steps, 2)
    XCTAssertFalse(session.automatic)
    onTarget = true
    session.toggleAutomatic()
    session.accept(frame(source, 160))
    session.accept(frame(source, 990))
    XCTAssertFalse(session.automatic)
    XCTAssertTrue(session.warning)
    session.toggleAutomatic()
    XCTAssertFalse(session.automatic)
    XCTAssertEqual(steps, 3)
    XCTAssertTrue(results.isEmpty)
    session.requestFinish()
    XCTAssertEqual(results, [560])
  }

  @MainActor func testPermissionPauseAndManualRecovery() throws {
    let source = page()
    var granted = false
    var requests = 0
    var steps = 0
    var results = [Int?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0?.height) }
    session.configure(
      ScrollDriver(
        allowed: { granted }, requestAccess: { requests += 1 }, onTarget: { true },
        advance: {
          steps += 1
          return true
        }))
    session.accept(frame(source, 120))
    XCTAssertEqual(requests, 0)
    XCTAssertFalse(session.automatic)
    session.toggleAutomatic()
    XCTAssertEqual(requests, 1)
    XCTAssertEqual(steps, 0)
    granted = true
    session.toggleAutomatic()
    session.accept(frame(source, 120))
    XCTAssertTrue(session.automatic)
    session.toggleAutomatic()
    session.accept(frame(source, 280))
    XCTAssertEqual(steps, 1)
    session.toggleAutomatic()
    granted = false
    session.accept(frame(source, 280))
    XCTAssertFalse(session.automatic)
    XCTAssertEqual(steps, 1)
    XCTAssertEqual(requests, 1)
    session.accept(frame(source, 380))
    session.requestFinish()
    XCTAssertEqual(results, [780])
  }

  @MainActor func testHeldClickDefersWheelWithoutChangingPauseOrSignalingBottom() throws {
    let source = page()
    var busy = false
    var steps = 0
    let session = try ScrollSession(first: frame(source, 0)) { result in
      XCTAssertNil(result)
    }
    defer { session.finish(false) }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { true }, inputBusy: { busy },
        advance: {
          steps += 1
          return true
        }))
    session.accept(frame(source, 0))
    busy = true
    for _ in 0..<5 { session.accept(frame(source, 160)) }
    XCTAssertEqual(steps, 1)
    XCTAssertTrue(session.automatic)
    busy = false
    session.accept(frame(source, 160))
    XCTAssertEqual(steps, 2)
    session.toggleAutomatic()
    XCTAssertFalse(session.automatic)
  }

  @MainActor func testDoneDuringReadStopsWheelAndIncludesLastSection() async throws {
    let source = page()
    var steps = 0
    var reads = 0
    var results = [Int?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0?.height) }
    defer { session.finish(false) }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { true },
        advance: {
          steps += 1
          return true
        }))
    session.start {
      reads += 1
      if reads == 2 { session.requestFinish() }
      return self.frame(source, reads >= 3 ? 160 : 0)
    }
    for _ in 0..<100 where results.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertEqual(steps, 1)
    XCTAssertEqual(reads, 3)
    XCTAssertEqual(results, [560])
  }

  @MainActor func testSmoothDeltasLiveStripOverlayFrameAndCancelCallback() throws {
    let deltas = ScrollTarget.smoothDeltas(total: 160, chunks: 6)
    XCTAssertEqual(deltas.count, 6)
    XCTAssertEqual(deltas.reduce(0, +), 160)
    XCTAssertTrue(deltas.allSatisfy { $0 > 0 })
    XCTAssertEqual(ScrollTarget.smoothDeltas(total: 3, chunks: 6), [1, 1, 1])
    XCTAssertEqual(ScrollTarget.smoothDeltas(total: 0, chunks: 6), [])

    let overlay = ScrollSession.overlayFrame(
      selection: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4),
      screen: CGRect(x: 100, y: 50, width: 1000, height: 800), outset: 6)
    XCTAssertEqual(overlay, CGRect(x: 194, y: 204, width: 512, height: 332))

    let source = page()
    var cancellations = 0
    let session = try ScrollSession(first: frame(source, 0)) { _ in }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { true },
        advance: { true },
        cancel: { cancellations += 1 }))
    XCTAssertEqual(session.sectionCount, 1)
    let beforePulse = session.scrollPulse
    XCTAssertTrue(session.accept(frame(source, 160)))
    XCTAssertTrue(session.accept(frame(source, 320)))
    XCTAssertEqual(session.sectionCount, 3)
    XCTAssertGreaterThan(session.scrollPulse, beforePulse)
    // Live strip crops the bottom window rather than scaling the entire tall height.
    XCTAssertEqual(session.liveStrip.width, source.width)
    XCTAssertLessThan(session.liveStrip.height, session.preview.height)
    let expectedBottom = try XCTUnwrap(
      session.preview.cropping(
        to: CGRect(
          x: 0, y: session.preview.height - session.liveStrip.height,
          width: session.liveStrip.width, height: session.liveStrip.height)))
    XCTAssertEqual(try Raster.encode(session.liveStrip), try Raster.encode(expectedBottom))

    session.toggleAutomatic()
    XCTAssertEqual(cancellations, 1)
    session.finish(false)
    XCTAssertEqual(cancellations, 2)
  }

  @MainActor func testAccessibilityGrantAutoStartsAndActivatesTarget() async throws {
    let source = page()
    var granted = false
    var activations = 0
    var steps = 0
    var results = [Int?]()
    let session = try ScrollSession(first: frame(source, 0)) { results.append($0?.height) }
    defer { session.finish(false) }
    session.configure(
      ScrollDriver(
        allowed: { granted },
        onTarget: { true },
        advance: {
          steps += 1
          return true
        },
        activateTarget: { activations += 1 }))
    XCTAssertTrue(session.needsAccessibility)
    XCTAssertFalse(session.automatic)
    XCTAssertEqual(activations, 0)

    var readCount = 0
    session.start {
      readCount += 1
      if readCount == 1 { granted = true }
      return self.frame(source, min(320, steps * 160))
    }
    for _ in 0..<80 where steps < 2 { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertFalse(session.needsAccessibility)
    XCTAssertTrue(session.automatic)
    XCTAssertEqual(activations, 1)
    XCTAssertGreaterThanOrEqual(steps, 2)
    session.finish(false)
    XCTAssertEqual(results, [nil])
  }

  @MainActor func testFirstLiveActiveFrameRebaselinesInsteadOfAbortingAutoScroll() throws {
    let source = page()
    var steps = 0
    var results = [Int?]()
    // Simulate a stale pre-selection `first` snapshot that doesn't match the live
    // active window on tick #1 (before any wheel event has fired).
    let staleFirst = Fixture.card(width: source.width, height: 400)
    let session = try ScrollSession(first: staleFirst) { results.append($0?.height) }
    session.configure(
      ScrollDriver(
        allowed: { true }, onTarget: { true },
        advance: {
          steps += 1
          return true
        }))
    XCTAssertTrue(session.automatic)
    XCTAssertTrue(session.accept(frame(source, 0)))
    XCTAssertFalse(session.warning)
    XCTAssertTrue(session.automatic)
    XCTAssertEqual(steps, 1)
    XCTAssertTrue(session.accept(frame(source, 160)))
    XCTAssertEqual(session.sectionCount, 2)
    XCTAssertEqual(session.height, 560)
    session.requestFinish()
    XCTAssertEqual(results, [560])
  }
}
