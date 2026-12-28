import AppKit
import XCTest

@testable import Lumado

final class TeamConnectionTests: XCTestCase {
  func testSeparateInvitationFromServerAndValidate() throws {
    let code = "inv_" + String(repeating: "a", count: 43)
    let join = try TeamConnection("https://example.com/register?invite=" + code)
    XCTAssertEqual(join.server, "https://example.com")
    XCTAssertTrue(join.joining)
    XCTAssertFalse(try TeamConnection(join.server).joining)
    for bad in [
      "http://example.com", "https://example.com/register?invite=bad",
      "https://example.com/register?invite=" + code + "&extra=1", "https://example.com/api/",
    ] {
      XCTAssertThrowsError(try TeamConnection(bad))
    }
  }
  #if LUMADO_TEAM_FIXTURE
    @MainActor func testInviteToViewer() async throws {
      let input = try XCTUnwrap(ProcessInfo.processInfo.environment["LUMADO_TEAM_FIXTURE"])
      let join = try TeamConnection(input)
      guard let url = URL(string: join.server), url.host == "127.0.0.1", url.scheme == "http",
        join.joining
      else {
        XCTFail("Expected isolated loopback invitation")
        return
      }
      let email = "example@example.org"
      let password = UUID().uuidString
      let token = try await join.connect(email: email, name: "Tester", password: password)
      do {
        _ = try await join.connect(email: "another@example.org", name: "Guest", password: password)
        XCTFail("Invitation was already used")
      } catch { XCTAssertTrue(error.localizedDescription.contains("invitation")) }
      let login = try TeamConnection(join.server)
      let fresh = try await login.connect(email: email, name: "", password: password)
      XCTAssertNotEqual(token, fresh)
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let s = try Studio(at: folder)
      s.addSample()
      let output = try s.delivery(XCTUnwrap(s.current), comparing: XCTUnwrap(s.previous))
      let file = folder.appendingPathComponent("Pair.png")
      let png = try Raster.encode(XCTUnwrap(output.image))
      try png.write(to: file)
      for privateLink in [true, false] {
        let settings = ShareSettings(
          destination: .server, server: login.server, isPrivate: privateLink)
        let job = ShareJob(captureID: "test", file: file, title: "Comparison", settings: settings)
        let result = try await ShareTransfer(
          job: job, file: file,
          credentials: ShareCredentials(identifier: "", secret: privateLink ? token : fresh)
        ).run()
        let location = try XCTUnwrap(result.link)
        let api = url.appendingPathComponent("api/v1/share/" + location.lastPathComponent)
        let viewer = URLSession(configuration: .ephemeral)
        let (json, response) = try await viewer.data(from: api)
        guard let http = response as? HTTPURLResponse else { return XCTFail("No viewer") }
        if privateLink {
          XCTAssertEqual(http.statusCode, 401)
        } else {
          XCTAssertEqual(http.statusCode, 200)
          let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
          let media = try XCTUnwrap(URL(string: try XCTUnwrap(obj["media_url"] as? String)))
          guard media.host == "localhost", media.port == url.port else {
            return XCTFail("Use loopback")
          }
          let (bytes, _) = try await viewer.data(from: media)
          // The server strips metadata and losslessly re-encodes the PNG with Sharp.
          // Verify the viewer gets every rendered pixel in the same position.
          let viewed = try XCTUnwrap(NSBitmapImageRep(data: bytes)?.cgImage)
          let original = try XCTUnwrap(output.image)
          XCTAssertEqual(viewed.width, original.width)
          XCTAssertEqual(viewed.height, original.height)
          func rgba(_ img: CGImage) throws -> Data {
            let ctx = try XCTUnwrap(
              CGContext(
                data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return Data(bytes: try XCTUnwrap(ctx.data), count: img.width * img.height * 4)
          }
          XCTAssertEqual(try rgba(viewed), try rgba(original))
        }
      }
    }
  #endif
}
