import SwiftUI

/// Manual checks for builds without a Sparkle feed. Only the browser opens a release page.
enum MacUpdate: Equatable {
  case checking
  case current(String)
  case available(installed: String, latest: String)
  case ahead(installed: String, latest: String)
  case unversioned(latest: String)
  case failed

  static var installedVersion: String? {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  }

  private struct Release: Decodable {
    struct Asset: Decodable {
      let name: String
      let state: String
      let size: Int
    }
    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
  }

  static func check(
    installed: String?, configuration: URLSessionConfiguration = .ephemeral
  ) async -> Self {
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForResource = 15
    let session = URLSession(configuration: configuration, delegate: ShareNoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let url = URL(string: "https://api.github.com/repos/GregStarling/lumado/releases/latest")!
    var request = URLRequest(url: url)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Lumado", forHTTPHeaderField: "User-Agent")
    do {
      let (data, response) = try await session.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .failed }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let release = try decoder.decode(Release.self, from: data)
      guard !release.draft, !release.prerelease, release.tagName.hasPrefix("v") else { return .failed }
      let latest = String(release.tagName.dropFirst())
      let version = #/[0-9]+\.[0-9]+\.[0-9]+/#
      guard latest.wholeMatch(of: version) != nil,
        release.assets.contains(where: {
          $0.name == "Lumado-\(latest).dmg" && $0.state == "uploaded" && $0.size > 0
        })
      else { return .failed }
      guard let installed, installed.wholeMatch(of: version) != nil else {
        return .unversioned(latest: latest)
      }
      switch installed.compare(latest, options: .numeric) {
      case .orderedSame: return .current(installed)
      case .orderedAscending: return .available(installed: installed, latest: latest)
      case .orderedDescending: return .ahead(installed: installed, latest: latest)
      }
    } catch {
      return .failed
    }
  }

  var releasePage: URL? {
    let releases = URL(string: "https://github.com/GregStarling/lumado/releases")!
    switch self {
    case .available(_, let latest), .unversioned(let latest):
      return releases.appendingPathComponent("tag/v" + latest)
    case .failed: return releases
    default: return nil
    }
  }
}

struct UpdateCheckView: View {
  let close: () -> Void
  @State private var status = MacUpdate.checking
  @State private var attempt = 0

  var body: some View {
    UpdateResultView(status: status, close: close) {
      status = .checking
      attempt += 1
    }
    .task(id: attempt) {
      let result = await MacUpdate.check(installed: MacUpdate.installedVersion)
      if !Task.isCancelled { status = result }
    }
  }
}

struct UpdateResultView: View {
  let status: MacUpdate
  let close: () -> Void
  let retry: () -> Void

  private var message: (title: String, detail: String) {
    switch status {
    case .checking:
      return ("Checking for updates…", "Looking for the latest Mac release on GitHub.")
    case .current(let version):
      return ("Lumado is up to date", "You’re running the latest Mac release, version \(version).")
    case .available(let installed, let latest):
      return ("Lumado \(latest) is available",
              "You have \(installed). Download Lumado-\(latest).dmg from GitHub, then quit Lumado and replace it in Applications.")
    case .ahead(let installed, let latest):
      return ("You’re ahead of the public release",
              "You have Lumado \(installed). The latest Mac release is \(latest).")
    case .unversioned(let latest):
      return ("The latest Mac release is \(latest)", "This build has no comparable release number.")
    case .failed:
      return ("Couldn’t check for updates",
              "Try again later or check the Mac releases on GitHub.")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top, spacing: 16) {
        LumadoMark(size: 56)
        VStack(alignment: .leading, spacing: 6) {
          Text(message.title).font(.system(size: 17, weight: .semibold, design: .rounded))
          Text(message.detail).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
      }
      HStack(spacing: 10) {
        if status == .checking { ProgressView().controlSize(.small) }
        Spacer()
        Button(status == .checking ? "Cancel" : "Close", action: close)
          .actionStyle(primary: status != .checking && status.releasePage == nil)
          .keyboardShortcut(.cancelAction)
        if let page = status.releasePage {
          Link(status == .failed ? "All Releases" : "View Release", destination: page)
            .actionStyle(primary: status != .failed)
        }
        if status == .failed {
          Button("Try Again", action: retry).buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
        }
      }
    }.padding(22).frame(width: 420, alignment: .leading).lumadoStage()
  }
}
