// SPDX-License-Identifier: MPL-2.0
import AppKit
import ApplicationServices
import CoreServices

// The harness registers this copy as the sole viewer of a newly generated fixture extension.
// Observe only opens of files inside that run and exit without reading their contents.
if Bundle.main.bundleIdentifier?.hasPrefix("org.sightbrowser.downloadfixture.") == true {
  final class OpenObserver: NSObject, NSApplicationDelegate {
    func application(_ app: NSApplication, open urls: [URL]) {
      let root = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
      if urls.contains(where: { $0.resolvingSymlinksInPath().deletingLastPathComponent().path == root.path }) {
        FileManager.default.createFile(atPath: root.appendingPathComponent("open-observed").path, contents: Data())
      }
      app.terminate(nil)
    }
  }
  let observer = OpenObserver()
  let application = NSApplication.shared
  application.delegate = observer
  application.run()
  exit(0)
}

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

func click(_ element: AXUIElement, in page: AXUIElement, flags: CGEventFlags = []) -> Bool {
  guard let bounds = frame(of: page), let target = frame(of: element), !target.isEmpty else { return false }
  let point = CGPoint(x: target.midX, y: target.midY)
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
    event.flags = flags
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    event.post(tap: .cghidEventTap)
    usleep(50_000)
  }
  return true
}

func hasText(_ element: AXUIElement, _ text: String) -> Bool {
  ["AXValue", "AXDescription", "AXTitle"].contains { attr(element, $0) as? String == text }
}

func savePanel() -> AXUIElement? {
  (attr(window, "AXChildren") as? [AXUIElement] ?? []).first {
    attr($0, "AXIdentifier") as? String == "save-panel"
  }
}

// Read only the chrome of the file chooser. Its sidebar and file listings are outside this fixture.
func panelControls(_ element: AXUIElement) -> [AXUIElement] {
  let role = attr(element, "AXRole") as? String ?? ""
  guard !["AXScrollArea", "AXBrowser", "AXOutline", "AXTable"].contains(role) else { return [] }
  return [element] + (attr(element, "AXChildren") as? [AXUIElement] ?? []).flatMap(panelControls)
}

func panelKey(_ code: UInt16, _ modifiers: CGEventFlags = [], text: String? = nil) -> Bool {
  // The window server routes sheet shortcuts to the remote AppKit file-panel service.
  for down in [true, false] {
    guard CGPreflightPostEventAccess(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      savePanel() != nil, let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
    else { return false }
    event.flags = modifiers
    if let text {
      let units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    event.post(tap: .cghidEventTap)
    usleep(50_000)
  }
  return true
}

func chooseDownload(_ name: String) -> Bool {
  guard let raw = ProcessInfo.processInfo.environment["SIGHT_DOWNLOAD_TEST_DIR"],
    let panel = savePanel(), !name.isEmpty, !name.contains("/"), name != ".", name != ".."
  else { return false }
  let directory = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
  guard directory.lastPathComponent.hasPrefix("sight-download-fixture-") else { return false }
  func inDestination() -> Bool {
    panelControls(panel).contains {
      attr($0, "AXIdentifier") as? String == "where popup" && hasText($0, directory.lastPathComponent)
    }
  }
  if !inDestination() {
    _ = app.activate(options: [])
    let deadline = Date().addingTimeInterval(2)
    while !app.isActive && Date() < deadline { usleep(40_000) }
    guard panelKey(5, [.maskCommand, .maskShift]) else { return false }
    let opened = Date().addingTimeInterval(3)
    while !panelControls(panel).contains(where: { attr($0, "AXIdentifier") as? String == "PathTextField" }) {
      guard Date() < opened else { return false }
      usleep(65_000)
    }
    guard panelKey(0, .maskCommand), panelKey(0, text: directory.path) else { return false }
    usleep(350_000)
    guard panelKey(36) else { return false }
  }
  let ready = Date().addingTimeInterval(4)
  while !inDestination() {
    guard Date() < ready else { return false }
    usleep(80_000)
  }
  let elements = panelControls(panel)
  guard let field = elements.first(where: { attr($0, "AXIdentifier") as? String == "saveAsNameTextField" }),
    let save = elements.first(where: { attr($0, "AXIdentifier") as? String == "OKButton" }),
    AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, name as CFString) == .success,
    hasText(field, name) else { return false }
  let result = AXUIElementPerformAction(save, kAXPressAction as CFString)
  // AppKit may wait on its nested Replace alert before acknowledging AXPress.
  return result == .success || panelControls(panel).contains { hasText($0, "Replace") }
}

switch action {
case "address":
  key(37, .maskCommand)
  usleep(160_000)
  key(0, .maskCommand)
  key(0, text: value)
  key(36)
case "page-key": key(6, text: "z")
case "recent-forward": key(48, .maskControl)
case "recent-release":
  let controlKey: CGKeyCode = value == "remapped" ? 57 : 59
  guard let event = CGEvent(keyboardEventSource: nil, virtualKey: controlKey, keyDown: false) else { exit(4) }
  event.type = .flagsChanged
  event.flags = []
  event.postToPid(pid)
case "address-is":
  guard let address = find("address"), attr(address, "AXValue") as? String == value else { exit(4) }
case "zoom-in": key(24, .maskCommand)
case "zoom-out": key(27, .maskCommand)
case "actual-size": key(29, .maskCommand)
case "palette-open": key(40, .maskCommand)
case "palette-query":
  guard find("palette-query") != nil else { exit(4) }
  key(0, .maskCommand)
  key(0, text: value)
case "palette-rows":
  for row in descendants(window) where attr(row, "AXIdentifier") as? String == "palette-result" {
    print(attr(row, "AXDescription") as? String ?? attr(row, "AXTitle") as? String ?? "")
  }
case "find-open": key(3, .maskCommand)
case "find-type", "find-type-and-next":
  guard let field = find("find-in-page"), attr(field, "AXFocused") as? Bool == true else { exit(4) }
  key(0, .maskCommand)
  if value.isEmpty { key(51) } else { key(0, text: value) }
  if action == "find-type-and-next" { key(36) }
case "find-submit": key(36)
case "find-submit-backwards": key(36, .maskShift)
case "find-toggle-case": key(8, [.maskAlternate, .maskCommand])
case "find-escape": key(53)
case "find-result":
  guard let result = find("find-result"), hasText(result, value) else { exit(4) }
case "find-empty":
  guard let field = find("find-in-page"), attr(field, "AXValue") as? String == "" else { exit(4) }
case "find-focused":
  guard let field = find(value), attr(field, "AXFocused") as? Bool == true else { exit(4) }
case "find-next": key(5, .maskCommand)
case "find-previous": key(5, [.maskCommand, .maskShift])
case "find-pasteboard-generation": print(NSPasteboard(name: .find).changeCount)
case "find-split":
  guard let bar = attr(root, "AXMenuBar"), let menu = descendants(bar as! AXUIElement).first(where: {
    attr($0, "AXRole") as? String == "AXMenuItem" && attr($0, "AXTitle") as? String == "Split Tab With"
  }), let tab = descendants(menu).first(where: {
    attr($0, "AXRole") as? String == "AXMenuItem" && attr($0, "AXTitle") as? String == value
  }), AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success else { exit(4) }
case "find-left-pane": key(123, [.maskControl, .maskCommand])
case "find-right-pane": key(124, [.maskControl, .maskCommand])
case "private": key(45, [.maskCommand, .maskShift])
case "new-tab": key(17, .maskCommand)
case "download-tab": key(48)
case "download-enter": key(36)
case "download-activate":
  guard app.activate(options: []) else { exit(4) }
case "download-handler":
  guard let raw = ProcessInfo.processInfo.environment["SIGHT_DOWNLOAD_TEST_DIR"] else { exit(4) }
  let target = URL(fileURLWithPath: value).resolvingSymlinksInPath()
  let directory = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
  let observer = directory.appendingPathComponent("FixtureViewer.app")
  guard target.deletingLastPathComponent().path == directory.path,
    NSWorkspace.shared.urlForApplication(toOpen: target)?.resolvingSymlinksInPath().path == observer.path
  else { exit(4) }
case "downloads": key(37, [.maskCommand, .maskAlternate])
case "download-link", "background-link", "foreground-link":
  var flags: CGEventFlags = []
  if action != "download-link" { flags.insert(.maskCommand) }
  if action == "foreground-link" { flags.insert(.maskShift) }
  guard let page = find("chromium-page-alloy"), let link = descendants(page).first(where: {
    attr($0, "AXRole") as? String == "AXLink" && hasText($0, value)
  }), click(link, in: page, flags: flags) else { exit(4) }
case "download-panel":
  guard savePanel() != nil else { exit(4) }
case "download-panel-button":
  guard let panel = savePanel(), let button = panelControls(panel).first(where: {
    attr($0, "AXRole") as? String == "AXButton" && hasText($0, value)
  }), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { exit(4) }
case "download-destination":
  guard chooseDownload(value) else { exit(4) }
case "download-quarantine":
  guard let raw = ProcessInfo.processInfo.environment["SIGHT_DOWNLOAD_TEST_DIR"] else { exit(4) }
  let directory = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
  let file = URL(fileURLWithPath: value).resolvingSymlinksInPath()
  guard file.deletingLastPathComponent().path == directory.path,
    let properties = try? file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
    properties[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeWebDownload as String
  else { exit(4) }
case "ui-text", "download-text":
  guard descendants(window).contains(where: { hasText($0, value) }) else { exit(4) }
case "download-popover":
  guard descendants(window).contains(where: {
    attr($0, "AXRole") as? String == "AXStaticText" && hasText($0, "Downloads")
  }) else { exit(4) }
case "download-row":
  let pair = value.components(separatedBy: "\n")
  guard pair.count == 2, let popover = descendants(window).first(where: { attr($0, "AXRole") as? String == "AXPopover" })
  else { exit(4) }
  let labels = descendants(popover).filter {
    ["AXStaticText", "AXProgressIndicator", "AXBusyIndicator"].contains(attr($0, "AXRole") as? String ?? "")
  }
  guard let name = labels.firstIndex(where: { hasText($0, pair[0]) }), name + 1 < labels.count,
    hasText(labels[name + 1], pair[1]) else { exit(4) }
case "profile-item":
  guard let item = descendants(root).first(where: {
    attr($0, "AXRole") as? String == "AXMenuItem" && hasText($0, value)
  }), AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { exit(4) }
case "profile-name":
  guard descendants(root).contains(where: { attr($0, "AXRole") as? String == "AXButton" && hasText($0, "Create Profile") })
  else { exit(4) }
  key(0, .maskCommand)
  key(0, text: value)
  key(36)
case "database-measured":
  guard descendants(window).contains(where: { element in
    let prefix = value + ", "
    let suffix = " bytes of IndexedDB storage"
    return ["AXValue", "AXDescription", "AXTitle"].contains { attribute in
      guard let label = attr(element, attribute) as? String, label.hasPrefix(prefix), label.hasSuffix(suffix) else { return false }
      let count = label.dropFirst(prefix.count).dropLast(suffix.count)
      return (Int64(count.filter { $0.isNumber }) ?? 0) > 0
    }
  }) else { exit(4) }
case "cleanup-filter":
  guard let field = find("disk-site-filter"),
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
  else { exit(4) }
  key(0, .maskCommand)
  key(0, text: value)
case "cookie-toggle", "database-toggle", "worker-toggle":
  let prefix = ["cookie-toggle": "Cookies for ", "database-toggle": "IndexedDB storage for ",
                "worker-toggle": "Service workers for "][action]!
  guard let checkbox = descendants(window).first(where: {
    attr($0, "AXRole") as? String == "AXCheckBox" && hasText($0, prefix + value)
  }), AXUIElementPerformAction(checkbox, kAXPressAction as CFString) == .success else { exit(4) }
case "ui-button", "download-button":
  guard let button = descendants(window).first(where: {
    attr($0, "AXRole") as? String == "AXButton" && hasText($0, value)
  }), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { exit(4) }
case "download-progress":
  guard let progress = descendants(window).first(where: { attr($0, "AXRole") as? String == "AXProgressIndicator" }),
    let fraction = attr(progress, "AXValue") as? NSNumber else { exit(4) }
  print(fraction.doubleValue)
case "close": key(13, .maskCommand)
case "quit": guard app.terminate() else { exit(4) }
case "share-preview", "dismiss-share":
  guard descendants(window).contains(where: {
    attr($0, "AXRole") as? String == "AXPopover" && descendants($0).contains { hasText($0, "127.0.0.1") }
  }) else { exit(4) }
  if action == "dismiss-share" {
    guard let address = find("address"), click(address, in: window) else { exit(4) }
  }
case "menu-state", "menu-select", "duplicate-tab":
  let title = action == "duplicate-tab" ? "Duplicate Tab" : value
  guard let menuBar = attr(root, "AXMenuBar"),
    let item = descendants(menuBar as! AXUIElement).first(where: {
      attr($0, "AXRole") as? String == "AXMenuItem" && attr($0, "AXTitle") as? String == title
    }), let enabled = attr(item, "AXEnabled") as? Bool else { exit(4) }
  if action != "menu-state" {
    guard enabled, AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { exit(4) }
  } else { print(enabled ? "enabled" : "disabled") }
case "exists": guard find(value) != nil else { exit(4) }
case "accessible-document":
  guard let page = find("chromium-page-alloy"), fixtureField(in: page) != nil else { exit(4) }
case "press":
  guard let element = find(value), AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
  else { exit(4) }
case "click-control":
  guard let element = find(value), click(element, in: window) else { exit(4) }
case "keyboard-press":
  guard let element = find(value),
    attr(element, "AXFocused") as? Bool == true else { exit(4) }
  key(49)
case "tab-key": key(48)
case "audio-state":
  guard let element = find(value), attr(element, "AXRole") as? String == "AXButton" else { exit(4) }
  let state = attr(element, "AXValue") as? String ?? ""
  let label = attr(element, "AXDescription") as? String ?? attr(element, "AXTitle") as? String ?? ""
  guard label.hasPrefix(state == "Muted" ? "Unmute Tab:" : "Mute Tab:") else { exit(4) }
  print(state)
case "standard-window":
  var position = CGPoint(x: 12, y: 32)
  var size = CGSize(width: 1280, height: 840)
  guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &position)!) == .success,
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) == .success
  else { exit(4) }
case "window-width":
  guard let bounds = frame(of: window) else { exit(4) }
  print(Int(bounds.width.rounded()))
case "resize":
  guard let width = Int(value), width > 0 else { exit(2) }
  var size = CGSize(width: width, height: 840)
  guard AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) == .success
  else { exit(4) }
case "edit":
  guard let page = find("chromium-page-alloy"), let field = fixtureField(in: page), click(field, in: page) else { exit(4) }
  key(0, .maskCommand)
  for character in value { key(0, text: String(character)) }
default: exit(2)
}
