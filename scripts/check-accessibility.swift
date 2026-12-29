import ApplicationServices
import Foundation

// Only inspect the isolated child created here. Never ask for authorization or
// search the desktop for existing instances. No keystrokes or pointer events.
guard AXIsProcessTrusted() else {
  fputs("Run from a host that already has Accessibility access.\n", stderr)
  exit(1)
}
let path = CommandLine.arguments.dropFirst().first ?? ".build/Lumado.app"
guard let bundle = Bundle(path: path), let executable = bundle.executableURL,
  bundle.bundleIdentifier == "app.lumado.desktop",
  bundle.object(forInfoDictionaryKey: "LumadoIsolatedFixtures") as? Bool == true
else {
  fputs("Rebuild the app first. This bundle lacks isolated fixtures.\n", stderr)
  exit(1)
}
let child = Process()
child.executableURL = executable
child.arguments = ["--accessibility-fixture"]
try child.run()
let started = ProcessInfo.processInfo.systemUptime
func finish() {
  while child.isRunning && ProcessInfo.processInfo.systemUptime - started < 16 {
    Thread.sleep(forTimeInterval: 0.05)
  }
  if child.isRunning {
    child.terminate()
    fputs("Isolated app exceeded its time limit.\n", stderr)
    exit(1)
  }
}
let app = AXUIElementCreateApplication(child.processIdentifier)
AXUIElementSetMessagingTimeout(app, 1)
func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
  var result: CFTypeRef?
  guard child.isRunning,
    AXUIElementCopyAttributeValue(item, key as CFString, &result) == .success
  else { return nil }
  return result
}
func nodes(windowTitle: String?) -> [String: AXUIElement] {
  var result = [String: AXUIElement]()
  func walk(_ item: AXUIElement, depth: Int) {
    guard depth <= 18 else { return }
    for key in ["AXDescription", "AXTitle", "AXValue"] {
      if let text = attribute(item, key) as? String, !text.isEmpty { result[text] = item }
    }
    for next in attribute(item, "AXChildren") as? [AXUIElement] ?? [] {
      walk(next, depth: depth + 1)
    }
  }
  for win in attribute(app, "AXWindows") as? [AXUIElement] ?? [] {
    if let windowTitle, attribute(win, "AXTitle") as? String != windowTitle { continue }
    walk(win, depth: 0)
  }
  return result
}
func check(_ required: [String], absent: [String] = [], press label: String? = nil,
           in windowTitle: String? = nil) throws {
  let start = Date()
  while true {
    let current = nodes(windowTitle: windowTitle)
    let missing = required.filter { current[$0] == nil }
    let unexpected = absent.filter { current[$0] != nil }
    if missing.isEmpty && unexpected.isEmpty {
      print("PASS", required.joined(separator: ", "))
      if let label {
        guard let item = current[label],
          AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        else {
          throw NSError(domain: "Unable to activate " + label, code: 1)
        }
      }
      return
    }
    if !child.isRunning || Date().timeIntervalSince(start) > 4 {
      print("Missing", missing, "unexpected", unexpected, "in", current.keys.sorted())
      throw NSError(domain: "Unexpected Lumado accessibility tree", code: 2)
    }
    Thread.sleep(forTimeInterval: 0.1)
  }
}
func verifyCheckbox(_ label: String, in windowTitle: String) throws {
  let item = nodes(windowTitle: windowTitle)[label]
  guard let item, attribute(item, "AXRole") as? String == "AXCheckBox",
    let before = attribute(item, "AXValue") as? NSNumber,
    AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
  else { throw NSError(domain: "Checkbox unavailable " + label, code: 5) }
  let start = Date()
  repeat {
    if let updated = nodes(windowTitle: windowTitle)[label],
      let after = attribute(updated, "AXValue") as? NSNumber, after != before
    {
      print("PASS changed", label, "from", before, "to", after)
      return
    }
    Thread.sleep(forTimeInterval: 0.05)
  } while Date().timeIntervalSince(start) < 1
  throw NSError(domain: "Checkbox did not change " + label, code: 6)
}

do {
  try check([
    "Set up screen access", "Open System Settings", "Request Microphone", "Request Camera",
    "Drag Lumado into Screen & System Audio Recording",
  ])
  try check([
    "Screenshot", "Annotate", "Record", "GIF", "Window", "Full Screen", "Scroll", "More",
    "Screenshot in 5 seconds",
  ], absent: ["Paste"], press: "Record", in: "Lumado Quick Capture")
  try check(["Back to Quick Capture", "System", "Microphone", "Select area…", "GIF"],
    absent: ["Frame rate"], in: "Lumado Quick Capture")
  try verifyCheckbox("Show cursor", in: "Lumado Quick Capture")
  try check(["GIF"], press: "GIF", in: "Lumado Quick Capture")
  try check(["Back to Quick Capture", "Frame rate", "Max width", "Select area…", "Record"],
    absent: ["Microphone"], press: "Back to Quick Capture", in: "Lumado Quick Capture")
  try check(["Screenshot in 5 seconds", "Your captures will appear here"],
    absent: ["Back to Quick Capture"], in: "Lumado Quick Capture")
  try check(
    [
      "Your first capture", "Your captures will appear here", "Choose a file…", "Select a region", "Try a sample", "Capture region",
      "Capture window", "Capture display", "Record screen or GIF",
      "Settings", "Uploads", "Paste",
    ], absent: ["Search captures", "Open library"], press: "Try a sample")
  try check(
    [
      "Open library", "Search captures", "Open Sample Studio (v2)", "Copy image",
      "Image markup canvas", "Share", "Compare with previous version", "Save as…", "Redact (X)",
      "Capture region", "Capture window", "Capture display", "Record screen or GIF",
    ],
    press: "Compare with previous version")
  try check(
    [
      "Version 1", "Version 2", "Copy both versions", "Copy v2 only", "Save both versions…",
      "Share both versions", "Edit current version", "Comparison exports include both versions",
    ], press: "Share both versions")
  try check(
    [
      "Share Before & After", "Copy both", "Save both…", "Done",
      "Check both versions. Spotlight only dims the background. Redact hides details.",
    ], press: "Done")
  try check(["Edit current version", "Copy v2 only"], press: "Edit current version")
  try check(["Image markup canvas", "Share", "Spotlight (F)"], press: "Spotlight (F)")
  try check(
    ["Drag around what should stay bright", "Scrolling screenshot", "Share"], press: "Share")
  try check(["Share via Mac", "Copy image", "Save file…", "Set up links…", "Done"], press: "Done")
  try check(["Review privacy"], press: "Review privacy")
  try check(
    [
      "Manual redaction", "Cancel",
      "Check for anything the on-device scan may have missed.\nSpotlight only dims the background. Redact covers details with solid blocks.",
    ], press: "Cancel")
  finish()
  guard child.terminationStatus == 0 else { exit(1) }
  print("PASS isolated Mac accessibility walkthrough")
} catch {
  finish()
  fputs("\(error)\n", stderr)
  exit(1)
}
