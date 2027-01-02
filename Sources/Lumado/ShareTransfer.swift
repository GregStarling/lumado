import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

final class ShareNoRedirect: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private struct StreamedState {
    var response: URLResponse?
    var data = Data()
    let completion: (Result<(Data, URLResponse), Error>) -> Void
  }

  private let lock = NSLock()
  private var bodyStreamFactories: [Int: () -> InputStream?] = [:]
  private var streamedTasks: [Int: StreamedState] = [:]

  var registeredBodyStreamCount: Int {
    lock.withLock { bodyStreamFactories.count }
  }

  func registerBodyStream(
    forTaskIdentifier id: Int, factory: @escaping () -> InputStream?
  ) {
    lock.withLock {
      bodyStreamFactories[id] = factory
    }
  }

  func unregisterBodyStream(forTaskIdentifier id: Int) {
    lock.withLock {
      _ = bodyStreamFactories.removeValue(forKey: id)
    }
  }

  fileprivate func registerStreamedTask(
    _ id: Int,
    bodyStreamFactory: @escaping () -> InputStream?,
    completion: @escaping (Result<(Data, URLResponse), Error>) -> Void
  ) {
    lock.withLock {
      bodyStreamFactories[id] = bodyStreamFactory
      streamedTasks[id] = StreamedState(completion: completion)
    }
  }

  fileprivate func unregisterStreamedTask(_ id: Int) {
    lock.withLock {
      bodyStreamFactories.removeValue(forKey: id)
      streamedTasks.removeValue(forKey: id)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    needNewBodyStream completionHandler: @escaping (InputStream?) -> Void
  ) {
    let factory = lock.withLock { bodyStreamFactories[task.taskIdentifier] }
    completionHandler(factory?())
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    lock.withLock {
      streamedTasks[dataTask.taskIdentifier]?.response = response
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.withLock {
      streamedTasks[dataTask.taskIdentifier]?.data.append(data)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let state = lock.withLock { () -> StreamedState? in
      bodyStreamFactories.removeValue(forKey: task.taskIdentifier)
      return streamedTasks.removeValue(forKey: task.taskIdentifier)
    }
    guard let state else { return }
    if let error {
      state.completion(.failure(error))
    } else if let response = state.response {
      state.completion(.success((state.data, response)))
    } else {
      state.completion(.failure(URLError(.badServerResponse)))
    }
  }
}

struct ShareHTTPFailure: LocalizedError {
  let code: Int
  var problem: ShareProblem {
    switch code {
    case 401, 403: return ShareProblem("HTTP \(code). Check access, region and saved credentials.")
    case 404, 410: return ShareProblem("HTTP \(code). Check the destination or start a new share.")
    case 413: return ShareProblem("This file exceeds the server’s upload limit.")
    case 422: return ShareProblem("File verification failed. Cancel and share the original again.")
    default:
      return ShareProblem(
        "Upload failed (HTTP \(code)). Check the destination.",
        retryable: [408, 425, 429].contains(code) || code >= 500)
    }
  }
  var errorDescription: String? { problem.message }
}

final class ShareFileSliceStream: InputStream {
  private var fd: Int32
  private let startOffset: Int64
  private let length: Int64
  private var pos: Int64 = 0
  private var _status: Stream.Status = .notOpen
  private var _error: Error?
  private weak var _delegate: StreamDelegate?

  init(url: URL, offset: Int64, length: Int64) throws {
    let openedFD = url.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else { return -1 }
      return Darwin.open(path, O_RDONLY | O_CLOEXEC)
    }
    guard openedFD >= 0 else { throw ShareProblem("Could not read the entire capture.") }
    self.fd = openedFD
    self.startOffset = offset
    self.length = length
    super.init(data: Data())
  }

  deinit {
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }

  override var streamStatus: Stream.Status { _status }
  override var streamError: Error? { _error }
  override var delegate: StreamDelegate? {
    get { _delegate }
    set { _delegate = newValue }
  }
  override var hasBytesAvailable: Bool { _status == .open }

  override func open() {
    guard _status == .notOpen else { return }
    _status = .open
  }

  override func close() {
    _status = .closed
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
  }

  override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
  override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
  override func property(forKey key: Stream.PropertyKey) -> Any? { nil }
  override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool { false }

  override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
    guard _status == .open, fd >= 0 else { return 0 }
    let remaining = length - pos
    if remaining <= 0 {
      _status = .atEnd
      return 0
    }
    let want = Int(min(Int64(len), remaining))
    while true {
      let n = Darwin.pread(fd, buffer, want, off_t(startOffset + pos))
      if n > 0 {
        pos += Int64(n)
        return n
      }
      if n == -1 && errno == EINTR { continue }
      _error = ShareProblem("Could not read the entire capture.")
      _status = .error
      return -1
    }
  }

  override func getBuffer(
    _ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
    length len: UnsafeMutablePointer<Int>
  ) -> Bool { false }
}

private final class ShareTaskHolder: @unchecked Sendable {
  private let lock = NSLock()
  private var task: URLSessionTask?
  private var cancelled = false

  var taskIdentifier: Int? {
    lock.withLock { task?.taskIdentifier }
  }

  func set(_ newTask: URLSessionTask) {
    let shouldCancel = lock.withLock { () -> Bool in
      task = newTask
      return cancelled
    }
    if shouldCancel { newTask.cancel() }
  }

  func cancel() {
    let active = lock.withLock { () -> URLSessionTask? in
      cancelled = true
      return task
    }
    active?.cancel()
  }
}

/// One instance per attempt. Disk and network work run off the main actor.
final class ShareTransfer {
  static let threshold = 5 * 1024 * 1024
  static let defaultPartConcurrency = 4
  static let defaultInitialPartConcurrency = 2
  static let defaultFastPartRampThreshold: TimeInterval = 8.0
  static let sharedSession: URLSession = makeSession(configuration: .ephemeral)
  private(set) var job: ShareJob
  let file: URL
  let credentials: ShareCredentials
  let maxPartConcurrency: Int
  let initialPartConcurrency: Int
  let fastPartRampThreshold: TimeInterval
  private let session: URLSession
  private let ownsSession: Bool
  private let onChange: @MainActor (ShareJob) throws -> Void
  var settings: ShareSettings { job.settings }
  var mime: String {
    UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
  }

  static func makeSession(
    configuration: URLSessionConfiguration,
    minConnectionsPerHost: Int = max(6, ShareTransfer.defaultPartConcurrency)
  ) -> URLSession {
    let config = (configuration.copy() as? URLSessionConfiguration) ?? configuration
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = max(
      config.httpMaximumConnectionsPerHost, minConnectionsPerHost)
    return URLSession(
      configuration: config, delegate: ShareNoRedirect(), delegateQueue: nil)
  }

  init(
    job: ShareJob, file: URL, credentials: ShareCredentials,
    configuration: URLSessionConfiguration? = nil,
    session: URLSession? = nil,
    maxPartConcurrency: Int = ShareTransfer.defaultPartConcurrency,
    initialPartConcurrency: Int = ShareTransfer.defaultInitialPartConcurrency,
    fastPartRampThreshold: TimeInterval = ShareTransfer.defaultFastPartRampThreshold,
    onChange: @escaping @MainActor (ShareJob) throws -> Void = { _ in }
  ) {
    self.job = job
    self.file = file
    self.credentials = credentials
    self.maxPartConcurrency = max(1, maxPartConcurrency)
    self.initialPartConcurrency = max(1, min(self.maxPartConcurrency, initialPartConcurrency))
    self.fastPartRampThreshold = fastPartRampThreshold
    self.onChange = onChange
    if let session {
      self.session = session
      self.ownsSession = false
    } else if let configuration {
      self.session = Self.makeSession(
        configuration: configuration,
        minConnectionsPerHost: max(6, self.maxPartConcurrency))
      self.ownsSession = true
    } else {
      self.session = Self.sharedSession
      self.ownsSession = false
    }
  }

  deinit {
    if ownsSession { session.invalidateAndCancel() }
  }

  func send(_ request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let holder = ShareTaskHolder()
    let (data, urlResponse): (Data, URLResponse) = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        autoreleasepool {
          let task: URLSessionTask
          if let body {
            task = session.uploadTask(with: request, from: body) { data, response, error in
              if let error {
                continuation.resume(throwing: error)
              } else if let response {
                continuation.resume(returning: (data ?? Data(), response))
              } else {
                continuation.resume(throwing: URLError(.badServerResponse))
              }
            }
          } else {
            task = session.dataTask(with: request) { data, response, error in
              if let error {
                continuation.resume(throwing: error)
              } else if let response {
                continuation.resume(returning: (data ?? Data(), response))
              } else {
                continuation.resume(throwing: URLError(.badServerResponse))
              }
            }
          }
          holder.set(task)
          task.resume()
        }
      }
    } onCancel: {
      holder.cancel()
    }
    guard let response = urlResponse as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(response.statusCode) else {
      throw ShareHTTPFailure(code: response.statusCode)
    }
    return (data, response)
  }

  func sendStreamed(
    _ request: URLRequest,
    bodyStreamFactory: @escaping () -> InputStream?
  ) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    guard let delegate = session.delegate as? ShareNoRedirect else {
      var req = request
      guard let stream = bodyStreamFactory() else {
        throw ShareProblem("Could not read the entire capture.")
      }
      req.httpBodyStream = stream
      return try await send(req, body: nil)
    }
    let holder = ShareTaskHolder()
    defer {
      if let id = holder.taskIdentifier {
        delegate.unregisterStreamedTask(id)
      }
    }
    let (data, urlResponse): (Data, URLResponse) = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        autoreleasepool {
          var streamedRequest = request
          streamedRequest.httpBody = nil
          streamedRequest.httpBodyStream = nil
          let task = session.uploadTask(withStreamedRequest: streamedRequest)
          delegate.registerStreamedTask(
            task.taskIdentifier,
            bodyStreamFactory: bodyStreamFactory
          ) { result in
            switch result {
            case .success(let pair): continuation.resume(returning: pair)
            case .failure(let error): continuation.resume(throwing: error)
            }
          }
          holder.set(task)
          task.resume()
        }
      }
    } onCancel: {
      holder.cancel()
    }
    guard let response = urlResponse as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(response.statusCode) else {
      throw ShareHTTPFailure(code: response.statusCode)
    }
    return (data, response)
  }

  func update(_ mutate: (inout ShareJob) -> Void) async throws {
    try Task.checkCancellation()
    mutate(&job)
    try await onChange(job)
  }

  func run() async throws -> ShareJob {
    let uploaded = try await upload()
    if uploaded.link == nil, uploaded.processingVersion != nil {
      return try await pollReady()
    }
    return uploaded
  }

  /// Uploads bytes to the destination. For Lumado server uploads that enter asynchronous
  /// media processing, returns immediately after persisting `itemID`, `processingVersion`,
  /// and `processingURL` so callers can release upload capacity before calling `pollReady()`.
  func upload() async throws -> ShareJob {
    try settings.validate()
    if settings.destination == .server,
      job.itemID != nil, job.processingVersion != nil, job.processingURL != nil
    {
      return job
    }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let size = Int(try handle.seekToEnd())
    guard size > 0 else { throw ShareProblem("An empty file cannot be shared.") }
    try handle.seek(toOffset: 0)
    do {
      switch settings.destination {
      case .local: throw ShareProblem("Select a sharing destination first.")
      case .s3: try await uploadObject(handle, size)
      case .server: try await uploadServerBody(handle, size)
      }
      return job
    } catch let e as ShareHTTPFailure { throw e.problem }
  }

  /// Polls Lumado server readiness until the submitted version is live or fails.
  func pollReady() async throws -> ShareJob {
    try settings.validate()
    guard settings.destination == .server,
      let id = job.itemID, let version = job.processingVersion, let address = job.processingURL
    else {
      return job
    }
    do {
      try await awaitReady(id, version: version, url: address)
      return job
    } catch let e as ShareHTTPFailure { throw e.problem }
  }

  private func readExact(
    fd: Int32, into dst: UnsafeMutableRawPointer, count: Int, offset: Int64
  ) throws {
    var total = 0
    while total < count {
      let n = Darwin.pread(fd, dst.advanced(by: total), count - total, off_t(offset + Int64(total)))
      if n > 0 {
        total += n
      } else if n == -1 && errno == EINTR {
        continue
      } else {
        throw ShareProblem("Could not read the entire capture.")
      }
    }
  }

  func hashRange(fd: Int32, offset startOffset: Int64, length: Int64, bufferSize: Int = 256 * 1024)
    throws -> String
  {
    let chunkCap = max(4096, min(bufferSize, Int(max(1, length))))
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkCap, alignment: 4096)
    defer { buffer.deallocate() }
    var hasher = SHA256()
    var remaining = length
    var offset = startOffset
    while remaining > 0 {
      try Task.checkCancellation()
      let want = Int(min(Int64(chunkCap), remaining))
      let n = Darwin.pread(fd, buffer, want, off_t(offset))
      if n > 0 {
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
        offset += Int64(n)
        remaining -= Int64(n)
      } else if n == -1 && errno == EINTR {
        continue
      } else {
        throw ShareProblem("Could not read the entire capture.")
      }
    }
    return hasher.finalize().shareHex
  }

  func hashFile(_ handle: FileHandle, size: Int) throws -> String {
    try hashRange(fd: handle.fileDescriptor, offset: 0, length: Int64(size), bufferSize: 1024 * 1024)
  }

  func chunk(_ number: Int, _ handle: FileHandle, _ size: Int) throws -> Data {
    guard number > 0, number <= 1 + (size - 1) / job.partSize else {
      throw ShareProblem("The server requested an invalid part.")
    }
    let offset = Int64(number - 1) * Int64(job.partSize)
    let length = min(size - Int(offset), job.partSize)
    var data = Data(count: length)
    try data.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress else {
        throw ShareProblem("Could not read the entire capture.")
      }
      try readExact(fd: handle.fileDescriptor, into: base, count: length, offset: offset)
    }
    return data
  }

  func extractETag(_ response: HTTPURLResponse, number: Int) throws -> String {
    guard let tag = response.value(forHTTPHeaderField: "ETag"), !tag.isEmpty else {
      throw ShareProblem("The destination returned no ETag for part \(number).")
    }
    return tag
  }

  func saveETagValue(_ tag: String, number: Int) async throws {
    try await update { $0.etags[number] = tag }
  }

  func saveETag(_ response: HTTPURLResponse, number: Int) async throws {
    let tag = try extractETag(response, number: number)
    try await saveETagValue(tag, number: number)
  }

  /// Uploads multipart parts with gentle adaptive concurrency: starts at `initialPartConcurrency`
  /// (default 2) and ramps to `maxPartConcurrency` (default 4) once a part completes faster than
  /// `fastPartRampThreshold` (default 8.0 s, >= ~5 Mbps/stream), staying at 2 on slow cellular links.
  @discardableResult
  func uploadPartsConcurrently<Part: Sendable>(
    _ parts: [Part],
    startingConcurrency: Int? = nil,
    partNumber: @escaping @Sendable (Part) -> Int,
    upload: @escaping @Sendable (Part) async throws -> String
  ) async throws -> Int {
    guard !parts.isEmpty else { return startingConcurrency ?? initialPartConcurrency }
    let maxLimit = max(1, min(maxPartConcurrency, parts.count))
    let startLimit = startingConcurrency ?? initialPartConcurrency
    var targetConcurrency = max(1, min(startLimit, maxLimit))
    let rampThreshold = fastPartRampThreshold
    try await withThrowingTaskGroup(of: (Int, String, TimeInterval).self) { group in
      var nextIndex = 0
      var inFlight = 0
      func fill() {
        while inFlight < targetConcurrency && nextIndex < parts.count {
          let part = parts[nextIndex]
          nextIndex += 1
          inFlight += 1
          group.addTask {
            try Task.checkCancellation()
            let started = ContinuousClock.now
            let tag = try await upload(part)
            let elapsed = started.duration(to: .now)
            let seconds =
              Double(elapsed.components.seconds)
              + Double(elapsed.components.attoseconds) / 1e18
            return (partNumber(part), tag, seconds)
          }
        }
      }
      fill()
      while let (number, tag, elapsedSeconds) = try await group.next() {
        inFlight -= 1
        try await saveETagValue(tag, number: number)
        if targetConcurrency < maxLimit && elapsedSeconds < rampThreshold {
          targetConcurrency = maxLimit
        }
        fill()
      }
    }
    return targetConcurrency
  }

  func finish(url: URL, item: String?) async throws {
    try await update {
      $0.link = url
      $0.processingVersion = nil
      $0.processingURL = nil
      $0.itemID = item
      $0.nextAttempt = nil
      $0.lastError = nil
      $0.uploadID = nil
      $0.sha256 = nil
      $0.etags.removeAll()
    }
  }
}

extension ShareTransfer {
  fileprivate typealias JSON = [String: Any]

  fileprivate func api(
    _ path: String, version: Int? = nil, payload: JSON? = nil, form: (String, Data)? = nil
  ) async throws -> JSON {
    let base = try ShareSettings.validatedURL(settings.server)
    var request = URLRequest(url: base.appendingPathComponent("api/v1/" + path))
    if let version {
      request.url = request.url?.appending(queryItems: [
        URLQueryItem(name: "version", value: String(version))
      ])
    }
    request.setValue("Bearer " + credentials.secret, forHTTPHeaderField: "Authorization")
    var body: Data?
    if let form {
      request.setValue(
        "multipart/form-data; boundary=" + form.0, forHTTPHeaderField: "Content-Type")
      body = form.1
    } else if let payload {
      body = try JSONSerialization.data(withJSONObject: payload)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    if body != nil {
      request.httpMethod = "POST"
      request.setValue(job.id.uuidString, forHTTPHeaderField: "Idempotency-Key")
    }
    let (data, _) = try await send(request, body: body)
    guard let result = try JSONSerialization.jsonObject(with: data) as? JSON else {
      throw ShareProblem("The server returned an unexpected response.")
    }
    return result
  }

  fileprivate func uploadServerBody(_ handle: FileHandle, _ size: Int) async throws {
    let digest: String
    if let cached = job.sha256, cached.count == 64 {
      digest = cached
    } else {
      digest = try hashFile(handle, size: size)
      try await update { $0.sha256 = digest }
    }
    let visibility = settings.isPrivate ? "private" : "public"
    let response: JSON
    if size < Self.threshold {
      let boundary = "lumado-" + UUID().uuidString
      var body = Data()
      var fields = ["sha256": digest]
      if job.itemID == nil {
        fields["title"] = job.title
        fields["visibility"] = visibility
      }
      for (key, value) in fields {
        body.append(
          Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
              .utf8))
      }
      body.append(
        Data(
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(job.stagedName)\"\r\nContent-Type: \(mime)\r\n\r\n"
            .utf8))
      body.append(try chunk(1, handle, size))
      body.append(Data("\r\n--\(boundary)--\r\n".utf8))
      let path = job.itemID.map { "items/\($0)/versions" } ?? "items"
      response = try await api(path, form: (boundary, body))
    } else {
      response = try await multipartServer(handle, size, visibility, digest)
    }
    let item = response["item"] as? JSON ?? response
    guard let address = item["share_url"] as? String, let id = item["id"] as? String,
      id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil
    else {
      throw ShareProblem("The server did not return an item and a share link.")
    }
    let url = try ShareSettings.validatedURL(address)
    if let version = item["version_no"] as? Int {
      try await update {
        $0.itemID = id
        $0.processingURL = url
        $0.processingVersion = version
      }
    } else {
      guard item["status"] as? String == "ready" else {
        throw ShareProblem(
          "The server did not confirm this version. Update your Lumado server and retry.")
      }
      try await finish(url: url, item: id)
    }
  }

  fileprivate func awaitReady(_ id: String, version: Int, url: URL) async throws {
    for attempt in 0..<20 {
      if attempt > 0 { try await Task.sleep(for: .milliseconds(min(2000, 250 * attempt))) }
      let status = try await api("items/\(id)", version: version)
      guard status["version_no"] as? Int == version, status["id"] as? String == id else {
        throw ShareProblem("Lumado could not confirm which version is live. Check your server.")
      }
      switch status["status"] as? String {
      case "ready":
        guard status["current_version"] as? Int == version else {
          throw ShareProblem(
            "This version is no longer current. Open your server to review the newer version.")
        }
        try await finish(url: url, item: id)
        return
      case "failed":
        throw ShareProblem(
          "The server could not process this file. Cancel this upload and share a corrected copy.")
      case "pending", "processing": continue
      default: throw ShareProblem("Unexpected processing status. Check your Lumado server.")
      }
    }
    throw ShareProblem("Still processing on the server. Lumado will check again.", retryable: true)
  }

  fileprivate func multipartServer(
    _ handle: FileHandle, _ size: Int, _ visibility: String, _ digest: String
  ) async throws -> JSON {
    var info: JSON
    if let id = job.uploadID {
      info = try await api("uploads/\(id)")
    } else {
      var payload: JSON = [
        "title": job.title, "filename": job.stagedName, "size_bytes": size,
        "mime_type": mime, "visibility": visibility,
      ]
      if let id = job.itemID { payload["item_id"] = id }
      info = try await api("uploads", payload: payload)
      if info["item"] != nil { return info }
      guard let id = info["upload_id"] as? String,
        id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
        let length = info["part_size"] as? Int, length > 0, length <= 128 * 1024 * 1024
      else {
        throw ShareProblem("Invalid multipart session.")
      }
      try await update {
        $0.uploadID = id
        $0.partSize = length
      }
    }
    guard let id = job.uploadID else { throw ShareProblem("Missing upload session.") }
    let count = (size - 1) / job.partSize + 1
    let base = try ShareSettings.validatedURL(settings.server)
    var partConcurrency = initialPartConcurrency
    let sourceURL = self.file
    while true {
      if info["item"] != nil { return info }
      // Object storage may have finalized the file before the server committed.
      // In that case no ETags remain, but the server still verifies our digest.
      if let stored = info["completed_parts"] as? [Int], stored.count == count,
        Set(stored) == Set(1...count), (info["next_parts"] as? [JSON])?.isEmpty == true,
        (info["completed_part_etags"] as? [JSON])?.isEmpty == true
      {
        return try await api("uploads/\(id)/complete", payload: ["sha256": digest])
      }
      if let completed = info["completed_part_etags"] as? [JSON] {
        var values: [Int: String] = [:]
        for pair in completed {
          if let num = pair["part_number"] as? Int, let tag = pair["etag"] as? String,
            (1...count).contains(num)
          {
            values[num] = tag
          }
        }
        try await update { $0.etags = values }
      }
      if job.etags.count == count { break }
      let before = job.etags.count
      let parts = (info["next_parts"] ?? info["parts"]) as? [JSON] ?? []
      var pendingParts: [(number: Int, offset: Int64, length: Int64, request: URLRequest)] = []
      var seenNumbers = Set<Int>()
      for part in parts {
        guard let num = part["part_number"] as? Int, let text = part["url"] as? String,
          let absolute = URL(string: text, relativeTo: base)?.absoluteURL
        else {
          throw ShareProblem("Invalid part destination.")
        }
        if job.etags[num] != nil || !seenNumbers.insert(num).inserted { continue }
        guard num > 0, num <= count else {
          throw ShareProblem("The server requested an invalid part.")
        }
        let offset = Int64(num - 1) * Int64(job.partSize)
        let length = Int64(min(size - Int(offset), job.partSize))
        let url = try ShareSettings.validatedURL(absolute.absoluteString, allowQuery: true)
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(String(length), forHTTPHeaderField: "Content-Length")
        let localPart = base.appendingPathComponent("api/v1/uploads/\(id)/parts/\(num)")
        if url == localPart {
          req.setValue("Bearer " + credentials.secret, forHTTPHeaderField: "Authorization")
        }
        pendingParts.append((number: num, offset: offset, length: length, request: req))
      }
      if !pendingParts.isEmpty {
        partConcurrency = try await uploadPartsConcurrently(
          pendingParts,
          startingConcurrency: partConcurrency,
          partNumber: { $0.number }
        ) { [self] part in
          let (_, res) = try await self.sendStreamed(part.request) {
            try? ShareFileSliceStream(url: sourceURL, offset: part.offset, length: part.length)
          }
          return try self.extractETag(res, number: part.number)
        }
      }
      guard job.etags.count > before else {
        throw ShareProblem("Server returned no remaining parts. Retry to refresh the session.")
      }
      if job.etags.count == count { break }
      info = try await api("uploads/\(id)")
    }
    let parts: [JSON] = job.etags.keys.sorted().map { ["part_number": $0, "etag": job.etags[$0]!] }
    return try await api("uploads/\(id)/complete", payload: ["sha256": digest, "parts": parts])
  }
}
