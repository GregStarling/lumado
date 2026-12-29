import SwiftUI

/// The countdown must leave the target app active so a menu or hover state can stay open.
@MainActor final class ScreenshotCountdown: ObservableObject {
  @Published private(set) var remaining = 5
  private var task: Task<Void, Never>?
  private var panel: NSPanel?
  private var escape: Any?
  var present: (NSPanel) -> Void = { $0.orderFrontRegardless() }
  var isRunning: Bool { task != nil }

  func start(onCancel: @escaping () -> Void, capture: @escaping () -> Void) {
    guard !isRunning else { return }
    remaining = 5
    let dismiss = { [weak self] in
      guard let self, self.isRunning else { return }
      self.cancel()
      onCancel()
    }
    let window = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.title = "Timed screenshot"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.hidesOnDeactivate = false
    window.isMovableByWindowBackground = true
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let host = NSHostingView(rootView: CountdownBar(timer: self, cancel: dismiss))
    window.contentView = host
    window.setContentSize(host.fittingSize)
    if let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      ?? NSScreen.main)?.visibleFrame {
      window.setFrameOrigin(CGPoint(x: frame.midX - window.frame.width / 2, y: frame.minY + 24))
    }
    panel = window
    present(window)
    escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 53 else { return event }
      dismiss()
      return nil
    }
    let start = ContinuousClock.now
    task = Task { [weak self] in
      for tick in 1...5 {
        do { try await Task.sleep(until: start + .seconds(tick), clock: .continuous) }
        catch { return }
        guard let self, !Task.isCancelled else { return }
        if tick < 5 {
          remaining = 5 - tick
        } else {
          cancel()
          capture()
        }
      }
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    if let escape { NSEvent.removeMonitor(escape) }
    escape = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }
}

struct CountdownBar: View {
  @ObservedObject var timer: ScreenshotCountdown
  let cancel: () -> Void
  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        Circle().stroke(Color.secondaryInk.opacity(0.18), lineWidth: 3)
        Circle().trim(from: 0, to: CGFloat(timer.remaining) / 5)
          .stroke(Color.actionBlue, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .rotationEffect(.degrees(-90))
        Text(String(timer.remaining)).monospacedDigit().font(.headline)
      }.frame(width: 30, height: 30).accessibilityHidden(true)
      Text("Screenshot").font(.headline)
        .accessibilityLabel("Screenshot in \(timer.remaining) seconds")
      Button("Cancel", action: cancel).buttonStyle(QuietAction())
    }.padding(.horizontal, 16).frame(height: 58).fixedSize().lumadoStage()
  }
}
