// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import WebKit
import XCTest

@testable import Sight

@MainActor
final class SplitPaneTests: XCTestCase {
  func testFocusedPaneOwnsAddressBackAndFindAndSeparationKeepsBothViews() async throws {
    let (browser, _, _) = try await makeBrowser()
    let (left, leftURL) = try await navigate("index.html", in: browser)
    let leftPage = try XCTUnwrap(browser.selectedPage)
    browser.openRegularTab()
    let (right, rightURL) = try await navigate("second.html", in: browser)
    let rightPage = try XCTUnwrap(browser.selectedPage)
    browser.selectTab(left)
    XCTAssertTrue(browser.canSplit(with: right))
    browser.splitWithTab(right)
    XCTAssertEqual(browser.session.activeSplit?.left, left)
    XCTAssertEqual(browser.session.activeSplit?.right, right)
    XCTAssertEqual(browser.session.selectedID, left)
    XCTAssertEqual(browser.addressText, leftURL.absoluteString)
    let firstMatch = await browser.find("First fixture page", backwards: false)
    let wrongPane = await browser.find("Second fixture page", backwards: false)
    XCTAssertTrue(firstMatch)
    XCTAssertFalse(wrongPane)

    let origin = try XCTUnwrap(WebOrigin(leftURL))
    let backgroundPermission = await rightPage.authorizeMedia(origin, mainFrame: true) {
      XCTFail("The visible, unfocused pane requested consent")
      return true
    }
    XCTAssertEqual(backgroundPermission, .deny)
    let foregroundPermission = await leftPage.authorizeMedia(origin, mainFrame: true) { true }
    XCTAssertEqual(foregroundPermission, .grant)

    browser.focusSplitPaneFromMenu(right)
    XCTAssertTrue(browser.selectedPage === rightPage)
    XCTAssertEqual(browser.addressText, rightURL.absoluteString)
    let secondMatch = await browser.find("Second fixture page", backwards: false)
    XCTAssertTrue(secondMatch)
    let (_, newURL) = try await navigate("article.html", in: browser)
    XCTAssertEqual(browser.status(for: right).committedURL, newURL)
    XCTAssertEqual(browser.status(for: left).committedURL, leftURL)
    XCTAssertEqual(leftPage.webView.url, leftURL)
    browser.goBack()
    try await waitFor { browser.status(for: right).committedURL == rightURL && !browser.status.isLoading }
    XCTAssertEqual(browser.status(for: left).committedURL, leftURL)
    XCTAssertTrue(browser.page(for: left) === leftPage)

    browser.separateSplit()
    XCTAssertNil(browser.session.activeSplit)
    XCTAssertEqual(browser.session.selectedID, right)
    XCTAssertEqual(browser.session.tabs.map(\.id), [left, right])
    XCTAssertTrue(browser.page(for: left) === leftPage)
    XCTAssertTrue(browser.page(for: right) === rightPage)
    XCTAssertEqual(browser.realizedPageCount, 2)
    browser.splitWithTab(left)
    browser.closeTab(left)
    XCTAssertNil(browser.session.activeSplit)
    XCTAssertNil(browser.page(for: left))
    XCTAssertEqual(browser.session.selectedID, right)
    XCTAssertTrue(browser.page(for: right) === rightPage)
    XCTAssertEqual(browser.status.committedURL, rightURL)
    await browser.flush()
  }

  func testClickDeliversTypingToEitherPaneAndPaletteMovesKeyboardFocus() async throws {
    let (browser, _, _) = try await makeBrowser()
    // A nonactivating panel can receive genuine WebKit input without taking the desktop foreground.
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 560),
                          styleMask: [.titled, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: BrowserView(browser: browser))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); window.contentView = nil; window.close() }
    try await waitFor { window.isKeyWindow }
    let (left, leftURL) = try await navigate("index.html", in: browser)
    let leftView = try XCTUnwrap(browser.selectedPage?.webView)
    browser.openRegularTab()
    let (right, rightURL) = try await navigate("second.html", in: browser)
    let rightView = try XCTUnwrap(browser.selectedPage?.webView)
    browser.selectTab(left)
    browser.splitWithTab(right)
    try await waitFor {
      leftView.window === window && rightView.window === window
        && leftView.convert(leftView.bounds, to: nil).maxX <= rightView.convert(rightView.bounds, to: nil).minX + 1
        && leftView.bounds.width > 100 && rightView.bounds.width > 100
    }
    for view in [leftView, rightView] {
      _ = try await view.evaluateJavaScript("""
        const field = document.createElement('input');
        field.id = 'splitFixture';
        field.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;box-sizing:border-box';
        document.body.appendChild(field);
        field.addEventListener('mousedown', e => { if (e.isTrusted) field.dataset.clicked = 'yes'; });
        true
        """)
    }
    for (target, id, url, character) in [(rightView, right, rightURL, "r"), (leftView, left, leftURL, "l")] {
      window.makeKeyAndOrderFront(nil)
      var inputAtCenter = false
      var hitTarget = false
      try await waitFor("Preparing \(character) input: key \(window.isKeyWindow), attached "
                        + "\(target.window === window), native hit \(hitTarget), input at center \(inputAtCenter)") {
        inputAtCenter = try await target.evaluateJavaScript(
          "document.elementFromPoint(innerWidth / 2, innerHeight / 2) === splitFixture") as? Bool == true
        let center = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
        let point = target.convert(center, to: nil)
        guard let content = window.contentView, let parent = content.superview else { return false }
        hitTarget = content.hitTest(parent.convert(point, from: nil))?.isDescendant(of: target) == true
        guard inputAtCenter, window.isKeyWindow, target.window === window, hitTarget else { return false }
        try postClick(at: point, window: window)
        return true
      }
      try await waitFor("Trusted click in \(character) pane, key window \(window.isKeyWindow), "
                        + "selected \(browser.session.selectedID == id)") {
        let clicked = try await target.evaluateJavaScript(
          "document.activeElement.id === 'splitFixture' && splitFixture.dataset.clicked === 'yes'") as? Bool
        return clicked == true && browser.session.selectedID == id
      }
      XCTAssertEqual(browser.addressText, url.absoluteString)
      let event = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: character,
        charactersIgnoringModifiers: character, isARepeat: false, keyCode: character == "r" ? 15 : 37))
      NSApp.postEvent(event, atStart: false)
      try await waitFor { try await target.evaluateJavaScript("splitFixture.value") as? String == character }
    }
    let rightValue = try await rightView.evaluateJavaScript("splitFixture.value") as? String
    XCTAssertEqual(rightValue, "r")

    // Accessibility can move the native responder to a page without delivering a mouse click.
    XCTAssertEqual(browser.session.selectedID, left)
    XCTAssertTrue(window.makeFirstResponder(rightView))
    _ = try await rightView.evaluateJavaScript("splitFixture.focus(); splitFixture.setSelectionRange(1, 1); true")
    let edit = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
      isARepeat: false, keyCode: 6))
    NSApp.postEvent(edit, atStart: false)
    try await waitFor {
      let value = try await rightView.evaluateJavaScript("splitFixture.value") as? String
      return value == "rz" && browser.session.selectedID == right
    }
    XCTAssertEqual(browser.addressText, rightURL.absoluteString)
    browser.focusSplitPaneFromMenu(left)

    func choose(_ id: UUID, query: String, target: WKWebView) async throws {
      browser.togglePalette()
      let palette = try XCTUnwrap(browser.palette)
      palette.query = query
      try await waitFor {
        let editor = window.firstResponder as? NSTextView
        return editor?.isFieldEditor == true && editor?.string == query
          && palette.rows.contains { $0.id == .match(.tab(id)) }
      }
      let initiallyAttached = target.window === window
      palette.activate(.match(.tab(id)))
      XCTAssertNil(browser.palette)
      XCTAssertEqual(browser.session.selectedID, id)
      try await waitFor("Pane focus after choosing \(query), initially mounted \(initiallyAttached), "
                        + "now mounted \(target.window === window), responder "
                        + "\(String(describing: window.firstResponder.map { type(of: $0) }))") {
        (window.firstResponder as? NSView)?.isDescendant(of: target) == true
      }
    }
    try await choose(right, query: "Second Fixture", target: rightView)
    try await choose(left, query: "First Fixture", target: leftView)
    browser.openRegularTab()
    let (third, _) = try await navigate("article.html", in: browser)
    try await waitFor { leftView.window == nil && rightView.window == nil }
    try await choose(right, query: "Second Fixture", target: rightView)

    browser.selectTab(third)
    try await waitFor { leftView.window == nil && rightView.window == nil }
    browser.selectTab(left, focusPane: true)
    browser.focusAddress()
    try await waitFor {
      let editor = window.firstResponder as? NSTextView
      return leftView.window === window && editor?.isFieldEditor == true && editor?.string == leftURL.absoluteString
    }
    await browser.flush()
  }

  func testMemoryCleanupProtectsBothVisiblePanesAndRechecksAReviewedPartner() async throws {
    let (browser, _, _) = try await makeBrowser()
    let (left, _) = try await navigate("index.html", in: browser)
    browser.openRegularTab()
    let (right, _) = try await navigate("second.html", in: browser)
    let rightPage = try XCTUnwrap(browser.selectedPage)
    browser.selectTab(left)
    browser.openMemoryCleanup()
    let cleanup = try XCTUnwrap(browser.memoryCleanup)
    await cleanup.reload()
    XCTAssertEqual(cleanup.rows.first { $0.id == right }?.status, .available)
    cleanup.setSelected(true, id: right)
    cleanup.preparePreview()
    XCTAssertNotNil(cleanup.preview)
    browser.splitWithTab(right)
    XCTAssertEqual(browser.session.activeSplit?.right, right)
    await cleanup.confirm()
    XCTAssertTrue(browser.page(for: right) === rightPage)
    browser.closeMemoryCleanup()

    browser.openMemoryCleanup()
    let visible = try XCTUnwrap(browser.memoryCleanup)
    await visible.reload()
    for id in [left, right] {
      guard case .protected = visible.rows.first(where: { $0.id == id })?.status else {
        return XCTFail("A visible pane was offered for release")
      }
      visible.setSelected(true, id: id)
    }
    XCTAssertTrue(visible.selection.isEmpty)
    browser.closeMemoryCleanup()
    browser.separateSplit()
    browser.openMemoryCleanup()
    let separated = try XCTUnwrap(browser.memoryCleanup)
    await separated.reload()
    XCTAssertEqual(separated.rows.first { $0.id == right }?.status, .available)
    browser.closeMemoryCleanup()
    await browser.flush()
  }

  func testRestoreRealizesVisiblePairOnlyAndOmitsPrivatePairsAcrossSpacesAndProfiles() async throws {
    let (browser, directory, defaults) = try await makeBrowser()
    let profile = try XCTUnwrap(browser.profile.id)
    let personal = browser.session.selectedSpaceID
    let (spare, _) = try await navigate("index.html?dormant", in: browser)
    browser.openRegularTab()
    let (left, leftURL) = try await navigate("index.html?left", in: browser)
    browser.openRegularTab()
    let (right, rightURL) = try await navigate("second.html?right", in: browser)
    browser.selectTab(left)
    browser.splitWithTab(right)
    browser.focusSplitPane(right)
    browser.resizeSplit(to: 0.64)

    browser.createSpace("Work fixture")
    let work = browser.session.selectedSpaceID
    let (workLeft, _) = try await navigate("index.html?work", in: browser)
    browser.openRegularTab()
    let (workRight, _) = try await navigate("second.html?work", in: browser)
    XCTAssertFalse(browser.canSplit(with: left))
    browser.selectTab(workLeft)
    browser.splitWithTab(workRight)
    browser.resizeSplit(to: 0.36)

    browser.createSpace("Privacy fixture")
    let privateSpace = browser.session.selectedSpaceID
    browser.openPrivateTab()
    let (privateLeft, _) = try await navigate("index.html?private-split-marker", in: browser)
    browser.openPrivateTab()
    let (privateRight, _) = try await navigate("second.html?private-split-marker", in: browser)
    browser.selectTab(privateLeft)
    browser.splitWithTab(privateRight)
    XCTAssertEqual(browser.session.activeSplit?.right, privateRight)
    browser.openRegularTab()
    XCTAssertFalse(browser.canSplit(with: privateRight))
    browser.selectSpace(personal)
    XCTAssertEqual(browser.session.selectedID, right)
    await browser.flush()
    let archive = try WorkspaceArchive.encode(browser.session)
    let bytes = String(decoding: archive, as: UTF8.self).lowercased()
    for marker in ["private-split-marker", privateLeft.uuidString.lowercased(), privateRight.uuidString.lowercased()] {
      XCTAssertFalse(bytes.contains(marker))
    }
    await browser.selectProfile(nil)
    XCTAssertNil(browser.session.activeSplit)
    XCTAssertNil(browser.page(for: left))

    let reopened = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await reopened.start()
    await reopened.selectProfile(profile)
    try await waitFor {
      reopened.status(for: left).committedURL == leftURL && reopened.status(for: right).committedURL == rightURL
    }
    XCTAssertEqual(reopened.session.activeSplit?.left, left)
    XCTAssertEqual(reopened.session.activeSplit?.right, right)
    XCTAssertEqual(reopened.session.activeSplit?.fraction, 0.64)
    XCTAssertEqual(reopened.session.selectedID, right)
    XCTAssertEqual(reopened.realizedPageCount, 2)
    XCTAssertNil(reopened.page(for: spare))
    XCTAssertNil(reopened.page(for: workLeft))
    XCTAssertNil(reopened.page(for: workRight))
    reopened.selectSpace(work)
    XCTAssertEqual(reopened.session.activeSplit?.left, workLeft)
    XCTAssertEqual(reopened.session.activeSplit?.right, workRight)
    XCTAssertEqual(reopened.session.activeSplit?.fraction, 0.36)
    XCTAssertEqual(reopened.realizedPageCount, 4)
    reopened.selectSpace(privateSpace)
    XCTAssertNil(reopened.session.activeSplit)
    XCTAssertNil(reopened.session.tab(privateLeft))
    XCTAssertNil(reopened.session.tab(privateRight))
    await reopened.flush()
  }

  private func postClick(at location: NSPoint, window: NSWindow) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseDown ? 1 : 0))
      NSApp.postEvent(event, atStart: false)
    }
  }

  private func navigate(_ path: String, in browser: BrowserController) async throws -> (UUID, URL) {
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/" + path))
    browser.addressText = url.absoluteString
    XCTAssertTrue(browser.submitAddress())
    try await waitFor { browser.status.committedURL == url && !browser.status.isLoading }
    return (try XCTUnwrap(browser.session.selectedID), url)
  }

  private func makeBrowser() async throws -> (BrowserController, URL, UserDefaults) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "Sight.SplitPaneTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    await browser.createProfile("Split fixture")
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
    return (browser, directory, defaults)
  }

  private func waitFor(_ message: @autoclosure () -> String = "Timed out waiting for split-pane state",
                       file: StaticString = #filePath, line: UInt = #line,
                       _ predicate: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(8)
    while ContinuousClock.now < end {
      if try await predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail(message(), file: file, line: line)
    throw WaitError.timeout
  }

  private enum WaitError: Error { case timeout }
}
