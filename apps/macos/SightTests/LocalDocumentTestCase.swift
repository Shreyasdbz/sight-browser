// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import Sight

@MainActor
class LocalDocumentTestCase: XCTestCase {
  func scrollWithPageDown(in view: WKWebView, panel: NSPanel) async throws {
    try await waitFor {
      view.window === panel && panel.isKeyWindow && (panel.firstResponder as? NSView)?.isDescendant(of: view) == true
    }
    let pageDown = String(UnicodeScalar(NSPageDownFunctionKey)!)
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: panel.windowNumber, context: nil, characters: pageDown, charactersIgnoringModifiers: pageDown,
      isARepeat: false, keyCode: 121))
    NSApp.postEvent(event, atStart: false)
    try await waitFor {
      let offset = try await view.callAsyncJavaScript("return window.scrollY", arguments: [:], in: nil, contentWorld: .defaultClient)
      return ((offset as? NSNumber)?.intValue ?? 0) > 0
    }
  }

  func clickLink(to url: URL, in webView: WKWebView, panel: NSPanel) async throws {
    panel.makeKeyAndOrderFront(nil)
    try await waitFor { webView.window === panel && panel.isKeyWindow && webView.bounds.width > 100 }
    let result = try await webView.callAsyncJavaScript("""
      const a = Array.from(document.querySelectorAll("a")).find(link => link.href === target);
      if (!a) return [];
      a.scrollIntoView({block: "center"});
      const r = a.getBoundingClientRect();
      return [r.x + r.width / 2, r.y + r.height / 2];
      """, arguments: ["target": url.absoluteString], in: nil, contentWorld: .defaultClient)
    let coordinates = try XCTUnwrap(result as? [Double])
    XCTAssertEqual(coordinates.count, 2)
    guard coordinates.count == 2 else { throw FixtureError.linkMissing }
    let local = NSPoint(x: coordinates[0], y: webView.isFlipped ? coordinates[1] : webView.bounds.height - coordinates[1])
    let point = webView.convert(local, to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseDown ? 1 : 0))
      NSApp.postEvent(event, atStart: false)
    }
  }

  func host(_ browser: BrowserController) -> NSPanel {
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                        styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.contentView = NSHostingView(rootView: BrowserView(browser: browser))
    panel.makeKeyAndOrderFront(nil)
    return panel
  }

  func assertAbsent(_ markers: [String], from bytes: Data,
                    file: StaticString = #filePath, line: UInt = #line) {
    let saved = String(decoding: bytes, as: UTF8.self).lowercased()
    for marker in markers {
      XCTAssertFalse(saved.contains(marker.lowercased()), "Local document metadata entered saved state", file: file, line: line)
    }
  }

  struct Fixture {
    let session: URL
    let documents: URL
    let defaults: UserDefaults

    func write(_ name: String, _ content: String) throws -> URL {
      let url = documents.appendingPathComponent(name)
      try Data(content.utf8).write(to: url)
      return url
    }
  }

  func fixture() throws -> Fixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let documents = base.appendingPathComponent("Chosen documents", isDirectory: true)
    try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    let suite = "Sight.LocalDocumentTests." + UUID().uuidString
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      try FileManager.default.removeItem(at: base)
    }
    return Fixture(session: base.appendingPathComponent("Session", isDirectory: true), documents: documents,
                   defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
  }

  func namedBrowser(_ files: Fixture, enableExtensions: Bool = false) async throws -> BrowserController {
    let browser = BrowserController(sessionDirectory: files.session, profileDefaults: files.defaults,
                                    enableExtensions: enableExtensions)
    await browser.start()
    await browser.createProfile("Document fixture")
    let profile = try XCTUnwrap(browser.profile.id)
    addTeardownBlock {
      for attempt in 0...20 {
        do {
          try await WKWebsiteDataStore.remove(forIdentifier: profile)
          return
        } catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
    return browser
  }

  func waitFor(_ predicate: () async throws -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if try await predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("Timed out waiting for the local document fixture", file: file, line: line)
    throw FixtureError.timeout
  }

  private enum FixtureError: Error { case timeout, linkMissing }
}
