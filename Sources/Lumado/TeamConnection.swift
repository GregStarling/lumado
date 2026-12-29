import SwiftUI

/// Reuse the same invitation and session endpoints as the web app. The session
/// lives only during setup. The Mac keeps its own revocable device token.
struct TeamConnection {
  let server: String
  private let invitation: String?
  var joining: Bool { invitation != nil }
  init(_ input: String) throws {
    let url = try ShareSettings.validatedURL(
      input.trimmingCharacters(in: .whitespacesAndNewlines), allowQuery: true)
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw Problem("Check the server address.")
    }
    if parts.path == "/register", let items = parts.queryItems, items.count == 1,
      let item = items.first, item.name == "invite", let code = item.value,
      code.range(of: #"^inv_[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil
    {
      invitation = code
    } else {
      guard parts.path == "/" || parts.path.isEmpty, parts.query == nil else {
        throw Problem("Use the full Lumado invitation or just the server address.")
      }
      invitation = nil
    }
    parts.query = nil
    parts.path = ""
    guard let address = parts.url else { throw Problem("Check the server address.") }
    server = address.absoluteString
  }

  func connect(email: String, name: String, password: String) async throws -> String {
    guard !email.isEmpty, (8...256).contains(password.utf16.count), !joining || !name.isEmpty
    else { throw Problem("Enter your details and a password of 8 to 256 characters.") }
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 18
    let session = URLSession(configuration: config, delegate: ShareNoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let root = try ShareSettings.validatedURL(server).appendingPathComponent("api/v1/auth")
    func post(_ route: String, _ values: [String: String], csrf: String? = nil) async throws
      -> [String: Any]
    {
      var request = URLRequest(url: root.appendingPathComponent(route))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(server, forHTTPHeaderField: "Origin")
      request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token")
      request.httpBody = try JSONEncoder().encode(values)
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
        throw Problem(
          joining
            ? "Couldn’t join. Check the invitation or sign in with your existing account."
            : "Couldn’t sign in. Check the server and your details.")
      }
      if data.isEmpty { return [:] }
      guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw Problem("Check that this is a Lumado server.")
      }
      return result
    }
    var info = ["email": email, "password": password]
    if let invitation {
      info["display_name"] = name
      info["invite_token"] = invitation
    }
    let user = try await post(joining ? "register" : "login", info)
    guard let csrf = user["csrf"] as? String else {
      throw Problem("Check the Lumado server address.")
    }
    let device: [String: Any]
    do { device = try await post("tokens", ["name": "Lumado for Mac"], csrf: csrf) } catch {
      _ = try? await post("logout", [:], csrf: csrf)
      throw Problem(
        "Signed in, but couldn’t connect this Mac. Use the server address to sign in again.")
    }
    _ = try? await post("logout", [:], csrf: csrf)
    guard let token = device["token"] as? String, token.hasPrefix("glt_") else {
      throw Problem("Couldn’t connect this Mac. Sign in again with the server address.")
    }
    return token
  }
}

struct TeamSetup: View {
  @ObservedObject var controller: SharingController
  @Environment(\.dismiss) var dismiss
  @State private var address = ""
  @State private var name = ""
  @State private var email = ""
  @State private var password = ""
  @State private var onlyMe = true
  @State private var issue: String?
  @State private var busy = false
  var connection: TeamConnection? { try? TeamConnection(address) }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Connect to Lumado").font(.system(size: 22, weight: .semibold, design: .rounded))
      Text(
        "Paste an invitation to join a team, or enter your server address to sign in. Only use a host you trust."
      ).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
      SecureField("Invitation or https://server.example", text: $address)
        .onChange(of: address) {
          password = ""
          issue = nil
        }
      if let connection {
        Text(connection.server).font(.headline).textSelection(.enabled)
        if connection.joining { TextField("Display name", text: $name) }
        TextField("Email", text: $email)
        SecureField(
          connection.joining ? "New password, 8 or more characters" : "Password", text: $password)
        Picker("New links", selection: $onlyMe) {
          Text("Only me").tag(true)
          Text("Anyone with the link").tag(false)
        }
        Text(
          "Lumado saves device access in Keychain. The server receives your account details. Captures stay here until you choose Create link."
        ).foregroundStyle(Color.secondaryInk).font(.callout).fixedSize(horizontal: false, vertical: true)
      } else if !address.isEmpty {
        Text("Check the full invitation or HTTPS address.").foregroundStyle(Color.secondaryInk)
      }
      if let issue {
        Text(issue).foregroundStyle(Color.reviewInk).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button("Cancel") { dismiss() }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button(connection?.joining == true ? "Join and connect" : "Sign in and connect") {
          if let connection { connect(connection) }
        }.buttonStyle(PrimaryAction()).disabled(
          connection == nil || password.isEmpty || email.isEmpty)
      }
    }.disabled(busy).interactiveDismissDisabled(busy).padding(22).frame(width: 440).lumadoStage()
  }
  private func connect(_ host: TeamConnection) {
    let settings = ShareSettings(destination: .server, server: host.server, isPrivate: onlyMe)
    guard
      !controller.jobs.contains(where: { $0.settings.account == settings.account && $0.link == nil }
      )
    else {
      issue = "Finish or cancel pending uploads for this server before connecting."
      return
    }
    busy = true
    issue = nil
    Task {
      defer {
        busy = false
        password = ""
      }
      do {
        let token = try await host.connect(email: email, name: name, password: password)
        do {
          try controller.save(settings, identifier: "", secret: token)
          dismiss()
        } catch {
          issue =
            "Account ready. Sign in with the server address to retry. " + error.localizedDescription
        }
      } catch { issue = error.localizedDescription }
    }
  }
}
