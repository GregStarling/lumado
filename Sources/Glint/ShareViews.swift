import SwiftUI

struct SharePreferences: View {
  @ObservedObject var controller: SharingController
  @State var draft: ShareSettings
  @State private var connecting = false
  @State private var identifier = ""
  @State private var secret = ""
  @State private var issue: String?

  private var credentialFields: some View {
    Section {
      if draft.destination == .s3 {
        SecureField("Access key ID", text: $identifier)
        SecureField("Secret access key", text: $secret)
      } else {
        SecureField("Personal access token", text: $secret, prompt: Text("glt_…"))
      }
      Text("Stored in Keychain. Leave blank to keep saved credentials.")
        .font(.callout).foregroundStyle(.secondary)
      Button("Forget saved credentials", role: .destructive) {
        do {
          try controller.forget(draft)
          draft = controller.settings
          clearSecrets()
        } catch { issue = error.localizedDescription }
      }
    } header: {
      Text("Credentials")
    }
  }

  @ViewBuilder private var destinationFields: some View {
    switch draft.destination {
    case .local:
      Section {
        Label("Your captures stay on this Mac.", systemImage: "internaldrive")
        Text("Local only pauses pending uploads. Choose a destination for web links.")
          .foregroundStyle(.secondary)
      }
    case .s3:
      Section {
        TextField(
          "Endpoint", text: $draft.endpoint, prompt: Text("https://s3.us-east-1.amazonaws.com"))
        TextField("Signing region", text: $draft.region)
        TextField("Bucket", text: $draft.bucket)
        TextField("Key prefix", text: $draft.prefix)
        TextField(
          "Public base URL", text: $draft.publicBase, prompt: Text("https://cdn.example.com"))
        Toggle("Request public-read ACL", isOn: $draft.publicACL)
        Text("Uploads create public file URLs directly in your bucket.")
          .font(.callout).foregroundStyle(.secondary)
      }
      credentialFields
    case .server:
      Section {
        TextField("Server URL", text: $draft.server, prompt: Text("https://glint.example.com"))
        Picker("New links", selection: $draft.isPrivate) {
          Text("Only me").tag(true)
          Text("Anyone with the link").tag(false)
        }
        Text("Manage tokens, passwords, and expiry in your Glint server’s web app.")
          .font(.callout).foregroundStyle(.secondary)
      }
      credentialFields
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      Button("Join with an invitation or sign in…") { connecting = true }
        .buttonStyle(.link).foregroundStyle(Color.glintAccent).padding(.top, 12)
        .sheet(isPresented: $connecting) { TeamSetup(controller: controller) }
      Form {
        Section {
          Picker("Share to", selection: $draft.destination) {
            ForEach(ShareDestination.allCases, id: \.self) { target in
              Text(target.rawValue).tag(target)
            }
          }.pickerStyle(.segmented)
        }
        destinationFields
      }
      .formStyle(.grouped)
      .onChange(of: draft.account) { clearSecrets() }
      .onChange(of: draft.destination) { clearSecrets() }
      if let issue {
        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
      }
      Divider()
      HStack {
        Button("Uploads…") { controller.showQueue() }.buttonStyle(.bordered)
        Spacer()
        Button("Cancel") {
          draft = controller.settings
          clearSecrets()
          controller.closeSettings()
        }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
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
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(.glintAccent)
    .frame(minWidth: 510, idealWidth: 545, minHeight: 350, idealHeight: 580)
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

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(controller.settings.destination.rawValue).font(.headline)
        Spacer()
        Button("Sharing settings…") { controller.showSettings() }
      }.padding()
      Divider()
      if controller.jobs.isEmpty {
        ContentUnavailableView(
          "No uploads", systemImage: "arrow.up.circle",
          description: Text("Share a capture to track its progress and return to its link here."))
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
        .listStyle(.inset)
        .buttonStyle(.bordered)
      }
      if let status = controller.issue ?? controller.message {
        Divider()
        Label(
          status, systemImage: controller.issue == nil ? "info.circle" : "exclamationmark.triangle"
        )
        .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding()
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .frame(minWidth: 490, idealWidth: 560, minHeight: 240, idealHeight: 380)
  }

  @ViewBuilder private func row(_ job: ShareJob) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(job.title).font(.headline).lineLimit(1).truncationMode(.tail)
        if let link = job.link {
          Link(link.absoluteString, destination: link).buttonStyle(.link).lineLimit(1)
            .truncationMode(.middle)
        } else {
          Text(job.settings.destination == .s3 ? job.settings.bucket : job.settings.server)
            .foregroundStyle(.secondary).lineLimit(1)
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
            Text(issue)
            if let due = job.nextAttempt {
              Text("Retry at \(due.formatted(date: .omitted, time: .standard))").foregroundStyle(
                .secondary)
            }
          } else {
            Text("Waiting").foregroundStyle(.secondary)
          }
        }
      }
      Spacer()
      if let link = job.link {
        Button("Copy link") { controller.copyLink(link) }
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
          Button("Retry") { controller.retry(job) }
        }
        Button("Cancel", role: .destructive) { controller.cancel(job) }
      }
    }.padding(.vertical, 6)
  }
}
