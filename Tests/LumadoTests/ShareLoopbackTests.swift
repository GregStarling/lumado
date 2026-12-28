// Explicit opt-in, disposable localhost fixtures only. See docs/sharing.md.
#if LUMADO_LOOPBACK
import Foundation
import XCTest
@testable import Lumado

final class ShareLoopbackTests: XCTestCase {
    enum FixtureError: Error { case invalidConfiguration }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor func testDirectS3() async throws {
        guard let endpoint = ProcessInfo.processInfo.environment["LUMADO_TEST_PUBLIC_S3"],
              let url = URLComponents(string: endpoint), url.scheme == "http", url.host == "127.0.0.1",
              let port = url.port, let id = url.user, let key = url.password else {
            throw FixtureError.invalidConfiguration
        }
        var config = ShareSettings()
        config.destination = .s3
        config.bucket = String(url.path.dropFirst())
        config.endpoint = "http://127.0.0.1:\(port)"
        config.publicBase = config.endpoint + "/" + config.bucket
        config.prefix = "lumado/{yyyy}/{mm}/Synthetic captures +/"
        let credentials = ShareCredentials(identifier: id, secret: key)
        try await checkUploads(config: config, credentials: credentials)
    }

    @MainActor func testLumadoAPI() async throws {
        guard let port = Int(ProcessInfo.processInfo.environment["LUMADO_TEST_SERVER_PORT"] ?? ""),
              (1024..<65536).contains(port),
              let token = ProcessInfo.processInfo.environment["LUMADO_TEST_FIXTURE_TOKEN"] else {
            throw FixtureError.invalidConfiguration
        }
        var config = ShareSettings()
        config.destination = .server
        config.server = "http://127.0.0.1:\(port)"
        config.isPrivate = false
        try await checkUploads(config: config, credentials: ShareCredentials(identifier: "", secret: token))
    }

    @MainActor private func checkUploads(config: ShareSettings, credentials: ShareCredentials) async throws {
        let root = try folder()
        let source = root.appendingPathComponent("fixture.bin")
        var firstLink: URL?
        var firstItem: String?
        let sizes = [125, ShareTransfer.threshold, 16 * 1024 * 1024 + 7, 127, 52 * 1024 * 1024]
        for size in sizes {
            let data = Data(repeating: UInt8(size % 251), count: size)
            try data.write(to: source, options: .atomic)
            let job = ShareJob(captureID: UUID().uuidString, file: source, title: "Synthetic fixture",
                               settings: config, itemID: firstItem, groupID: "demo")
            let interrupt = size > ShareTransfer.threshold
            let result: ShareJob
            let start = Date()
            do {
                let queue = try ShareQueue(directory: root)
                try queue.stage(job, source: source)
                let transfer = ShareTransfer(job: job, file: queue.file(job), credentials: credentials) { current in
                    try queue.save(current)
                    if interrupt && current.etags.count == 1 { throw CancellationError() }
                }
                result = try await transfer.run()
                XCTAssertFalse(interrupt)
            } catch is CancellationError {
                let reopened = try ShareQueue(directory: root)
                let saved = try XCTUnwrap(try reopened.all().first)
                XCTAssertEqual(saved.id, job.id)
                XCTAssertEqual(saved.etags.count, 1)
                let retry = ShareTransfer(job: saved, file: reopened.file(saved), credentials: credentials)
                result = try await retry.run()
            }
            let url = try XCTUnwrap(result.link)
            print("Loopback \(size) bytes, interrupted \(interrupt), link in \(Date().timeIntervalSince(start))s")
            XCTAssertEqual(url.host, "127.0.0.1")
            switch config.destination {
            case .s3:
                let (served, _) = try await URLSession(configuration: .ephemeral).data(from: url)
                XCTAssertEqual(served, data)
            case .server:
                let id = try XCTUnwrap(result.itemID)
                if let firstLink {
                    XCTAssertEqual(url, firstLink)
                    XCTAssertEqual(id, firstItem)
                } else {
                    firstLink = url
                    firstItem = id
                }
            case .local: XCTFail("Expected remote upload")
            }
        }
    }
}
#endif
