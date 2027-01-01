import Foundation
import XCTest

@testable import Lumado

/// URLSession remains real. All requests, including presigned destinations, stay in memory.
final class ShareHTTPFixture: URLProtocol {
  struct Step {
    let method: String
    let url: String
    let authPrefix: String?
    let status: Int
    let body: String
    let headers: [String: String]

    init(
      _ method: String, _ url: String, _ authPrefix: String? = nil, _ status: Int = 200,
      _ body: String = "", headers: [String: String] = [:]
    ) {
      self.method = method
      self.url = url
      self.authPrefix = authPrefix
      self.status = status
      self.body = body
      self.headers = headers
    }
  }
  private static let lock = NSLock()
  private static var script = [Step]()
  static func configuration(_ steps: [Step]) -> URLSessionConfiguration {
    lock.withLock { script = steps }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ShareHTTPFixture.self]
    return config
  }
  static func verify() { lock.withLock { XCTAssertEqual(script.count, 0) } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let step = Self.lock.withLock({ Self.script.isEmpty ? nil : Self.script.removeFirst() })
    else {
      XCTFail("Unexpected request to \(String(describing: request.url))")
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    XCTAssertEqual(request.httpMethod, step.method)
    XCTAssertEqual(request.url?.absoluteString, step.url)
    let auth = request.value(forHTTPHeaderField: "Authorization")
    if let prefix = step.authPrefix {
      XCTAssertEqual(auth?.hasPrefix(prefix), true)
    } else {
      XCTAssertNil(auth)
    }
    if step.status == 0 {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    let res = HTTPURLResponse(
      url: request.url!, statusCode: step.status, httpVersion: nil, headerFields: step.headers)!
    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(step.body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

final class ShareTests: XCTestCase {
  func testSharingConfigurationRoundTrip() throws {
    var settings = ShareSettings()
    settings.destination = .server
    settings.prefix = "lumado/{yyyy}/{mm}/"
    settings.server = "https://shares.example.org"
    let data = try JSONEncoder().encode(settings)
    let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(encoded["destination"] as? String, "Lumado server")
    let restored = try JSONDecoder().decode(ShareSettings.self, from: data)
    XCTAssertEqual(restored, settings)
    XCTAssertEqual(restored.destination.displayName, "Lumado server")
    XCTAssertEqual(restored.account, settings.account)
    XCTAssertEqual(ShareSettings().prefix, "lumado/{yyyy}/{mm}/")
  }

  private let credentials = ShareCredentials(
    identifier: "test-fixture", secret: "example-secret-for-testing")
  private let auth = "Bearer example-secret-for-testing"
  private let host = "https://lumado.example.com"
  private let storage = "https://storage.example.com"
  private let cdn = "https://media.example.com"
  private let signed = "AWS4-HMAC-SHA256"

  private func settings(_ destination: ShareDestination) -> ShareSettings {
    var result = ShareSettings()
    result.destination = destination
    result.bucket = "lumado-testing"
    result.endpoint = storage
    result.publicBase = cdn
    result.server = host
    return result
  }
  private func folder() throws -> URL {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: path) }
    return path
  }

  func testCanonicalRequestMatchesBotocore() throws {
    // Reference generated independently with AWS SigV4 (SHA-256 HMAC).
    let reference = settings(.s3)
    let signer = ShareS3(settings: reference, credentials: credentials)
    let req = try signer.request(
      method: "PUT", key: "notes plus+.png",
      query: ["uploadId": "a/b=", "partNumber": "2"], body: Data("fixture".utf8),
      headers: ["content-type": "image/png"], date: Date(timeIntervalSince1970: 1_767_225_600))
    XCTAssertEqual(
      req.url?.absoluteString,
      "\(storage)/lumado-testing/notes%20plus%2B.png?partNumber=2&uploadId=a%2Fb%3D")
    let actual = try XCTUnwrap(req.value(forHTTPHeaderField: "Authorization"))
    XCTAssertTrue(
      actual.hasSuffix("Signature=224df401e2fc2f84f63f9d3784158cf7216f71a37deba69098314ab7e0026d77")
    )
  }

  func testLocalDefaultAndDestinationChecks() throws {
    XCTAssertEqual(ShareSettings().destination, .local)
    for value in [
      "http://example.com", "https://user:pass@example.com", "https://example.com?secret=x",
      "file:///tmp",
    ] {
      XCTAssertThrowsError(try ShareSettings.validatedURL(value))
    }
    _ = try ShareSettings.validatedURL("http://127.0.0.1:8080")
    var profile = settings(.s3)
    let account = profile.account
    profile.endpoint = "https://other.example.com"
    XCTAssertNotEqual(profile.account, account)
    profile.prefix = "a/../other"
    XCTAssertThrowsError(try profile.validate())
  }

  func testClipboardRespectsLaterCopyAndOfflineRetry() {
    var job = ShareJob(
      captureID: "abc", file: URL(fileURLWithPath: "a.png"), title: "Example",
      settings: settings(.server))
    let now = Date()
    let intent = ShareClipboardIntent(job: job.id, changeCount: 12, requested: now)
    XCTAssertTrue(intent.shouldCopy(job, changeCount: 12, now: now))
    XCTAssertFalse(intent.shouldCopy(job, changeCount: 14, now: now))
    XCTAssertFalse(intent.shouldCopy(job, changeCount: 12, now: now.addingTimeInterval(20)))
    job.failed(URLError(.timedOut), now: now)
    XCTAssertEqual(job.nextAttempt, now.addingTimeInterval(5))
    job.failed(URLError(.timedOut), now: now)
    XCTAssertEqual(job.nextAttempt, now.addingTimeInterval(10))
    XCTAssertFalse(intent.shouldCopy(job, changeCount: 12, now: now))
    job.failed(ShareHTTPFailure(code: 401).problem, now: now)
    XCTAssertNil(job.nextAttempt)
  }

  @MainActor func testDurableSnapshotCancelAndDestinationPause() throws {
    let root = try folder()
    let file = root.appendingPathComponent("private-title.png")
    let payload = Data("edited, flattened image".utf8)
    try payload.write(to: file)
    var job = ShareJob(captureID: "local", file: file, title: "test", settings: settings(.s3))
    do {
      let queue = try ShareQueue(directory: root)
      try queue.stage(job, source: file)
      try Data("later revision".utf8).write(to: file)
      job.failed(URLError(.notConnectedToInternet))
      try queue.save(job)
    }
    let queue = try ShareQueue(directory: root)
    let restored = try XCTUnwrap(try queue.all().first)
    XCTAssertEqual(restored.id, job.id)
    XCTAssertEqual(restored.attempts, 1)
    XCTAssertEqual(try Data(contentsOf: queue.file(restored)), payload)
    let controller = SharingController(directory: root) { _, _ in XCTFail("Must stay local") }
    XCTAssertFalse(controller.canRun(restored))
    XCTAssertNil(controller.activeID)
    controller.cancel(restored)
    XCTAssertTrue(try queue.all().isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: queue.file(job).path))
    XCTAssertEqual(try Data(contentsOf: file), Data("later revision".utf8))
  }

  @MainActor func testPublicLinkVerifiedWithoutForwardingCredentialsOrReuploading() async throws {
    let file = try folder().appendingPathComponent("capture.png")
    try Data([1, 2, 3]).write(to: file)
    var job = ShareJob(captureID: "capture", file: file, title: "test", settings: settings(.s3))
    let object = "\(storage)/lumado-testing/\(job.key)"
    let link = "\(cdn)/\(job.key)"
    let config = ShareHTTPFixture.configuration([
      .init("PUT", object, signed), .init("HEAD", link, nil, 403), .init("HEAD", link),
    ])
    let transfer = ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config
    ) { job = $0 }
    do {
      _ = try await transfer.run()
      XCTFail("A non-public link was accepted.")
    } catch let error as ShareProblem {
      XCTAssertTrue(error.message.contains("403"))
    }
    XCTAssertNil(job.link)
    XCTAssertTrue(job.objectStored)
    let result = try await ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config
    ).run()
    XCTAssertEqual(result.link?.absoluteString, link)
    ShareHTTPFixture.verify()
  }

  func testEarlierCompletedMultipartUploadUsesMatchingGlintMarker() async throws {
    let file = try folder().appendingPathComponent("capture.mp4")
    try Data(repeating: 0, count: ShareTransfer.threshold).write(to: file)
    var job = ShareJob(captureID: "video", file: file, title: "test", settings: settings(.s3))
    job.uploadID = "earlier"
    job.etags[1] = "finished"
    let object = "\(storage)/lumado-testing/\(job.key)"
    let link = "\(cdn)/\(job.key)"
    let config = ShareHTTPFixture.configuration([
      .init("POST", object + "?uploadId=earlier", signed, 404),
      .init("HEAD", object, signed, headers: ["x-amz-meta-glint-id": job.id.uuidString]),
      .init("HEAD", link)
    ])
    let result = try await ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config
    ).run()
    XCTAssertEqual(result.link?.absoluteString, link)
    ShareHTTPFixture.verify()
  }

  func testS3MultipartEmbeddedFailure() async throws {
    let file = try folder().appendingPathComponent("capture.mp4")
    try Data(repeating: 0, count: ShareTransfer.threshold).write(to: file)
    let job = ShareJob(captureID: "video", file: file, title: "test", settings: settings(.s3))
    let object = "\(storage)/lumado-testing/\(job.key)"
    let config = ShareHTTPFixture.configuration([
      .init(
        "POST", object + "?uploads=", signed, 200,
        "<InitiateMultipartUploadResult><UploadId>a/b=</UploadId></InitiateMultipartUploadResult>"),
      .init("PUT", object + "?partNumber=1&uploadId=a%2Fb%3D", signed, headers: ["ETag": "one"]),
      .init(
        "POST", object + "?uploadId=a%2Fb%3D", signed, 200,
        "<Error><Code>InternalError</Code></Error>"),
    ])
    let transfer = ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config)
    do {
      _ = try await transfer.run()
      XCTFail("Embedded S3 error was accepted.")
    } catch let e as ShareProblem { XCTAssertTrue(e.retryable) }
    XCTAssertNil(transfer.job.link)
    ShareHTTPFixture.verify()
  }

  @MainActor func testServerResumeWithoutDuplicatingPartsOrLeakingBearer() async throws {
    let root = try folder()
    let file = root.appendingPathComponent("capture.mp4")
    try Data(repeating: 17, count: ShareTransfer.threshold + 1).write(to: file)
    let job = ShareJob(captureID: "video", file: file, title: "test", settings: settings(.server))
    let url = host + "/api/v1/uploads"
    let session = url + "/upload-1"
    let second = storage + "/part2?signature=old"
    let refreshed = storage + "/part2?signature=new"
    let initial = """
      {"upload_id":"upload-1","part_size":5242880,"parts":[
      {"part_number":1,"url":"\(session)/parts/1"},{"part_number":2,"url":"\(second)"}]}
      """
    let resumed = """
      {"upload_id":"upload-1","completed_part_etags":[{"part_number":1,"etag":"one"}],
      "next_parts":[{"part_number":2,"url":"\(refreshed)"}]}
      """
    let complete = """
      {"item":{"status":"ready","id":"remote-1","share_url":"\(host)/abc"}}
      """
    let config = ShareHTTPFixture.configuration([
      .init("POST", url, auth, 201, initial),
      .init("PUT", session + "/parts/1", auth, headers: ["ETag": "one"]),
      .init("PUT", second, nil, 0),
      .init("GET", session, auth, 200, resumed),
      .init("PUT", refreshed, headers: ["ETag": "two"]),
      .init("POST", session + "/complete", auth, 201, complete),
    ])
    do {
      let queue = try ShareQueue(directory: root)
      try queue.stage(job, source: file)
      let transfer = ShareTransfer(
        job: job, file: queue.file(job), credentials: credentials, configuration: config
      ) {
        try queue.save($0)
      }
      do {
        _ = try await transfer.run()
        XCTFail("Expected interruption")
      } catch let e as URLError { XCTAssertEqual(e.code, .notConnectedToInternet) }
    }
    let queue = try ShareQueue(directory: root)
    let state = try XCTUnwrap(try queue.all().first)
    XCTAssertEqual(state.etags, [1: "one"])
    let encoded = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    XCTAssertFalse(encoded.contains("signature=old"))
    XCTAssertFalse(encoded.contains(credentials.secret))
    let retry = ShareTransfer(
      job: state, file: queue.file(state), credentials: credentials, configuration: config)
    let done = try await retry.run()
    XCTAssertEqual(done.link?.absoluteString, host + "/abc")
    XCTAssertEqual(done.itemID, "remote-1")
    ShareHTTPFixture.verify()
  }

  @MainActor func testControllerResumesAfterRelaunchAndClearsSnapshotOnlyOnSuccess() async throws {
    let root = try folder()
    let file = root.appendingPathComponent("export.png")
    try Data([10, 20, 30, 40]).write(to: file)
    let destination = settings(.server)
    try JSONEncoder().encode(destination).write(to: root.appendingPathComponent("sharing.json"))
    let pending = ShareJob(captureID: "id", file: file, title: "Test", settings: destination)
    let store = try ShareQueue(directory: root)
    try store.stage(pending, source: file)
    let endpoint = host + "/api/v1/items"
    let fixture = ShareHTTPFixture.configuration([
      .init("POST", endpoint, auth, 0),
      .init(
        "POST", endpoint, auth, 201,
        "{\"item\":{\"status\":\"ready\",\"id\":\"saved\",\"share_url\":\"\(host)/done\"}}"),
    ])
    let creds = credentials
    var links: [String] = []
    func launch() -> SharingController {
      SharingController(
        directory: root, credentialReader: { _ in creds }, sessionConfiguration: { fixture }
      ) { id, link in
        XCTAssertEqual(id, pending.captureID)
        links.append(link.absoluteString)
      }
    }
    do {
      let first = launch()
      for _ in 0..<200 where first.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertNil(first.activeID)
      XCTAssertTrue(links.isEmpty)
      XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(pending).path))
    }
    var saved = try XCTUnwrap(try store.all().first)
    XCTAssertEqual(saved.attempts, 1)
    XCTAssertNotNil(saved.nextAttempt)
    // Advance only this job's due time instead of changing the host's clock.
    saved.nextAttempt = .distantPast
    try store.save(saved)
    let second = launch()
    for _ in 0..<200 where second.activeID != nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(links, [host + "/done"])
    XCTAssertEqual(try store.all().first?.itemID, "saved")
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.file(pending).path))
    XCTAssertEqual(try Data(contentsOf: file), Data([10, 20, 30, 40]))
    ShareHTTPFixture.verify()
  }

  func testServerVersionUsesExistingItemEndpoint() async throws {
    let file = try folder().appendingPathComponent("capture.png")
    try Data([1, 2, 3]).write(to: file)
    let job = ShareJob(
      captureID: "new", file: file, title: "test", settings: settings(.server),
      itemID: "existing", groupID: "stable")
    let config = ShareHTTPFixture.configuration([
      .init(
        "POST", host + "/api/v1/items/existing/versions", auth, 201,
        "{\"item\":{\"status\":\"ready\",\"id\":\"existing\",\"share_url\":\"\(host)/original\"}}")
    ])
    let done = try await ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config
    ).run()
    XCTAssertEqual(done.link?.absoluteString, host + "/original")
    ShareHTTPFixture.verify()
  }

  @MainActor func testAsyncFailureNeverPublishesOldLink() async throws {
    let dir = try folder()
    let file = dir.appendingPathComponent("new.png")
    try Data([1, 2, 3]).write(to: file)
    let q = try ShareQueue(directory: dir)
    let job = ShareJob(
      captureID: "abc", file: file, title: "Updated", settings: settings(.server), itemID: "id")
    try q.stage(job, source: file)
    let steps: [ShareHTTPFixture.Step] = [
      .init(
        "POST", host + "/api/v1/items/id/versions", auth, 201,
        #"{"item":{"id":"id","status":"processing","version_no":2,"current_version":1,"share_url":"https://lumado.example.com/demo"}}"#
      ),
      .init(
        "GET", host + "/api/v1/items/id?version=2", auth, 200,
        #"{"id":"id","status":"failed","version_no":2,"current_version":1}"#),
    ]
    let client = ShareTransfer(
      job: job, file: q.file(job), credentials: credentials,
      configuration: ShareHTTPFixture.configuration(steps)
    ) { try q.save($0) }
    do {
      _ = try await client.run()
      XCTFail("Must not finish a failed upload")
    } catch let problem as ShareProblem {
      XCTAssertTrue(problem.message.contains("could not process"))
    }
    let saved = try XCTUnwrap(try q.all().first)
    XCTAssertEqual(saved.processingVersion, 2)
    XCTAssertNil(saved.link)
    XCTAssertTrue(FileManager.default.fileExists(atPath: q.file(job).path))
    ShareHTTPFixture.verify()
  }
  func testProcessingResumePollsWithoutReposting() async throws {
    let file = try folder().appendingPathComponent("new.png")
    try Data([1]).write(to: file)
    var job = ShareJob(
      captureID: "abc", file: file, title: "Updated", settings: settings(.server), itemID: "id")
    job.processingVersion = 3
    job.processingURL = URL(string: host + "/demo")
    let url = host + "/api/v1/items/id?version=3"
    let config = ShareHTTPFixture.configuration([
      .init(
        "GET", url, auth, 200,
        #"{"id":"id","status":"processing","version_no":3,"current_version":1}"#),
      .init(
        "GET", url, auth, 200, #"{"id":"id","status":"ready","version_no":3,"current_version":3}"#),
    ])
    let result = try await ShareTransfer(
      job: job, file: file, credentials: credentials, configuration: config
    ).run()
    XCTAssertEqual(result.link, job.processingURL)
    XCTAssertNil(result.processingVersion)
    ShareHTTPFixture.verify()
  }
}

extension ShareTests {
  @MainActor func testResumesAfterStorageCommitBeforeDatabaseCommit() async throws {
    let file = try folder().appendingPathComponent("capture.mp4")
    try Data(repeating: 1, count: ShareTransfer.threshold).write(to: file)
    var job = ShareJob(
      captureID: "capture", file: file, title: "fixture", settings: settings(.server))
    job.uploadID = "done-at-storage"
    job.etags = [1: "stored"]
    let response = """
      {"upload_id":"done-at-storage","total_parts":1,"completed_part_etags":[],"completed_parts":[1],"next_parts":[]}
      """

    let cfg = ShareHTTPFixture.configuration([
      .init("GET", host + "/api/v1/uploads/done-at-storage", auth, 200, response),
      .init(
        "POST", host + "/api/v1/uploads/done-at-storage/complete", auth, 200,
        #"{"item":{"id":"new","share_url":"https://lumado.example.com/resumed","status":"ready"}}"#),
    ])
    let transfer = ShareTransfer(job: job, file: file, credentials: credentials, configuration: cfg)
    let done = try await transfer.run()
    XCTAssertEqual(done.link?.absoluteString, host + "/resumed")
    ShareHTTPFixture.verify()
  }

  func testShareJobBackwardsCompatibleCodableWithoutSha256() throws {
    let file = try folder().appendingPathComponent("legacy.png")
    let job = ShareJob(captureID: "cap-1", file: file, title: "Legacy", settings: settings(.server))
    let raw = try JSONEncoder().encode(job)
    var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    json.removeValue(forKey: "sha256")
    let legacyData = try JSONSerialization.data(withJSONObject: json)
    let decoded = try JSONDecoder().decode(ShareJob.self, from: legacyData)
    XCTAssertEqual(decoded.id, job.id)
    XCTAssertNil(decoded.sha256)

    var withHash = decoded
    withHash.sha256 = String(repeating: "a", count: 64)
    let roundTrip = try JSONDecoder().decode(ShareJob.self, from: try JSONEncoder().encode(withHash))
    XCTAssertEqual(roundTrip.sha256, String(repeating: "a", count: 64))
  }

  @MainActor func testServerRetryReusesPersistedSha256WithoutRehashing() async throws {
    let root = try folder()
    let file = root.appendingPathComponent("big.mp4")
    let originalData = Data(repeating: 23, count: ShareTransfer.threshold + 16)
    try originalData.write(to: file)
    let job = ShareJob(captureID: "video", file: file, title: "RetryHash", settings: settings(.server))
    let url = host + "/api/v1/uploads"
    let session = url + "/u-hash"
    let initial = """
      {"upload_id":"u-hash","part_size":5242880,"parts":[
      {"part_number":1,"url":"\(session)/parts/1"},{"part_number":2,"url":"\(session)/parts/2"}]}
      """
    let resumed = """
      {"upload_id":"u-hash","completed_part_etags":[{"part_number":1,"etag":"e1"}],
      "next_parts":[{"part_number":2,"url":"\(session)/parts/2"}]}
      """
    let complete = """
      {"item":{"status":"ready","id":"remote-hash","share_url":"\(host)/hashed"}}
      """
    let config = ShareHTTPFixture.configuration([
      .init("POST", url, auth, 201, initial),
      .init("PUT", session + "/parts/1", auth, headers: ["ETag": "e1"]),
      .init("PUT", session + "/parts/2", auth, 0),
      .init("GET", session, auth, 200, resumed),
      .init("PUT", session + "/parts/2", auth, headers: ["ETag": "e2"]),
      .init("POST", session + "/complete", auth, 201, complete),
    ])
    let queue = try ShareQueue(directory: root)
    try queue.stage(job, source: file)
    let staged = queue.file(job)
    let first = ShareTransfer(job: job, file: staged, credentials: credentials, configuration: config) {
      try queue.save($0)
    }
    do {
      _ = try await first.run()
      XCTFail("Expected part 2 drop")
    } catch let e as URLError { XCTAssertEqual(e.code, .notConnectedToInternet) }

    let saved = try XCTUnwrap(try queue.all().first)
    let cachedHash = try XCTUnwrap(saved.sha256)
    XCTAssertEqual(cachedHash.count, 64)

    // Mutate byte 0 (part 1, already uploaded). Because retry uses persisted sha256
    // without re-hashing the file, the saved hash stays identical to attempt 1.
    let fh = try FileHandle(forUpdating: staged)
    try fh.seek(toOffset: 0)
    try fh.write(contentsOf: Data([99]))
    try fh.close()

    var observedBeforeFinish: String?
    let retry = ShareTransfer(job: saved, file: staged, credentials: credentials, configuration: config) {
      if $0.link == nil { observedBeforeFinish = $0.sha256 }
      try queue.save($0)
    }
    let done = try await retry.run()
    XCTAssertEqual(observedBeforeFinish, cachedHash)
    XCTAssertEqual(done.link?.absoluteString, host + "/hashed")
    XCTAssertNil(done.sha256)
    ShareHTTPFixture.verify()
  }

  @MainActor func testSharingControllerSingleScanOutboxCleanupPreservesPending() throws {
    let root = try folder()
    let store = try ShareQueue(directory: root)
    let src = root.appendingPathComponent("sample.png")
    try Data([1, 2, 3, 4]).write(to: src)

    // 50 completed jobs with no staged files + 2 completed jobs with leftover staged files + 1 pending job.
    for i in 0..<50 {
      var done = ShareJob(captureID: "done-\(i)", file: src, title: "Done \(i)", settings: settings(.server))
      done.link = URL(string: "\(host)/done/\(i)")
      done.nextAttempt = nil
      try store.save(done)
    }
    var leftoverA = ShareJob(captureID: "left-a", file: src, title: "Left A", settings: settings(.server))
    leftoverA.link = URL(string: "\(host)/left-a")
    leftoverA.nextAttempt = nil
    try store.stage(leftoverA, source: src)

    var leftoverB = ShareJob(captureID: "left-b", file: src, title: "Left B", settings: settings(.server))
    leftoverB.link = URL(string: "\(host)/left-b")
    leftoverB.nextAttempt = nil
    try store.stage(leftoverB, source: src)

    let pending = ShareJob(captureID: "pending", file: src, title: "Pending", settings: settings(.server))
    try store.stage(pending, source: src)

    XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(leftoverA).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(leftoverB).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(pending).path))

    let controller = SharingController(directory: root) { _, _ in }
    XCTAssertEqual(controller.jobs.count, 53)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.file(leftoverA).path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.file(leftoverB).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: store.file(pending).path))
  }

  func testShareTransferSharedSessionGuarantees() {
    let shared = ShareTransfer.sharedSession
    XCTAssertTrue(shared === ShareTransfer.sharedSession)
    XCTAssertNil(shared.configuration.httpCookieStorage)
    XCTAssertNil(shared.configuration.urlCache)
    XCTAssertNil(shared.configuration.urlCredentialStorage)
  }
}
