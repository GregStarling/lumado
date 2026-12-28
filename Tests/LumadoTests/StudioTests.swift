import AppKit
import XCTest

@testable import Lumado

final class StudioTests: XCTestCase {
  func pixels(_ image: CGImage) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: ctx.data!, count: image.height * image.width * 4)
  }
  func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }
  @MainActor func testMissingFilesPreserveClipboardAndBlockShareUntilRestored() throws {
    let studio = try Studio(at: folder())
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for suffix in ["mp4", "txt"] {
      let file = try folder().appendingPathComponent("sample." + suffix)
      let bytes = Data("synthetic".utf8)
      try bytes.write(to: file)
      studio.ingest(file)
      let item = try XCTUnwrap(studio.current)
      let original = studio.library.original(item)
      studio.copy(item, pasteboard: board)
      XCTAssertEqual(studio.notice, "Copied to clipboard")
      try FileManager.default.removeItem(at: original)
      board.clearContents()
      board.setString("Keep this", forType: .string)
      studio.failure = nil
      studio.copy(item, pasteboard: board)
      XCTAssertEqual(board.string(forType: .string), "Keep this")
      XCTAssertTrue(studio.notice.isEmpty)
      XCTAssertNotNil(studio.failure)
      XCTAssertThrowsError(try studio.exported(item))
      var shared = [URL]()
      studio.onShare = { url, _ in shared.append(url) }
      studio.failure = nil
      studio.share(item)
      XCTAssertNotNil(studio.failure)
      XCTAssertTrue(shared.isEmpty)
      try bytes.write(to: original)
      studio.failure = nil
      studio.copy(item, pasteboard: board)
      XCTAssertEqual(board.string(forType: .fileURL), original.absoluteString)
      studio.share(item)
      XCTAssertEqual(shared, [original])
      XCTAssertNil(studio.failure)
    }
  }
  func testVersionFlowAndOCR() async throws {
    let dir = try folder()
    let s = try await Studio(at: dir)
    let region = Region(display: 123, rect: unitSquare)
    try await MainActor.run {
      XCTAssertTrue(s.items.isEmpty)
      s.add(Fixture.card(palette: 1), title: "Page", region: region, showPreview: false)
      let prior = try XCTUnwrap(s.current)
      s.add(Fixture.card(), region: region, prior: prior, showPreview: false)
      XCTAssertEqual(s.previous?.id, prior.id)
      XCTAssertEqual(s.current?.version, 2)
    }
    let jobs = await s.indexingJobs
    for job in jobs.values { await job.value }
    try await MainActor.run {
      let copy = try Studio(at: dir)
      XCTAssertEqual(copy.items.count, 2)
      XCTAssertEqual(copy.items.filter { $0.matches("QUIET HOURS") }.count, 1)
      XCTAssertEqual(copy.previous?.version, 1)
      XCTAssertEqual(copy.previous?.region, region)
      copy.rename("After")
      XCTAssertEqual(copy.current?.title, "After")
      copy.remove()
      XCTAssertNil(copy.previous)
      XCTAssertEqual(copy.current?.version, 1)
      XCTAssertEqual(try Studio(at: dir).items.count, 1)
    }
  }
  func testRedactionPersistsOnCopySaveAndShare() async throws {
    let dir = try folder()
    try await MainActor.run {
      let s = try Studio(at: dir)
      let original = Fixture.card()
      s.add(original, showPreview: false)
      let mark = Mark(kind: .redact, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)])
      s.edit(Artwork(marks: [mark]))
      let redacted = try XCTUnwrap(s.preview)
      let center = try XCTUnwrap(
        redacted.cropping(to: CGRect(x: 500, y: 250, width: 300, height: 200)))
      let rep = NSBitmapImageRep(cgImage: center)
      for x in stride(from: 0, to: 300, by: 8) {
        for y in stride(from: 0, to: 200, by: 8) {
          let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
          XCTAssertEqual(
            color.redComponent + color.blueComponent + color.greenComponent, 0, accuracy: 0.01)
          XCTAssertEqual(color.alphaComponent, 1)
        }
      }
      let expected = try Raster.encode(redacted)
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      s.copy(try XCTUnwrap(s.current), pasteboard: board)
      XCTAssertEqual(board.data(forType: .png), expected)
      for type in try XCTUnwrap(board.types) {
        let bytes = try XCTUnwrap(board.data(forType: type))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: bytes)?.cgImage)
        XCTAssertEqual(pixels(rep), pixels(redacted), "Pasteboard representation " + type.rawValue)
      }
      var sent: Data?
      s.onShare = { file, _ in sent = try? Data(contentsOf: file) }
      s.share(try XCTUnwrap(s.current))
      XCTAssertEqual(sent, expected)
      s.undo()
      XCTAssertEqual(s.current?.art.marks.count, 0)
      s.redo()
      XCTAssertEqual(s.current?.art.marks.count, 1)
      let reopened = try Studio(at: dir)
      XCTAssertEqual(try Raster.encode(XCTUnwrap(reopened.preview)), expected)
      XCTAssertNotEqual(try Data(contentsOf: s.library.original(XCTUnwrap(s.current))), expected)
      for task in s.indexingJobs.values { task.cancel() }
    }
  }
  func testCropAndObscure() throws {
    let source = Fixture.card()
    let box = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.5)
    let cut = try Artwork(crop: box).render(source)
    XCTAssertEqual(cut.width, 720)
    XCTAssertEqual(cut.height, 360)
    let region = Region(display: 1, rect: box)
    XCTAssertEqual(try Raster.encode(region.crop(source)), try Raster.encode(cut))
    let jpeg = try Raster.encode(cut, jpeg: 0.8)
    XCTAssertEqual(Array(jpeg.prefix(2)), [255, 216])
    for tool in [Tool.blur, .pixelate] {
      let mark = Mark(kind: tool, points: [CGPoint(x: 0.05, y: 0.1), CGPoint(x: 0.95, y: 0.8)])
      let image = try Artwork(marks: [mark]).render(source)
      let inside = CGRect(x: 440, y: 300, width: 460, height: 95)
      let outside = CGRect(x: 200, y: 0, width: 600, height: 80)
      XCTAssertNotEqual(pixels(image.cropping(to: inside)!), pixels(source.cropping(to: inside)!))
      XCTAssertEqual(pixels(image.cropping(to: outside)!), pixels(source.cropping(to: outside)!))
    }
  }
  func testToolRenderingAndPerformance() throws {
    let source = Fixture.card(width: 3840, height: 2160)
    var art = Artwork()
    for k in Tool.allCases where ![Tool.select, .crop, .blur, .pixelate].contains(k) {
      let mark = Mark(
        kind: k, points: [.init(x: 0.2, y: 0.25), .init(x: 0.75, y: 0.75)],
        label: k == .step ? "1" : "修正 ✓")
      XCTAssertGreaterThan(mark.bounds(CGRect(x: 0, y: 0, width: 1000, height: 500)).width, 0)
      art.marks.append(mark)
    }
    var edit = [Double]()
    var encode = [Double]()
    for _ in 0..<6 {
      let started = Date()
      let result = try art.render(source)
      let t = Date()
      let data = try Raster.encode(result)
      edit.append(t.timeIntervalSince(started) * 1000)
      encode.append(Date().timeIntervalSince(t) * 1000)
      XCTAssertFalse(data.isEmpty)
    }
    print(
      "4K \(art.marks.count) marks median of five warm runs, ms:", edit.dropFirst().sorted()[2], "PNG:",
      encode.dropFirst().sorted()[2])
  }
  @MainActor func testRenderingEveryToolAndExporting() async throws {
    let image = Fixture.card()
    let base = pixels(image)
    for tool in Tool.allCases where tool != .select && tool != .crop {
      let art = Artwork(marks: [
        Mark(
          kind: tool, points: [CGPoint(x: 0.12, y: 0.32), CGPoint(x: 0.83, y: 0.74)],
          label: tool == .text ? "試験 ✓" : "1")
      ])
      let data = try Raster.encode(art.render(image))
      let decoded = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage)
      XCTAssertEqual(decoded.width, image.width)
      XCTAssertEqual(decoded.height, image.height)
      XCTAssertNotEqual(pixels(decoded), base, "Empty tool output for \(tool)")
    }
  }
  @MainActor func testImportAndPreviewLatency() async throws {
    let dir = try folder()
    let s = try Studio(at: dir)
    var previews = [Double]()
    var start = Date()
    s.onPreview = { _ in previews.append(Date().timeIntervalSince(start) * 1000) }
    let base = Fixture.card(width: 2560, height: 1440)
    let png = dir.appendingPathComponent("Mock.png")
    try Raster.encode(base).write(to: png)
    s.ingest(png)
    XCTAssertEqual(s.current?.title, "Mock")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(try Raster.encode(base), forType: .png)
    s.paste(board)
    XCTAssertEqual(s.current?.title, "Pasted image")
    for _ in 0..<6 {
      start = Date()
      s.add(base)
    }
    XCTAssertEqual(previews.count, 6)
    print(
      "1440p from synthetic frame to preview callback including PNG+database+thumbnail (warm median ms)",
      previews.dropFirst().sorted()[2])
    for task in s.indexingJobs.values { task.cancel() }
  }
}
