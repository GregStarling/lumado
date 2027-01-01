import CryptoKit
import Foundation
import XCTest

@testable import Lumado

/// Thread-safe, concurrent-capable URLProtocol harness for testing multi-lane scheduling,
/// decoupled `awaitReady` polling, concurrent multipart uploads, cancellation, and resume.
private final class ConcurrentHTTPFixture: URLProtocol {
  typealias Handler = @Sendable (URLRequest, Data) -> Result<(Int, [String: String], Data), Error>

  private static let lock = NSLock()
  private static var handlers: [String: Handler] = [:]
  private static var cancelledURLs: [String: [String]] = [:]

  private var cancelled = false
  private let cancelLock = NSLock()
  private var workItem: DispatchWorkItem?

  static func configuration(id: String, handler: @escaping Handler) -> URLSessionConfiguration {
    lock.withLock {
      handlers[id] = handler
      cancelledURLs[id] = []
    }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ConcurrentHTTPFixture.self]
    config.httpAdditionalHeaders = ["X-Lumado-Fixture-ID": id]
    config.httpMaximumConnectionsPerHost = 16
    return config
  }

  static func remove(id: String) {
    lock.withLock {
      handlers.removeValue(forKey: id)
      cancelledURLs.removeValue(forKey: id)
    }
  }

  static func cancelledPaths(for id: String) -> [String] {
    lock.withLock { cancelledURLs[id] ?? [] }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private static func readBody(from request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while stream.hasBytesAvailable {
      let n = stream.read(&buffer, maxLength: buffer.count)
      if n > 0 {
        data.append(buffer, count: n)
      } else {
        break
      }
    }
    return data
  }

  override func startLoading() {
    let fixtureID = request.value(forHTTPHeaderField: "X-Lumado-Fixture-ID") ?? ""
    let handler = Self.lock.withLock { Self.handlers[fixtureID] }
    let req = request
    guard let handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let body = Self.readBody(from: req)
      let result = handler(req, body)
      let isCancelled = self.cancelLock.withLock { self.cancelled }
      if isCancelled { return }
      switch result {
      case .success(let (status, headers, data)):
        let response = HTTPURLResponse(
          url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: data)
        self.client?.urlProtocolDidFinishLoading(self)
      case .failure(let error):
        self.client?.urlProtocol(self, didFailWithError: error)
      }
    }
    cancelLock.withLock { workItem = item }
    DispatchQueue.global(qos: .userInitiated).async(execute: item)
  }

  override func stopLoading() {
    let fixtureID = request.value(forHTTPHeaderField: "X-Lumado-Fixture-ID") ?? ""
    let path = request.url?.absoluteString ?? ""
    cancelLock.withLock {
      cancelled = true
      workItem?.cancel()
    }
    Self.lock.withLock {
      Self.cancelledURLs[fixtureID, default: []].append(path)
    }
  }
}

/// Thread-safe state box for test synchronization without Swift concurrency warnings.
private final class LockedState<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value
  init(_ value: Value) { self.value = value }
  func withLock<R>(_ body: (inout Value) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

final class ShareConcurrencyTests: XCTestCase {
  private let credentials = ShareCredentials(
    identifier: "AKIAFIXTURE", secret: "fixture-secret-key")
  private let host = "https://lumado.example.com"
  private let storage = "https://storage.example.com"
  private let cdn = "https://media.example.com"

  private func serverSettings() -> ShareSettings {
    var s = ShareSettings()
    s.destination = .server
    s.server = host
    s.isPrivate = false
    return s
  }

  private func s3Settings() -> ShareSettings {
    var s = ShareSettings()
    s.destination = .s3
    s.endpoint = storage
    s.bucket = "lumado-testing"
    s.publicBase = cdn
    return s
  }

  private func tempFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lumado-concurrency-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  private func makePatternFile(at url: URL, size: Int) throws -> Data {
    var data = Data(count: size)
    data.withUnsafeMutableBytes { raw in
      let ptr = raw.bindMemory(to: UInt8.self)
      for i in 0..<size { ptr[i] = UInt8((i &* 73 &+ 19) & 0xff) }
    }
    try data.write(to: url)
    return data
  }

  private func waitUntil(
    timeout: TimeInterval = 10,
    condition: @MainActor () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for condition")
  }

  // MARK: - 1. Multi-lane scheduling: fast screenshots bypass a blocked large video

  @MainActor
  func testFastLaneScreenshotsBypassBlockedLargeVideo() async throws {
    let dir = try tempFolder()
    let settings = serverSettings()
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    let videoFile = dir.appendingPathComponent("video.mp4")
    _ = try makePatternFile(at: videoFile, size: ShareTransfer.threshold)
    let shotFile = dir.appendingPathComponent("shot.png")
    try Data(repeating: 42, count: 1024).write(to: shotFile)

    let queue = try ShareQueue(directory: dir)
    let t0 = Date(timeIntervalSinceNow: -10)
    var video = ShareJob(
      captureID: "video", file: videoFile, title: "Big Video", settings: settings, groupID: "video")
    video.nextAttempt = t0
    try queue.stage(video, source: videoFile)

    for i in 1...6 {
      var shot = ShareJob(
        captureID: "shot-\(i)", file: shotFile, title: "Shot \(i)", settings: settings,
        groupID: "shot-\(i)")
      shot.nextAttempt = t0.addingTimeInterval(Double(i) * 0.001)
      try queue.stage(shot, source: shotFile)
    }

    let videoGate = DispatchSemaphore(value: 0)

    struct Metrics {
      var activeFast = 0
      var maxActiveFast = 0
      var activeLarge = 0
      var maxActiveLarge = 0
      var nextItem = 1
    }
    let metrics = LockedState(Metrics())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        metrics.withLock {
          $0.activeLarge += 1
          $0.maxActiveLarge = max($0.maxActiveLarge, $0.activeLarge)
        }
        let body =
          #"{"upload_id":"up-1","part_size":5242880,"parts":[{"part_number":1,"url":"/api/v1/uploads/up-1/parts/1"}]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT" && path == "/api/v1/uploads/up-1/parts/1" {
        _ = videoGate.wait(timeout: .now() + 10)
        return .success((200, ["ETag": "\"p1\""], Data()))
      }
      if req.httpMethod == "POST" && path == "/api/v1/uploads/up-1/complete" {
        metrics.withLock { $0.activeLarge -= 1 }
        let body =
          #"{"item":{"id":"vid-item","status":"ready","share_url":"\#(host)/vid-item"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "POST" && path == "/api/v1/items" {
        let itemNo = metrics.withLock { m -> Int in
          m.activeFast += 1
          m.maxActiveFast = max(m.maxActiveFast, m.activeFast)
          let n = m.nextItem
          m.nextItem += 1
          return n
        }
        Thread.sleep(forTimeInterval: 0.04)
        metrics.withLock { $0.activeFast -= 1 }
        let body =
          #"{"item":{"id":"shot-\#(itemNo)","status":"ready","share_url":"\#(host)/shot-\#(itemNo)"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    var sharedIDs: [String] = []
    let creds = credentials
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in creds },
      sessionConfiguration: { config }
    ) { captureID, _ in
      sharedIDs.append(captureID)
    }

    // Wait for all 6 screenshots to complete WHILE the large video is still blocked mid-upload!
    try await waitUntil(timeout: 5) {
      sharedIDs.filter { $0.hasPrefix("shot-") }.count == 6
    }
    XCTAssertFalse(
      sharedIDs.contains("video"),
      "All 6 screenshots should finish while the large video is still uploading")
    XCTAssertTrue(controller.isActive(video.id))

    // Release the large video gate and verify it finishes cleanly.
    videoGate.signal()
    try await waitUntil(timeout: 5) {
      sharedIDs.contains("video") && controller.activeIDs.isEmpty && controller.activeID == nil
    }

    let snapshot = metrics.withLock { $0 }
    XCTAssertEqual(snapshot.maxActiveLarge, 1)
    XCTAssertGreaterThanOrEqual(snapshot.maxActiveFast, 2)
    XCTAssertLessThanOrEqual(snapshot.maxActiveFast, SharingController.maxFastLaneUploads)
  }

  // MARK: - 2. Decoupled awaitReady polling releases large upload slot for next videos

  @MainActor
  func testMultiVideoAwaitReadyDecoupledFromLargeUploadSlot() async throws {
    let dir = try tempFolder()
    let settings = serverSettings()
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    let videoFile = dir.appendingPathComponent("vid.mp4")
    _ = try makePatternFile(at: videoFile, size: ShareTransfer.threshold)

    let queue = try ShareQueue(directory: dir)
    let t0 = Date(timeIntervalSinceNow: -10)
    var jobIDs: [UUID] = []
    for i in 1...3 {
      var job = ShareJob(
        captureID: "vid-\(i)", file: videoFile, title: "Video \(i)", settings: settings,
        groupID: "vid-\(i)")
      job.nextAttempt = t0.addingTimeInterval(Double(i) * 0.001)
      try queue.stage(job, source: videoFile)
      jobIDs.append(job.id)
    }

    struct ServerState {
      var activeByteUploads = 0
      var maxActiveByteUploads = 0
      var completedUploads = 0
      var transcodeReady = false
      var nextUpload = 1
    }
    let state = LockedState(ServerState())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        let upNo = state.withLock { s -> Int in
          s.activeByteUploads += 1
          s.maxActiveByteUploads = max(s.maxActiveByteUploads, s.activeByteUploads)
          let n = s.nextUpload
          s.nextUpload += 1
          return n
        }
        let body =
          #"{"upload_id":"u\#(upNo)","part_size":5242880,"parts":[{"part_number":1,"url":"/api/v1/uploads/u\#(upNo)/parts/1"}]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT" && path.contains("/parts/") {
        Thread.sleep(forTimeInterval: 0.03)
        return .success((200, ["ETag": "\"etag1\""], Data()))
      }
      if req.httpMethod == "POST" && path.hasSuffix("/complete") {
        let upID = path.split(separator: "/").dropLast().last.map(String.init) ?? "u"
        state.withLock {
          $0.activeByteUploads -= 1
          $0.completedUploads += 1
        }
        let itemID = "item_\(upID)"
        let body =
          #"{"item":{"id":"\#(itemID)","status":"processing","version_no":1,"current_version":0,"share_url":"\#(host)/\#(itemID)"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "GET" && path.hasPrefix("/api/v1/items/") {
        let itemID = String(path.dropFirst("/api/v1/items/".count))
        let ready = state.withLock { $0.transcodeReady }
        let body =
          #"{"id":"\#(itemID)","status":"\#(ready ? "ready" : "processing")","version_no":1,"current_version":\#(ready ? 1 : 0)}"#
        return .success((200, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    var sharedCount = 0
    let creds = credentials
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in creds },
      sessionConfiguration: { config }
    ) { _, _ in
      sharedCount += 1
    }

    // All 3 videos MUST finish uploading bytes & /complete while transcodeReady is STILL false!
    try await waitUntil(timeout: 5) {
      state.withLock { $0.completedUploads == 3 }
    }
    XCTAssertEqual(sharedCount, 0, "None should be shared while transcode is still processing")
    XCTAssertEqual(controller.activeIDs.count, 3, "All 3 videos should be active in readiness polling")
    for id in jobIDs {
      XCTAssertTrue(controller.isActive(id))
    }
    XCTAssertEqual(
      state.withLock { $0.maxActiveByteUploads }, 1,
      "Large upload lane must stay strictly bounded to 1 concurrent upload")

    // Flip transcode to ready -> all 3 should finish cleanly.
    state.withLock { $0.transcodeReady = true }
    try await waitUntil(timeout: 5) {
      sharedCount == 3 && controller.activeIDs.isEmpty && controller.activeID == nil
    }
  }

  // MARK: - 3. Same-groupID revision ordering (v1 large + v2 small)

  @MainActor
  func testSameGroupIDRevisionsStrictlyOrderedAcrossLanes() async throws {
    let dir = try tempFolder()
    let settings = serverSettings()
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    let largeFile = dir.appendingPathComponent("v1.mp4")
    _ = try makePatternFile(at: largeFile, size: ShareTransfer.threshold)
    let smallFile = dir.appendingPathComponent("v2.png")
    try Data(repeating: 9, count: 1024).write(to: smallFile)

    let queue = try ShareQueue(directory: dir)
    let t0 = Date(timeIntervalSinceNow: -10)

    var v1 = ShareJob(
      captureID: "cap-v1", file: largeFile, title: "v1 large", settings: settings,
      groupID: "same-group")
    v1.nextAttempt = t0
    try queue.stage(v1, source: largeFile)

    // Ensure v2 has strictly later creation timestamp (and later queue insertion).
    try await Task.sleep(for: .milliseconds(5))
    var v2 = ShareJob(
      captureID: "cap-v2", file: smallFile, title: "v2 small", settings: settings,
      groupID: "same-group")
    v2.nextAttempt = t0.addingTimeInterval(0.001)
    try queue.stage(v2, source: smallFile)

    struct OrderState {
      var v1Complete = false
      var v1Ready = false
      var v2StartedBeforeV1Ready = false
      var v1Released = false
    }
    let state = LockedState(OrderState())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        let body =
          #"{"upload_id":"u-v1","part_size":5242880,"parts":[{"part_number":1,"url":"/api/v1/uploads/u-v1/parts/1"}]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT" && path == "/api/v1/uploads/u-v1/parts/1" {
        Thread.sleep(forTimeInterval: 0.05)
        return .success((200, ["ETag": "\"e1\""], Data()))
      }
      if req.httpMethod == "POST" && path == "/api/v1/uploads/u-v1/complete" {
        state.withLock { $0.v1Complete = true }
        let body =
          #"{"item":{"id":"g-item","status":"processing","version_no":1,"current_version":0,"share_url":"\#(host)/g-item"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "GET" && path == "/api/v1/items/g-item" {
        let released = state.withLock { $0.v1Released }
        if released { state.withLock { $0.v1Ready = true } }
        let body =
          #"{"id":"g-item","status":"\#(released ? "ready" : "processing")","version_no":1,"current_version":\#(released ? 1 : 0)}"#
        return .success((200, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "POST" && path == "/api/v1/items" {
        state.withLock {
          if !$0.v1Ready { $0.v2StartedBeforeV1Ready = true }
        }
        let body =
          #"{"item":{"id":"g-item-v2","status":"ready","share_url":"\#(host)/g-item-v2"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    var sharedOrder: [String] = []
    let creds = credentials
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in creds },
      sessionConfiguration: { config }
    ) { captureID, _ in
      sharedOrder.append(captureID)
    }

    // Wait until v1 is in awaitReady processing state.
    try await waitUntil(timeout: 5) { state.withLock { $0.v1Complete } }
    // Give scheduler plenty of time to mistakenly launch v2 in the fast lane if ordering were broken.
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertFalse(
      state.withLock { $0.v2StartedBeforeV1Ready },
      "v2 small capture MUST wait while v1 of the same groupID is uploading or polling readiness")
    XCTAssertFalse(controller.isActive(v2.id))

    // Now let v1 finish processing -> v2 must run and complete after v1.
    state.withLock { $0.v1Released = true }
    try await waitUntil(timeout: 5) {
      sharedOrder.count == 2 && controller.activeIDs.isEmpty
    }
    XCTAssertEqual(sharedOrder, ["cap-v1", "cap-v2"])
    XCTAssertFalse(state.withLock { $0.v2StartedBeforeV1Ready })
  }

  // MARK: - 4. Direct S3 concurrent multipart bounded at 4, SigV4 verified, ordered XML

  func testDirectS3ConcurrentMultipartBoundedAtFourWithSigV4AndOrderedCompleteXML() async throws {
    let dir = try tempFolder()
    let file = dir.appendingPathComponent("clip.mp4")
    let partSize = 512 * 1024
    let partCount = 10
    let payload = try makePatternFile(at: file, size: partSize * partCount)

    var job = ShareJob(
      captureID: "s3-conc", file: file, title: "S3 Concurrent", settings: s3Settings())
    job.partSize = partSize

    struct S3State {
      var activeParts = 0
      var maxActiveParts = 0
      var uploadedParts: [Int: Data] = [:]
      var digestMismatch = false
      var completeXML = ""
    }
    let state = LockedState(S3State())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { req, body in
      let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let qMap = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
      if req.httpMethod == "POST" && qMap["uploads"] != nil {
        let xml = "<InitiateMultipartUploadResult><UploadId>up-s3</UploadId></InitiateMultipartUploadResult>"
        return .success((200, ["Content-Type": "application/xml"], Data(xml.utf8)))
      }
      if req.httpMethod == "PUT", let numStr = qMap["partNumber"], let num = Int(numStr) {
        let expectedHash = SHA256.hash(data: body).shareHex
        let headerHash = req.value(forHTTPHeaderField: "x-amz-content-sha256")
        state.withLock {
          $0.activeParts += 1
          $0.maxActiveParts = max($0.maxActiveParts, $0.activeParts)
          if headerHash != expectedHash { $0.digestMismatch = true }
          $0.uploadedParts[num] = body
        }
        Thread.sleep(forTimeInterval: 0.04)
        state.withLock { $0.activeParts -= 1 }
        return .success((200, ["ETag": "\"etag-\(num)\""], Data()))
      }
      if req.httpMethod == "POST" && qMap["uploadId"] == "up-s3" {
        let xmlText = String(decoding: body, as: UTF8.self)
        state.withLock { $0.completeXML = xmlText }
        return .success((200, ["Content-Type": "application/xml"], Data("<CompleteMultipartUploadResult/>".utf8)))
      }
      if req.httpMethod == "HEAD" {
        return .success((200, [:], Data()))
      }
      return .failure(URLError(.badURL))
    }

    let transfer = ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config)
    let done = try await transfer.run()
    XCTAssertNotNil(done.link)

    let snap = state.withLock { $0 }
    XCTAssertFalse(snap.digestMismatch, "Every concurrent S3 part must carry exact SigV4 SHA-256")
    XCTAssertGreaterThanOrEqual(snap.maxActiveParts, 2)
    XCTAssertLessThanOrEqual(snap.maxActiveParts, ShareTransfer.defaultPartConcurrency)
    XCTAssertEqual(snap.uploadedParts.count, partCount)

    // Reassemble and verify byte-for-byte integrity across concurrent pread calls.
    var reassembled = Data()
    for n in 1...partCount {
      reassembled.append(try XCTUnwrap(snap.uploadedParts[n]))
    }
    XCTAssertEqual(reassembled, payload)

    // Verify CompleteMultipartUpload XML lists parts 1...partCount in strict ascending order.
    var lastRange = snap.completeXML.startIndex
    for n in 1...partCount {
      let needle = "<Part><PartNumber>\(n)</PartNumber><ETag>\"etag-\(n)\"</ETag></Part>"
      let found = snap.completeXML.range(of: needle, range: lastRange..<snap.completeXML.endIndex)
      XCTAssertNotNil(found, "Missing or out-of-order part \(n) in CompleteMultipartUpload XML")
      if let found { lastRange = found.upperBound }
    }
  }

  // MARK: - 5. Dropped connection mid-concurrent Lumado server multipart resumes only missing parts

  @MainActor
  func testServerConcurrentMultipartDroppedConnectionResumesOnlyMissingParts() async throws {
    let dir = try tempFolder()
    let file = dir.appendingPathComponent("video.mp4")
    let partSize = 512 * 1024
    let partCount = 10
    _ = try makePatternFile(at: file, size: partSize * partCount)

    let queue = try ShareQueue(directory: dir)
    let job = ShareJob(
      captureID: "srv-drop", file: file, title: "Server Drop", settings: serverSettings())
    try queue.stage(job, source: file)

    struct DropState {
      var failedPart6Once = false
      var uploadedFirstAttempt: Set<Int> = []
      var uploadedSecondAttempt: Set<Int> = []
      var inSecondAttempt = false
      var serverStoredETags: [Int: String] = [:]
    }
    let state = LockedState(DropState())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        let parts = (1...partCount).map {
          #"{"part_number":\#($0),"url":"/api/v1/uploads/u-drop/parts/\#($0)"}"#
        }.joined(separator: ",")
        let body = #"{"upload_id":"u-drop","part_size":\#(partSize),"parts":[\#(parts)]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "GET" && path == "/api/v1/uploads/u-drop" {
        let (completed, next) = state.withLock { s -> (String, String) in
          let c = s.serverStoredETags.keys.sorted().map {
            #"{"part_number":\#($0),"etag":\#(s.serverStoredETags[$0]!)}"#
          }.joined(separator: ",")
          let n = (1...partCount).filter { s.serverStoredETags[$0] == nil }.map {
            #"{"part_number":\#($0),"url":"/api/v1/uploads/u-drop/parts/\#($0)"}"#
          }.joined(separator: ",")
          return (c, n)
        }
        let body =
          #"{"upload_id":"u-drop","completed_part_etags":[\#(completed)],"next_parts":[\#(next)]}"#
        return .success((200, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT", path.hasPrefix("/api/v1/uploads/u-drop/parts/"),
        let num = Int(path.split(separator: "/").last ?? "")
      {
        // Let parts 1..4 complete quickly; drop connection on part 6 on first attempt.
        if num == 6 {
          let shouldFail = state.withLock { s -> Bool in
            if !s.failedPart6Once {
              s.failedPart6Once = true
              return true
            }
            return false
          }
          if shouldFail {
            Thread.sleep(forTimeInterval: 0.05)
            return .failure(URLError(.networkConnectionLost))
          }
        }
        let etag = "\"srv-\(num)\""
        state.withLock {
          $0.serverStoredETags[num] = etag
          if $0.inSecondAttempt {
            $0.uploadedSecondAttempt.insert(num)
          } else {
            $0.uploadedFirstAttempt.insert(num)
          }
        }
        return .success((200, ["ETag": etag], Data()))
      }
      if req.httpMethod == "POST" && path == "/api/v1/uploads/u-drop/complete" {
        let body = #"{"item":{"id":"resumed-item","status":"ready","share_url":"\#(host)/resumed-item"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    // Attempt 1: fails on part 6 after earlier parts have already persisted ETags to ShareQueue.
    let transfer1 = ShareTransfer(
      job: job, file: queue.file(job), credentials: credentials, configuration: config
    ) { try queue.save($0) }
    do {
      _ = try await transfer1.run()
      XCTFail("Expected dropped connection on part 6")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .networkConnectionLost)
    }

    let persisted = try XCTUnwrap(try queue.all().first)
    XCTAssertEqual(persisted.uploadID, "u-drop")
    XCTAssertGreaterThanOrEqual(
      persisted.etags.count, 1, "Completed parts before drop must be persisted in ShareQueue")
    XCTAssertNil(persisted.etags[6], "Failed part 6 must not have an ETag")

    // Attempt 2: resume from persisted ShareJob and verify already-completed parts are NOT re-uploaded.
    let completedBeforeRetry = state.withLock { s -> Set<Int> in
      s.inSecondAttempt = true
      return Set(s.serverStoredETags.keys)
    }
    let transfer2 = ShareTransfer(
      job: persisted, file: queue.file(persisted), credentials: credentials, configuration: config
    ) { try queue.save($0) }
    let done = try await transfer2.run()
    XCTAssertEqual(done.link?.absoluteString, host + "/resumed-item")

    let reuploaded = state.withLock { $0.uploadedSecondAttempt }
    XCTAssertTrue(
      reuploaded.isDisjoint(with: completedBeforeRetry),
      "Resume must only upload missing parts; reuploaded=\(reuploaded) completedBefore=\(completedBeforeRetry)")
    XCTAssertTrue(reuploaded.contains(6), "Missing part 6 must be uploaded on retry")
  }

  // MARK: - 6. Dropped connection mid-concurrent Direct S3 multipart resumes only missing parts

  @MainActor
  func testDirectS3ConcurrentMultipartDroppedConnectionResumesOnlyMissingParts() async throws {
    let dir = try tempFolder()
    let file = dir.appendingPathComponent("video.mp4")
    let partSize = 512 * 1024
    let partCount = 10
    _ = try makePatternFile(at: file, size: partSize * partCount)

    let queue = try ShareQueue(directory: dir)
    var job = ShareJob(
      captureID: "s3-drop", file: file, title: "S3 Drop", settings: s3Settings())
    job.partSize = partSize
    try queue.stage(job, source: file)

    struct S3DropState {
      var failedPart6Once = false
      var inSecondAttempt = false
      var uploadedSecondAttempt: Set<Int> = []
    }
    let state = LockedState(S3DropState())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { req, _ in
      let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let qMap = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
      if req.httpMethod == "POST" && qMap["uploads"] != nil {
        let xml = "<InitiateMultipartUploadResult><UploadId>s3-drop-id</UploadId></InitiateMultipartUploadResult>"
        return .success((200, ["Content-Type": "application/xml"], Data(xml.utf8)))
      }
      if req.httpMethod == "PUT", let num = Int(qMap["partNumber"] ?? "") {
        if num == 6 {
          let shouldFail = state.withLock { s -> Bool in
            if !s.failedPart6Once {
              s.failedPart6Once = true
              return true
            }
            return false
          }
          if shouldFail {
            Thread.sleep(forTimeInterval: 0.05)
            return .failure(URLError(.networkConnectionLost))
          }
        }
        state.withLock {
          if $0.inSecondAttempt { $0.uploadedSecondAttempt.insert(num) }
        }
        return .success((200, ["ETag": "\"s3-etag-\(num)\""], Data()))
      }
      if req.httpMethod == "POST" && qMap["uploadId"] == "s3-drop-id" {
        return .success((200, ["Content-Type": "application/xml"], Data("<CompleteMultipartUploadResult/>".utf8)))
      }
      if req.httpMethod == "HEAD" {
        return .success((200, [:], Data()))
      }
      return .failure(URLError(.badURL))
    }

    let transfer1 = ShareTransfer(
      job: job, file: queue.file(job), credentials: credentials, configuration: config
    ) { try queue.save($0) }
    do {
      _ = try await transfer1.run()
      XCTFail("Expected dropped connection on S3 part 6")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .networkConnectionLost)
    }

    let persisted = try XCTUnwrap(try queue.all().first)
    XCTAssertEqual(persisted.uploadID, "s3-drop-id")
    XCTAssertGreaterThanOrEqual(persisted.etags.count, 1)
    XCTAssertNil(persisted.etags[6])
    let savedPartNumbers = Set(persisted.etags.keys)

    state.withLock { $0.inSecondAttempt = true }
    let transfer2 = ShareTransfer(
      job: persisted, file: queue.file(persisted), credentials: credentials, configuration: config
    ) { try queue.save($0) }
    let done = try await transfer2.run()
    XCTAssertNotNil(done.link)

    let uploadedOnRetry = state.withLock { $0.uploadedSecondAttempt }
    XCTAssertTrue(
      uploadedOnRetry.isDisjoint(with: savedPartNumbers),
      "S3 resume must not re-upload persisted parts: retry=\(uploadedOnRetry) saved=\(savedPartNumbers)")
    XCTAssertTrue(uploadedOnRetry.contains(6))
  }

  // MARK: - 7. Cancellation mid-upload and mid-awaitReady leaves no stale status

  @MainActor
  func testCancellationMidUploadAndMidAwaitReady() async throws {
    let dir = try tempFolder()
    let settings = serverSettings()
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    let videoFile = dir.appendingPathComponent("vid.mp4")
    _ = try makePatternFile(at: videoFile, size: ShareTransfer.threshold)
    let shotFile = dir.appendingPathComponent("shot.png")
    try Data(repeating: 1, count: 1024).write(to: shotFile)

    let queue = try ShareQueue(directory: dir)
    let t0 = Date(timeIntervalSinceNow: -10)
    var uploadCancelJob = ShareJob(
      captureID: "cancel-upload", file: videoFile, title: "Cancel Mid Upload", settings: settings,
      groupID: "g-upload")
    uploadCancelJob.nextAttempt = t0
    try queue.stage(uploadCancelJob, source: videoFile)

    var pollCancelJob = ShareJob(
      captureID: "cancel-poll", file: shotFile, title: "Cancel Mid Poll", settings: settings,
      groupID: "g-poll")
    pollCancelJob.nextAttempt = t0.addingTimeInterval(0.001)
    try queue.stage(pollCancelJob, source: shotFile)

    let uploadPartRelease = DispatchSemaphore(value: 0)

    struct CancelState {
      var uploadPartEntered = false
      var pollEntered = false
      var pollReady = false
    }
    let state = LockedState(CancelState())
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        let body =
          #"{"upload_id":"u-cancel","part_size":5242880,"parts":[{"part_number":1,"url":"/api/v1/uploads/u-cancel/parts/1"}]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT" && path == "/api/v1/uploads/u-cancel/parts/1" {
        state.withLock { $0.uploadPartEntered = true }
        _ = uploadPartRelease.wait(timeout: .now() + 5)
        return .success((200, ["ETag": "\"late\""], Data()))
      }
      if req.httpMethod == "POST" && path == "/api/v1/items" {
        let body =
          #"{"item":{"id":"poll-item","status":"processing","version_no":1,"current_version":0,"share_url":"\#(host)/poll-item"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "GET" && path == "/api/v1/items/poll-item" {
        let ready = state.withLock { s -> Bool in
          s.pollEntered = true
          return s.pollReady
        }
        let body =
          #"{"id":"poll-item","status":"\#(ready ? "ready" : "processing")","version_no":1,"current_version":\#(ready ? 1 : 0)}"#
        return .success((200, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    var shared: [String] = []
    let creds = credentials
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in creds },
      sessionConfiguration: { config }
    ) { captureID, _ in
      shared.append(captureID)
    }

    // Wait until upload job is mid-PUT and poll job is mid-awaitReady.
    try await waitUntil(timeout: 5) {
      state.withLock { $0.uploadPartEntered && $0.pollEntered }
    }
    XCTAssertTrue(controller.isActive(uploadCancelJob.id))
    XCTAssertTrue(controller.isActive(pollCancelJob.id))

    // Cancel the mid-upload job first; poll job should remain active!
    controller.cancel(uploadCancelJob)
    XCTAssertFalse(controller.isActive(uploadCancelJob.id))
    XCTAssertTrue(controller.isActive(pollCancelJob.id))

    // Now cancel the mid-awaitReady job as well.
    controller.cancel(pollCancelJob)
    XCTAssertTrue(controller.activeIDs.isEmpty)
    XCTAssertNil(controller.activeID)
    XCTAssertTrue(controller.jobs.isEmpty)

    // Unblock in-flight upload & flip server to ready; neither cancelled job may reappear or fire onShared!
    uploadPartRelease.signal()
    state.withLock { $0.pollReady = true }
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertTrue(shared.isEmpty, "Cancelled jobs must never invoke onShared")
    XCTAssertTrue(controller.jobs.isEmpty, "Cancelled jobs must never be re-added")
    XCTAssertTrue(try queue.all().isEmpty, "Cancelled jobs must stay deleted in SQLite")
  }

  // MARK: - 8. Resumed processing job polls in readiness without occupying upload lane

  @MainActor
  func testResumedProcessingJobDoesNotBlockLargeUploadLane() async throws {
    let dir = try tempFolder()
    let settings = serverSettings()
    try JSONEncoder().encode(settings).write(to: dir.appendingPathComponent("sharing.json"))

    let videoFile = dir.appendingPathComponent("vid.mp4")
    _ = try makePatternFile(at: videoFile, size: ShareTransfer.threshold)

    let queue = try ShareQueue(directory: dir)
    let t0 = Date(timeIntervalSinceNow: -10)

    var resumedPoll = ShareJob(
      captureID: "resumed-poll", file: videoFile, title: "Resumed Poll", settings: settings,
      itemID: "old-item", groupID: "g-old")
    resumedPoll.processingVersion = 1
    resumedPoll.processingURL = URL(string: host + "/old-item")
    resumedPoll.nextAttempt = t0
    try queue.stage(resumedPoll, source: videoFile)

    var newVideo = ShareJob(
      captureID: "new-video", file: videoFile, title: "New Video", settings: settings,
      groupID: "g-new")
    newVideo.nextAttempt = t0.addingTimeInterval(0.001)
    try queue.stage(newVideo, source: videoFile)

    let releaseOldPoll = LockedState(false)
    let fixtureID = UUID().uuidString
    addTeardownBlock { ConcurrentHTTPFixture.remove(id: fixtureID) }

    let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, _ in
      let path = req.url?.path ?? ""
      if req.httpMethod == "GET" && path == "/api/v1/items/old-item" {
        let ready = releaseOldPoll.withLock { $0 }
        let body =
          #"{"id":"old-item","status":"\#(ready ? "ready" : "processing")","version_no":1,"current_version":\#(ready ? 1 : 0)}"#
        return .success((200, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "POST" && path == "/api/v1/uploads" {
        let body =
          #"{"upload_id":"u-new","part_size":5242880,"parts":[{"part_number":1,"url":"/api/v1/uploads/u-new/parts/1"}]}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      if req.httpMethod == "PUT" && path == "/api/v1/uploads/u-new/parts/1" {
        return .success((200, ["ETag": "\"e1\""], Data()))
      }
      if req.httpMethod == "POST" && path == "/api/v1/uploads/u-new/complete" {
        let body = #"{"item":{"id":"new-item","status":"ready","share_url":"\#(host)/new-item"}}"#
        return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
      }
      return .failure(URLError(.badURL))
    }

    var shared: [String] = []
    let creds = credentials
    let controller = SharingController(
      directory: dir,
      credentialReader: { _ in creds },
      sessionConfiguration: { config }
    ) { captureID, _ in
      shared.append(captureID)
    }

    // New large video must upload and finish even while resumed-poll is still processing!
    try await waitUntil(timeout: 5) { shared.contains("new-video") }
    XCTAssertTrue(controller.isActive(resumedPoll.id))
    XCTAssertFalse(shared.contains("resumed-poll"))

    releaseOldPoll.withLock { $0 = true }
    try await waitUntil(timeout: 5) {
      shared.contains("resumed-poll") && controller.activeIDs.isEmpty
    }
  }

  // MARK: - 9. Adaptive multipart concurrency: fast link ramps 2 -> 4

  func testAdaptiveMultipartConcurrencyRampsFastLinkFromTwoToFour() async throws {
    let dir = try tempFolder()
    let partSize = 512 * 1024
    let partCount = 10
    let file = dir.appendingPathComponent("fast-ramp.mp4")
    let payload = try makePatternFile(at: file, size: partSize * partCount)

    // Test both Direct S3 and Lumado Server paths with default adaptive config (2 -> 4, threshold 8.0s).
    for mode in ["s3", "server"] {
      struct RampState {
        var active = 0
        var maxBeforeFirstFinish = 0
        var maxOverall = 0
        var finished = 0
        var parts: [Int: Data] = [:]
      }
      let state = LockedState(RampState())
      let fixtureID = UUID().uuidString
      defer { ConcurrentHTTPFixture.remove(id: fixtureID) }

      let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, body in
        if mode == "s3" {
          let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
          let qMap = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
          if req.httpMethod == "POST" && qMap["uploads"] != nil {
            return .success((
              200, ["Content-Type": "application/xml"],
              Data("<InitiateMultipartUploadResult><UploadId>up-fast</UploadId></InitiateMultipartUploadResult>".utf8)
            ))
          }
          if req.httpMethod == "PUT", let num = Int(qMap["partNumber"] ?? "") {
            state.withLock {
              $0.active += 1
              if $0.finished == 0 {
                $0.maxBeforeFirstFinish = max($0.maxBeforeFirstFinish, $0.active)
              }
              $0.maxOverall = max($0.maxOverall, $0.active)
              $0.parts[num] = body
            }
            // Part 1 finishes quickly (~20ms); remaining parts hold ~70ms so 4-way ramp overlaps cleanly.
            Thread.sleep(forTimeInterval: num == 1 ? 0.02 : 0.07)
            state.withLock {
              $0.active -= 1
              $0.finished += 1
            }
            return .success((200, ["ETag": "\"fast-\(num)\""], Data()))
          }
          if req.httpMethod == "POST" && qMap["uploadId"] == "up-fast" {
            return .success((
              200, ["Content-Type": "application/xml"],
              Data("<CompleteMultipartUploadResult/>".utf8)
            ))
          }
          if req.httpMethod == "HEAD" { return .success((200, [:], Data())) }
          return .failure(URLError(.badURL))
        } else {
          let path = req.url?.path ?? ""
          if req.httpMethod == "POST" && path == "/api/v1/uploads" {
            let parts = (1...partCount).map {
              #"{"part_number":\#($0),"url":"/api/v1/uploads/u-fast/parts/\#($0)"}"#
            }.joined(separator: ",")
            let body = #"{"upload_id":"u-fast","part_size":\#(partSize),"parts":[\#(parts)]}"#
            return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
          }
          if req.httpMethod == "PUT", path.hasPrefix("/api/v1/uploads/u-fast/parts/"),
            let num = Int(path.split(separator: "/").last ?? "")
          {
            state.withLock {
              $0.active += 1
              if $0.finished == 0 {
                $0.maxBeforeFirstFinish = max($0.maxBeforeFirstFinish, $0.active)
              }
              $0.maxOverall = max($0.maxOverall, $0.active)
              $0.parts[num] = body
            }
            Thread.sleep(forTimeInterval: num == 1 ? 0.02 : 0.07)
            state.withLock {
              $0.active -= 1
              $0.finished += 1
            }
            return .success((200, ["ETag": "\"srv-fast-\(num)\""], Data()))
          }
          if req.httpMethod == "POST" && path == "/api/v1/uploads/u-fast/complete" {
            let body = #"{"item":{"id":"fast-item","status":"ready","share_url":"\#(host)/fast-item"}}"#
            return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
          }
          return .failure(URLError(.badURL))
        }
      }

      var job = ShareJob(
        captureID: "fast-\(mode)", file: file, title: "Fast Ramp \(mode)",
        settings: mode == "s3" ? s3Settings() : serverSettings())
      job.partSize = partSize
      let transfer = ShareTransfer(
        job: job, file: file, credentials: credentials, configuration: config)
      XCTAssertEqual(transfer.initialPartConcurrency, 2)
      XCTAssertEqual(transfer.maxPartConcurrency, 4)
      XCTAssertEqual(transfer.fastPartRampThreshold, 8.0)

      let done = try await transfer.run()
      XCTAssertNotNil(done.link)

      let snap = state.withLock { $0 }
      XCTAssertEqual(
        snap.maxBeforeFirstFinish, 2,
        "[\(mode)] Must start gently at 2 concurrent parts before the first part finishes")
      XCTAssertEqual(
        snap.maxOverall, 4,
        "[\(mode)] Fast link (< 8s per part) must ramp from 2 to 4 concurrent parts")
      var reassembled = Data()
      for n in 1...partCount { reassembled.append(try XCTUnwrap(snap.parts[n])) }
      XCTAssertEqual(reassembled, payload)
    }
  }

  // MARK: - 10. Adaptive multipart concurrency: slow link stays steady at 2 with zero timeouts

  func testAdaptiveMultipartConcurrencyStaysAtTwoOnSlowLink() async throws {
    let dir = try tempFolder()
    let partSize = 1024 * 1024
    let partCount = 6
    let file = dir.appendingPathComponent("slow-link.mp4")
    let payload = try makePatternFile(at: file, size: partSize * partCount)

    // Simulates a congested <1 Mbps cellular hotspot where each part exceeds the ramp threshold.
    for mode in ["s3", "server"] {
      struct SlowState {
        var active = 0
        var maxActive = 0
        var parts: [Int: Data] = [:]
      }
      let state = LockedState(SlowState())
      let fixtureID = UUID().uuidString
      defer { ConcurrentHTTPFixture.remove(id: fixtureID) }

      let config = ConcurrentHTTPFixture.configuration(id: fixtureID) { [host] req, body in
        if mode == "s3" {
          let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
          let qMap = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
          if req.httpMethod == "POST" && qMap["uploads"] != nil {
            return .success((
              200, ["Content-Type": "application/xml"],
              Data("<InitiateMultipartUploadResult><UploadId>up-slow</UploadId></InitiateMultipartUploadResult>".utf8)
            ))
          }
          if req.httpMethod == "PUT", let num = Int(qMap["partNumber"] ?? "") {
            state.withLock {
              $0.active += 1
              $0.maxActive = max($0.maxActive, $0.active)
              $0.parts[num] = body
            }
            // Exceeds test rampThreshold (0.06s) -> models slow cellular stream (>= 8.0s in prod).
            Thread.sleep(forTimeInterval: 0.11)
            state.withLock { $0.active -= 1 }
            return .success((200, ["ETag": "\"slow-\(num)\""], Data()))
          }
          if req.httpMethod == "POST" && qMap["uploadId"] == "up-slow" {
            return .success((
              200, ["Content-Type": "application/xml"],
              Data("<CompleteMultipartUploadResult/>".utf8)
            ))
          }
          if req.httpMethod == "HEAD" { return .success((200, [:], Data())) }
          return .failure(URLError(.badURL))
        } else {
          let path = req.url?.path ?? ""
          if req.httpMethod == "POST" && path == "/api/v1/uploads" {
            let parts = (1...partCount).map {
              #"{"part_number":\#($0),"url":"/api/v1/uploads/u-slow/parts/\#($0)"}"#
            }.joined(separator: ",")
            let body = #"{"upload_id":"u-slow","part_size":\#(partSize),"parts":[\#(parts)]}"#
            return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
          }
          if req.httpMethod == "PUT", path.hasPrefix("/api/v1/uploads/u-slow/parts/"),
            let num = Int(path.split(separator: "/").last ?? "")
          {
            state.withLock {
              $0.active += 1
              $0.maxActive = max($0.maxActive, $0.active)
              $0.parts[num] = body
            }
            Thread.sleep(forTimeInterval: 0.11)
            state.withLock { $0.active -= 1 }
            return .success((200, ["ETag": "\"srv-slow-\(num)\""], Data()))
          }
          if req.httpMethod == "POST" && path == "/api/v1/uploads/u-slow/complete" {
            let body = #"{"item":{"id":"slow-item","status":"ready","share_url":"\#(host)/slow-item"}}"#
            return .success((201, ["Content-Type": "application/json"], Data(body.utf8)))
          }
          return .failure(URLError(.badURL))
        }
      }

      var job = ShareJob(
        captureID: "slow-\(mode)", file: file, title: "Slow Link \(mode)",
        settings: mode == "s3" ? s3Settings() : serverSettings())
      job.partSize = partSize
      let transfer = ShareTransfer(
        job: job, file: file, credentials: credentials, configuration: config,
        fastPartRampThreshold: 0.06)
      let done = try await transfer.run()
      XCTAssertNotNil(done.link)

      let snap = state.withLock { $0 }
      XCTAssertEqual(
        snap.maxActive, 2,
        "[\(mode)] Slow link must stay capped at 2 concurrent parts without ramping to 4")
      var reassembled = Data()
      for n in 1...partCount { reassembled.append(try XCTUnwrap(snap.parts[n])) }
      XCTAssertEqual(reassembled, payload)
    }
  }
}
