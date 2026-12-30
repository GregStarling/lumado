import AppKit
import Carbon.HIToolbox

/// The picker uses bottom-left display fractions, AppKit hit-tests in screen
/// points and Quartz delivers wheel events relative to the top-left display.
struct ScrollTarget {
  let center: CGPoint
  let location: CGPoint
  let step: Int32

  init(selection: CGRect, screen: CGRect, display: CGRect) {
    center = screen.point(CGPoint(x: selection.midX, y: selection.midY))
    location = display.point(CGPoint(x: selection.midX, y: 1 - selection.midY))
    // Leave enough overlap for ScrollJoin, including on Retina displays.
    step = max(1, Int32((selection.height * screen.height * 0.4).rounded()))
  }

  func wheel(delta: Int32) -> CGEvent? {
    let event = CGEvent(
      scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -delta, wheel2: 0,
      wheel3: 0)
    event?.location = location
    event?.flags = []
    return event
  }

  func wheel() -> CGEvent? { wheel(delta: step) }

  /// Split one scroll step into short ticks that sum to the exact same distance
  /// so the page visibly glides down instead of jumping in one frame.
  static func smoothDeltas(total: Int32, chunks: Int = 6) -> [Int32] {
    guard total > 0 else { return [] }
    let count = max(1, min(chunks, Int(total)))
    let base = total / Int32(count)
    let remainder = Int(total % Int32(count))
    return (0..<count).map { index in base + (index < remainder ? 1 : 0) }
  }
}

@MainActor struct ScrollDriver {
  var allowed: () -> Bool = CGPreflightPostEventAccess
  var requestAccess: () -> Void = {
    if !CGRequestPostEventAccess(),
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(url)
    }
  }
  let onTarget: () -> Bool
  var inputBusy: () -> Bool = { false }
  let advance: () -> Bool
  var cancel: () -> Void = {}

  @MainActor private final class GlideState {
    var task: Task<Void, Never>?
    func stop() {
      task?.cancel()
      task = nil
    }
  }

  static func live(screen: NSScreen, region: Region, windows: Set<Int>) -> Self? {
    let bounds = CGDisplayBounds(region.display)
    let target = ScrollTarget(selection: region.rect, screen: screen.frame, display: bounds)
    func windowAtCenter() -> Int {
      NSWindow.windowNumber(at: target.center, belowWindowWithWindowNumber: 0)
    }
    func isBusy() -> Bool {
      NSEvent.pressedMouseButtons != 0
        || !NSEvent.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty
    }
    let window = windowAtCenter()
    guard windows.contains(window) else { return nil }
    let glide = GlideState()
    return Self(
      onTarget: { CGDisplayBounds(region.display) == bounds && windowAtCenter() == window },
      inputBusy: isBusy,
      advance: {
        glide.stop()
        let deltas = ScrollTarget.smoothDeltas(total: target.step, chunks: 6)
        guard let first = deltas.first, let event = target.wheel(delta: first) else { return false }
        event.post(tap: .cgSessionEventTap)
        let rest = Array(deltas.dropFirst())
        if !rest.isEmpty {
          glide.task = Task { @MainActor in
            for delta in rest {
              try? await Task.sleep(for: .milliseconds(16))
              guard !Task.isCancelled, CGDisplayBounds(region.display) == bounds,
                windowAtCenter() == window, !isBusy()
              else { break }
              target.wheel(delta: delta)?.post(tap: .cgSessionEventTap)
            }
            glide.task = nil
          }
        }
        return true
      },
      cancel: { glide.stop() })
  }
}

/// The page can have keyboard focus. Reserve only Escape for the duration
/// of the capture without monitoring keystrokes in other applications.
@MainActor final class ScrollEscape {
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var local: Any?
  private let cancel: () -> Void

  init(cancel: @escaping () -> Void) {
    self.cancel = cancel
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, pointer in
        guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x5343_524C
        else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<ScrollEscape>.fromOpaque(pointer).takeUnretainedValue()
        MainActor.assumeIsolated { owner.cancel() }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    if handler != nil {
      RegisterEventHotKey(
        UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x5343_524C, id: 1),
        GetApplicationEventTarget(), 0, &hotKey)
    }
    if hotKey == nil {
      local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.keyCode == kVK_Escape else { return event }
        cancel()
        return nil
      }
    }
  }

  deinit {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    if let handler { RemoveEventHandler(handler) }
    if let local { NSEvent.removeMonitor(local) }
  }
}
