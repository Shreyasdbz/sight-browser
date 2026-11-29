// SPDX-License-Identifier: MPL-2.0
import AppKit
import ApplicationServices

// The separately signed Keychain trial must also match the exact bundle chosen by its harness.
let args = CommandLine.arguments
guard args.count >= 3, let pid = Int32(args[1]),
  let app = NSRunningApplication(processIdentifier: pid), AXIsProcessTrusted()
else { exit(2) }
if app.bundleIdentifier != "org.sightbrowser.ChromiumStudy" {
  guard app.bundleIdentifier == "com.sightbrowser.Sight",
    let chosen = ProcessInfo.processInfo.environment["SIGHT_CHROMIUM_QUALIFICATION_APP"],
    let actual = app.bundleURL?.resolvingSymlinksInPath(),
    actual.lastPathComponent == "StorageQualification.app",
    actual.path == URL(fileURLWithPath: chosen).resolvingSymlinksInPath().path
  else { exit(2) }
}
let root = AXUIElementCreateApplication(pid)
func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  AXUIElementCopyAttributeValue(element, name as CFString, &value)
  return value
}
func descendants(_ element: AXUIElement, remaining: Int = 20) -> [AXUIElement] {
  guard remaining > 0 else { return [] }
  return [element] + (attr(element, "AXChildren") as? [AXUIElement] ?? []).flatMap {
    descendants($0, remaining: remaining - 1)
  }
}
func key(_ code: UInt16, _ flags: CGEventFlags = [], text: String? = nil) {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.flags = flags
    if let text {
      let units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    event.postToPid(pid)
    usleep(35_000)
  }
}
guard let window = (attr(root, "AXWindows") as? [AXUIElement])?.first else { exit(3) }
let action = args[2]
let value = args.count > 3 ? args[3] : ""
func find(_ id: String) -> AXUIElement? {
  descendants(window).first { attr($0, "AXIdentifier") as? String == id }
}

func frame(of element: AXUIElement) -> CGRect? {
  guard let origin = attr(element, "AXPosition"), let extent = attr(element, "AXSize") else { return nil }
  var point = CGPoint.zero
  var size = CGSize.zero
  guard AXValueGetValue(origin as! AXValue, .cgPoint, &point),
    AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
  return CGRect(origin: point, size: size)
}

func fixtureField(in page: AXUIElement) -> AXUIElement? {
  guard let document = descendants(page).first(where: { attr($0, "AXRole") as? String == "AXWebArea" })
  else { return nil }
  return descendants(document).first {
    attr($0, "AXRole") as? String == "AXTextField" && attr($0, "AXDescription") as? String == "Field entry"
  }
}

func clickField() -> Bool {
  guard let page = find("chromium-page-alloy"), let bounds = frame(of: page),
    let input = fixtureField(in: page), let field = frame(of: input), !field.isEmpty else { return false }
  let point = CGPoint(x: field.midX, y: field.midY)
  guard bounds.contains(point), CGPreflightPostEventAccess(), let original = CGEvent(source: nil)?.location else { return false }
  _ = app.activate(options: [])
  let deadline = Date().addingTimeInterval(2)
  while !app.isActive && Date() < deadline { usleep(30_000) }
  var hit: AXUIElement?
  var owner: pid_t = 0
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
    let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else { return false }
  defer { CGWarpMouseCursorPosition(original) }
  // Let the window server target Chromium's native child and establish its keyboard responder.
  for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left) else { return false }
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    event.post(tap: .cghidEventTap)
    usleep(50_000)
  }
  return true
}
switch action {
case "address":
  key(37, .maskCommand)
  usleep(160_000)
  key(0, .maskCommand)
  key(0, text: value)
  key(36)
case "zoom-in": key(24, .maskCommand)
case "zoom-out": key(27, .maskCommand)
case "actual-size": key(29, .maskCommand)
case "private": key(45, [.maskCommand, .maskShift])
case "close": key(13, .maskCommand)
case "quit": guard app.terminate() else { exit(4) }
case "menu-state":
  guard let menuBar = attr(root, "AXMenuBar"),
    let item = descendants(menuBar as! AXUIElement).first(where: {
      attr($0, "AXRole") as? String == "AXMenuItem" && attr($0, "AXTitle") as? String == value
    }), let enabled = attr(item, "AXEnabled") as? Bool else { exit(4) }
  print(enabled ? "enabled" : "disabled")
case "exists": guard find(value) != nil else { exit(4) }
case "accessible-document":
  guard let page = find("chromium-page-alloy"), fixtureField(in: page) != nil else { exit(4) }
case "press":
  guard let element = find(value), AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
  else { exit(4) }
case "resize":
  var size = CGSize(width: Int(value)!, height: 680)
  guard AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) == .success
  else { exit(4) }
case "edit":
  guard clickField() else { exit(4) }
  key(0, .maskCommand)
  for character in value { key(0, text: String(character)) }
default: exit(2)
}
