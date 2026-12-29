import SwiftUI

struct SharePreferences: View {
  @ObservedObject var controller: SharingController
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State var draft: ShareSettings
  @State private var connecting = false
  @State private var identifier = ""
  @State private var secret = ""
  @State private var issue: String?

  private func field(_ title: String, _ value: Binding<String>, prompt: String? = nil,
                     secure: Bool = false) -> some View {
    HStack(spacing: 8) {
      Text(title).frame(width: 145, alignment: .leading)
      Group {
        if secure {
          SecureField(title, text: value, prompt: Text(prompt ?? ""))
        } else {
          TextField(title, text: value, prompt: Text(prompt ?? ""))
        }
      }.labelsHidden().textFieldStyle(.roundedBorder)
    }
  }

  private var credentialFields: some View {
    Section {
      if draft.destination == .s3 {
        field("Access key ID", $identifier, secure: true)
        field("Secret access key", $secret, secure: true)
      } else {
        field("Personal access token", $secret, prompt: "glt_…", secure: true)
      }
      Text("Stored in Keychain. Leave blank to keep saved credentials.")
        .font(.callout).foregroundStyle(Color.secondaryInk)
      Button("Forget saved credentials", role: .destructive) {
        do {
          try controller.forget(draft)
          draft = controller.settings
          clearSecrets()
        } catch { issue = error.localizedDescription }
      }.buttonStyle(.link).foregroundStyle(Color.reviewInk)
    } header: {
      Text("Credentials")
    }
  }

  @ViewBuilder private var destinationFields: some View {
    switch draft.destination {
    case .local:
      Section {
        GeometryReader { geometry in
          VStack(spacing: 10) {
            LumadoMark(size: min(126, max(48, geometry.size.height - 98)))
            Label("Your captures stay on this Mac.", systemImage: "internaldrive")
              .font(.system(size: 20, weight: .semibold, design: .rounded))
            Text("Local only pauses pending uploads. Choose a destination for web links.")
              .foregroundStyle(Color.secondaryInk).multilineTextAlignment(.center)
              .frame(maxWidth: 340).fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .containerRelativeFrame(.vertical) { height, _ in max(148, height - 110) }
      }
    case .s3:
      Section {
        field("Endpoint", $draft.endpoint, prompt: "https://s3.us-east-1.amazonaws.com")
        field("Signing region", $draft.region)
        field("Bucket", $draft.bucket)
        field("Key prefix", $draft.prefix)
        field("Public base URL", $draft.publicBase, prompt: "https://cdn.example.com")
        Toggle("Request public-read ACL", isOn: $draft.publicACL).toggleStyle(SkyCheckbox())
        Text(ShareSettings.publicLinkNotice)
          .font(.callout).foregroundStyle(Color.secondaryInk)
      }
      credentialFields
    case .server:
      Section {
        field("Server URL", $draft.server, prompt: "https://lumado.example.com")
        HStack {
          Text("New links").frame(width: 145, alignment: .leading)
          Picker("New links", selection: $draft.isPrivate) {
            Text("Only me").tag(true)
            Text("Anyone with the link").tag(false)
          }.labelsHidden()
        }
        Text("Manage tokens, passwords, and expiry in your Lumado server’s web app.")
          .font(.callout).foregroundStyle(Color.secondaryInk)
      }
      credentialFields
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      Button("Join with an invitation or sign in…") { connecting = true }
        .buttonStyle(.link).foregroundStyle(Color.actionBlue).padding(.top, 12)
        .sheet(isPresented: $connecting) { TeamSetup(controller: controller) }
      Form {
        Section {
          Picker("Share to", selection: $draft.destination) {
            ForEach(ShareDestination.allCases, id: \.self) { target in
              Text(target.displayName).tag(target)
            }
          }.pickerStyle(.segmented)
        }
        destinationFields
      }
      .formStyle(SkyForm())
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: draft.destination)
      .onChange(of: draft.account) { clearSecrets() }
      .onChange(of: draft.destination) { clearSecrets() }
      if let issue {
        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.reviewInk)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
      }
      Divider()
      HStack {
        Button("Uploads…") { controller.showQueue() }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
        Spacer()
        Button("Cancel") {
          draft = controller.settings
          clearSecrets()
          controller.closeSettings()
        }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
        Button("Save") {
          do {
            try controller.save(
              draft, identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines),
              secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
            clearSecrets()
          } catch { issue = error.localizedDescription }
        }.buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
      }.padding()
    }
    .frame(minWidth: 510, idealWidth: 545, minHeight: 350, idealHeight: 580).lumadoStage()
    .onDisappear {
      draft = controller.settings
      clearSecrets()
    }
  }

  private func clearSecrets() {
    identifier = ""
    secret = ""
    issue = nil
  }
}

struct ShareList: View {
  @ObservedObject var controller: SharingController
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func emptyState(size: CGFloat) -> some View {
    VStack(spacing: size > 64 ? 9 : 5) {
      LumadoMark(size: size)
      Text("No uploads").font(.system(size: 20, weight: .semibold, design: .rounded))
      Text("Share a capture to track its progress and find its link here.")
        .foregroundStyle(Color.secondaryInk).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }.padding(.horizontal, 20).padding(.vertical, 6)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(controller.settings.destination.displayName).font(.headline)
        Spacer()
        Button("Sharing settings…") { controller.showSettings() }.buttonStyle(PrimaryAction())
      }.padding()
      Divider()
      if controller.jobs.isEmpty {
        ViewThatFits(in: .vertical) {
          emptyState(size: 118)
          emptyState(size: 82)
          emptyState(size: 42)
          ScrollView { emptyState(size: 42) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          let pending = controller.jobs.filter { $0.link == nil }
          if !pending.isEmpty {
            Section("Pending and failed") {
              ForEach(pending) { row($0) }
            }
          }
          let completed = controller.jobs.filter { $0.link != nil }
          if !completed.isEmpty {
            Section("Shared") {
              ForEach(completed) { row($0) }
            }
          }
        }
        .listStyle(.inset).scrollContentBackground(.hidden)
        .buttonStyle(QuietAction())
      }
      if let status = controller.issue ?? controller.message {
        Divider()
        Label(
          status, systemImage: controller.issue == nil ? "info.circle" : "exclamationmark.triangle"
        )
        .font(.callout).foregroundStyle(controller.issue == nil ? Color.secondaryInk : Color.reviewInk)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 10)
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.jobs.isEmpty)
    .frame(minWidth: 490, idealWidth: 560, maxWidth: .infinity, minHeight: 240, idealHeight: 380, maxHeight: .infinity).lumadoStage()
  }

  @ViewBuilder private func row(_ job: ShareJob) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(job.title).font(.headline).lineLimit(1).truncationMode(.tail)
        if let link = job.link {
          Link(link.absoluteString, destination: link).buttonStyle(.link).foregroundStyle(Color.actionBlue).lineLimit(1)
            .truncationMode(.middle)
        } else {
          Text(job.settings.destination == .s3 ? job.settings.bucket : job.settings.server)
            .foregroundStyle(Color.secondaryInk).lineLimit(1)
          if controller.activeID == job.id {
            HStack {
              ProgressView().controlSize(.small)
              Text(
                job.processingVersion != nil
                  ? "Processing media…"
                  : job.etags.isEmpty ? "Uploading…" : "Uploaded \(job.etags.count) parts")
            }
          } else if !controller.canRun(job) {
            Text("Paused. Restore the original sharing destination and access settings to resume.")
          } else if let issue = job.lastError {
            Text(issue).foregroundStyle(Color.reviewInk)
            if let due = job.nextAttempt {
              Text("Retry at \(due.formatted(date: .omitted, time: .standard))").foregroundStyle(
                .secondary)
            }
          } else {
            Text("Waiting").foregroundStyle(Color.secondaryInk)
          }
        }
      }
      Spacer()
      if let link = job.link {
        Button("Copy link") { controller.copyLink(link) }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
        Button {
          controller.cancel(job)
        } label: {
          Image(systemName: "xmark")
        }
        .help(
          "Remove from list and forget link for future updates. The remote file stays available."
        )
        .accessibilityLabel("Forget link")
      } else {
        if controller.activeID != job.id && controller.canRun(job) {
          Button("Retry") { controller.retry(job) }.buttonStyle(.link).foregroundStyle(Color.actionBlue)
        }
        Button("Cancel", role: .destructive) { controller.cancel(job) }
      }
    }.padding(.vertical, 6)
  }
}
