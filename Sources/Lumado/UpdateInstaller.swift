#if canImport(Sparkle)
  import AppKit
  import Sparkle

  /// Keep Sparkle's download, cancellation, verification and install UI. A single
  /// explicit Update choice authorizes the relaunch for this attempt only.
  @MainActor
  class LumadoUpdateDriver: SPUStandardUserDriver {
    var canRelaunch: () -> Bool = { false }
    var present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    var feedUnavailable: (() -> Void)?
    private var checkingFeed = false
    private var approved = false

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
      checkingFeed = true
      super.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
      let failure = error as NSError
      // Older releases have no appcast. Only fall back to the read-only lookup
      // on a feed download failure, never on signature or installer errors.
      if checkingFeed, failure.domain == SUSparkleErrorDomain,
        failure.code == SUError.downloadError.rawValue, let feedUnavailable
      {
        dismissUpdateInstallation()
        acknowledgement()
        feedUnavailable()
        return
      }
      super.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    override func showUpdateFound(
      with item: SUAppcastItem, state: SPUUserUpdateState,
      reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
      checkingFeed = false
      approved = false
      guard state.userInitiated, item.signingValidationStatus == .succeeded else {
        reply(.dismiss)
        return
      }
      if item.isInformationOnlyUpdate {
        super.showUpdateFound(with: item, state: state, reply: reply)
        return
      }
      super.dismissUpdateInstallation()
      offer(version: item.displayVersionString, reply: reply)
    }

    func offer(version: String, reply: (SPUUserUpdateChoice) -> Void) {
      guard canRelaunch() else {
        reply(.dismiss)
        explainDelay()
        return
      }
      let alert = NSAlert()
      alert.messageText = "Lumado \(version) is available"
      alert.informativeText = "Lumado will download the update, install it and reopen automatically."
      alert.addButton(withTitle: "Update")
      alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
      approved = present(alert) == .alertFirstButtonReturn
      reply(approved ? .install : .dismiss)
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
      let authorized = approved
      approved = false
      // At this stage .dismiss still installs on quit. Use .skip to cancel.
      guard authorized, canRelaunch() else {
        reply(.skip)
        if authorized { explainDelay() }
        return
      }
      reply(.install)
    }

    override func dismissUpdateInstallation() {
      checkingFeed = false
      approved = false
      super.dismissUpdateInstallation()
    }

    private func explainDelay() {
      let alert = NSAlert()
      alert.messageText = "Finish your capture or export first"
      alert.informativeText = "When you’re done, choose Check for Updates again."
      _ = present(alert)
    }
  }
#endif
