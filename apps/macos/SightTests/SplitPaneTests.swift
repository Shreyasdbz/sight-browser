// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import WebKit
import XCTest

@testable import Sight

@MainActor
final class SplitPaneTests: XCTestCase {
  func testHostedDividerExposesANativeAdjustableVerticalSplitter() async throws {
    var requested: CGFloat?
    let divider = ResizeHandle(width: 240, limits: 180...300, label: "Divider between panes 2 and 3",
      identifier: "split-divider-2", step: 48, percentageOf: 960, percentageLabel: "Pane 2"
    ) { width, commit in
      if commit { requested = width }
    }
    // SwiftUI on macOS 15 publishes its virtual buttons when accessibility is enabled.
    let host = NSHostingView(rootView: HStack(spacing: 0) {
      Button("Maple") {}.frame(width: 120)
      divider.frame(width: 9, height: 360)
      Button("Alder") {}.frame(width: 120)
    }.environment(\.accessibilityEnabled, true))
    let window = NSPanel(contentRect: NSRect(x: 80, y: 80, width: 249, height: 360),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil); window.close() }
    host.layoutSubtreeIfNeeded()
    let center = window.convertPoint(toScreen: NSPoint(x: host.bounds.midX, y: host.bounds.midY))
    let handle = try XCTUnwrap(window.accessibilityHitTest(center) as? NSView)
    XCTAssertEqual(handle.accessibilityRole(), .splitter)
    XCTAssertEqual(handle.accessibilityOrientation(), .vertical)
    XCTAssertEqual(handle.accessibilityValueDescription(), "Pane 2 25 percent")
    XCTAssertEqual(handle.accessibilityPreviousContents()?.count, 1)
    XCTAssertEqual(handle.accessibilityNextContents()?.count, 1)
    handle.setAccessibilityValue(26)
    XCTAssertEqual(try XCTUnwrap(requested), 249.6, accuracy: 0.001)
    handle.setAccessibilityValue(100)
    XCTAssertEqual(requested, 300)
    handle.setAccessibilityValue(Double.nan)
    XCTAssertEqual(requested, 300)
    XCTAssertTrue(handle.accessibilityPerformIncrement())
    XCTAssertEqual(requested, 288)
    XCTAssertTrue(handle.accessibilityPerformDecrement())
    XCTAssertEqual(requested, 192)
  }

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
    XCTAssertEqual(firstMatch, .match)
    XCTAssertEqual(wrongPane, .noMatches)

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
    XCTAssertEqual(secondMatch, .match)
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

  /// XCTest's timeout spindump can be empty when WebKit is waiting. Sample only the test host.
  private func scheduleSplitSample() -> DispatchWorkItem? {
    guard let path = ProcessInfo.processInfo.environment["SIGHT_SPLIT_SAMPLE_PATH"] else { return nil }
    let item = DispatchWorkItem {
      let sample = Process()
      sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
      sample.arguments = [String(ProcessInfo.processInfo.processIdentifier), "1", "10", "-file", path]
      do {
        try sample.run()
        sample.waitUntilExit()
      } catch {
        print("Could not start the split-pane test host sample: \(error.localizedDescription)")
      }
    }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60, execute: item)
    return item
  }

  func testClickDeliversTypingToEitherPaneAndPaletteMovesKeyboardFocus() async throws {
    func checkpoint(_ name: String) {
      XCTContext.runActivity(named: name) { _ in }
    }
    let sampler = scheduleSplitSample()
    defer { sampler?.cancel() }
    checkpoint("Create the split window")
    let (browser, _, _) = try await makeBrowser()
    let window = host(browser)
    defer { window.orderOut(nil); window.contentView = nil; window.close() }
    try await waitFor { window.isKeyWindow }
    checkpoint("Load the first pane")
    let (left, leftURL) = try await navigate("index.html", in: browser)
    let leftView = try XCTUnwrap(browser.selectedPage?.webView)
    browser.openRegularTab()
    checkpoint("Load the second pane")
    let (right, rightURL) = try await navigate("second.html", in: browser)
    let rightView = try XCTUnwrap(browser.selectedPage?.webView)
    browser.selectTab(left)
    browser.splitWithTab(right)
    try await waitFor {
      leftView.window === window && rightView.window === window
        && leftView.convert(leftView.bounds, to: nil).maxX <= rightView.convert(rightView.bounds, to: nil).minX + 1
        && leftView.bounds.width > 100 && rightView.bounds.width > 100
    }
    checkpoint("Install input fields in both panes")
    for view in [leftView, rightView] {
      _ = try await view.evaluateJavaScript("""
        const field = document.createElement('input');
        field.id = 'splitFixture';
        field.spellcheck = false; field.setAttribute('autocorrect', 'off');
        field.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;box-sizing:border-box';
        document.body.appendChild(field);
        field.addEventListener('mousedown', e => { if (e.isTrusted) field.dataset.clicked = 'yes'; });
        true
        """)
    }
    for (target, id, url, character) in [(rightView, right, rightURL, "r"), (leftView, left, leftURL, "l")] {
      checkpoint("Click the \(character) input")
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
      checkpoint("Type into the \(character) input")
      NSApp.postEvent(event, atStart: false)
      try await waitFor { try await target.evaluateJavaScript("splitFixture.value") as? String == character }
    }
    let rightValue = try await rightView.evaluateJavaScript("splitFixture.value") as? String
    XCTAssertEqual(rightValue, "r")

    // Accessibility can move the native responder to a page without delivering a mouse click.
    XCTAssertEqual(browser.session.selectedID, left)
    checkpoint("Move the native responder to the right pane")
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
      checkpoint("Choose \(query) from the palette")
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
    checkpoint("Return focus to the address field")
    browser.selectTab(left, focusPane: true)
    browser.focusAddress()
    try await waitFor {
      let editor = window.firstResponder as? NSTextView
      return leftView.window === window && editor?.isFieldEditor == true && editor?.string == leftURL.absoluteString
    }
    checkpoint("Flush the split session")
    await browser.flush()
  }

  func testFourLivePanesKeepTheirPagesAndKeyboardTargetAfterPlacementMoveAndRemoval() async throws {
    let (browser, _, _) = try await makeBrowser()
    let window = host(browser)
    defer { window.orderOut(nil); window.contentView = nil; window.close() }
    let (first, firstURL) = try await navigate("index.html", in: browser)
    browser.openRegularTab()
    let (_, previousURL) = try await navigate("index.html?previous", in: browser)
    let (second, secondURL) = try await navigate("second.html", in: browser)
    browser.openRegularTab()
    let (third, thirdURL) = try await navigate("article.html", in: browser)
    browser.openRegularTab()
    let (fourth, fourthURL) = try await navigate("print.html", in: browser)
    let urls = [first: firstURL, second: secondURL, third: thirdURL, fourth: fourthURL]
    var pages = [UUID: PageDriver]()
    for id in urls.keys { pages[id] = try XCTUnwrap(browser.page(for: id)) }
    for (id, page) in pages {
      _ = try await page.webView.callAsyncJavaScript("""
        const input = document.createElement('input');
        input.id = 'groupFixture'; input.value = marker;
        input.spellcheck = false; input.setAttribute('autocorrect', 'off');
        document.body.append(input);
        return true;
        """, arguments: ["marker": id.uuidString], in: nil, contentWorld: .page)
    }
    func checkOrder(_ ids: [UUID]) async throws {
      XCTAssertEqual(browser.session.activeSplit?.tabs, ids)
      func mountDescription() -> String {
        ids.map { id in
          guard let view = pages[id]?.webView else { return "no view" }
          return "\(view.window === window ? "mounted" : "detached") at \(view.convert(view.bounds, to: nil))"
        }.joined(separator: ", ")
      }
      try await waitFor("Expected \(ids.count) ordered panes: \(mountDescription())") {
        let views = ids.compactMap { pages[$0]?.webView }
        guard views.count == ids.count, views.allSatisfy({ $0.window === window && $0.bounds.width > 0 }) else {
          return false
        }
        let frames = views.map { $0.convert($0.bounds, to: nil) }
        return zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 }
      }
    }

    browser.selectTab(first)
    let firstView = try XCTUnwrap(pages[first]?.webView)
    try await waitFor { firstView.window === window }
    XCTAssertTrue(window.makeFirstResponder(firstView))
    browser.splitWithTab(second)
    try await checkOrder([first, second])
    try await waitFor("Creating a split preserves the first pane's keyboard focus") {
      (window.firstResponder as? NSView)?.isDescendant(of: firstView) == true
    }
    XCTAssertTrue(browser.placeSplitTab(fourth, beside: second, before: false))
    XCTAssertTrue(browser.placeSplitTab(third, beside: fourth, before: true))
    try await checkOrder([first, second, third, fourth])
    XCTAssertEqual(browser.session.selectedID, first)
    browser.resizeSplitDivider(after: second, to: 0.33)
    browser.focusNextSplitPane(1)
    XCTAssertEqual(browser.session.selectedID, second)
    XCTAssertEqual(browser.addressText, secondURL.absoluteString)
    let secondPage = try XCTUnwrap(pages[second])
    try await waitFor { (window.firstResponder as? NSView)?.isDescendant(of: secondPage.webView) == true }
    _ = try await secondPage.webView.evaluateJavaScript("groupFixture.focus(); groupFixture.select(); true")
    browser.moveFocusedPane(by: 1)
    try await checkOrder([first, third, second, fourth])
    XCTAssertEqual(browser.session.selectedID, second)
    XCTAssertEqual(try XCTUnwrap(browser.session.activeSplit?.sizes[2]), 0.33, accuracy: 0.000001)
    let editorStillFocused = try await secondPage.webView.evaluateJavaScript("document.activeElement === groupFixture")
    XCTAssertEqual(editorStillFocused as? Bool, true)
    func typeOnSecond(_ character: String, keyCode: UInt16, expected: String) async throws {
      try await waitFor { (window.firstResponder as? NSView)?.isDescendant(of: secondPage.webView) == true }
      let key = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: keyCode))
      NSApp.postEvent(key, atStart: false)
      try await waitFor { try await secondPage.webView.evaluateJavaScript("groupFixture.value") as? String == expected }
    }
    try await typeOnSecond("q", keyCode: 12, expected: "q")
    let secondMatch = await browser.find("Second fixture page", backwards: false)
    XCTAssertEqual(secondMatch, .match)
    let foreignMatch = await browser.find("Restoring the orchard", backwards: false)
    XCTAssertEqual(foreignMatch, .noMatches)
    XCTAssertTrue(browser.placeSplitTab(fourth, beside: first, before: true))
    try await checkOrder([fourth, first, third, second])
    XCTAssertEqual(browser.session.selectedID, second)
    browser.focusNextSplitPane(1)
    XCTAssertEqual(browser.session.selectedID, second)
    browser.focusNextSplitPane(-1)
    XCTAssertEqual(browser.session.selectedID, third)
    browser.removeFocusedPane()
    try await checkOrder([fourth, first, second])
    XCTAssertEqual(browser.session.selectedID, second)
    try await waitFor { (window.firstResponder as? NSView)?.isDescendant(of: secondPage.webView) == true }
    let survivingMatch = await browser.find("Second fixture page", backwards: false)
    XCTAssertEqual(survivingMatch, .match)
    _ = try await secondPage.webView.evaluateJavaScript(
      "groupFixture.focus(); groupFixture.setSelectionRange(1, 1); true")
    try await typeOnSecond("x", keyCode: 7, expected: "qx")
    for (id, page) in pages {
      XCTAssertTrue(browser.page(for: id) === page)
      XCTAssertEqual(browser.status(for: id).committedURL, urls[id])
      if id != second {
        let marker = try await page.webView.evaluateJavaScript("groupFixture.value") as? String
        XCTAssertEqual(marker, id.uuidString)
      }
    }
    browser.goBack()
    try await waitFor { browser.status.committedURL == previousURL && !browser.status.isLoading }
    XCTAssertEqual(browser.addressText, previousURL.absoluteString)
    XCTAssertEqual(browser.status(for: first).committedURL, firstURL)
    XCTAssertEqual(browser.status(for: third).committedURL, thirdURL)
    XCTAssertEqual(browser.status(for: fourth).committedURL, fourthURL)
    browser.selectTab(third)
    XCTAssertNil(browser.session.activeSplit)
    XCTAssertEqual(browser.addressText, thirdURL.absoluteString)
    let detachedMatch = await browser.find("Restoring the orchard", backwards: false)
    XCTAssertEqual(detachedMatch, .match)
    browser.selectTab(second, focusPane: true)
    try await waitFor { (window.firstResponder as? NSView)?.isDescendant(of: secondPage.webView) == true }
    browser.separateSplit()
    XCTAssertNil(browser.session.activeSplit)
    XCTAssertEqual(Set(browser.session.tabs.map(\.id)), Set(pages.keys))
    try await waitFor("Separated tab keyboard owner: \(String(describing: window.firstResponder.map { type(of: $0) })); "
                      + "mounted tabs \(pages.filter { $0.value.webView.window === window }.count), "
                      + "selected mounted \(secondPage.webView.window === window), parent "
                      + "\(String(describing: secondPage.webView.superview.map { type(of: $0) }))") {
      pages[first]?.webView.window == nil && secondPage.webView.window === window
        && (window.firstResponder as? NSView)?.isDescendant(of: secondPage.webView) == true
    }
    browser.splitWithTab(first)
    browser.focusAddress()
    try await checkOrder([second, first])
    try await waitFor {
      let editor = window.firstResponder as? NSTextView
      return editor?.isFieldEditor == true && editor?.string == previousURL.absoluteString
    }
    browser.separateSplit()
    try await waitFor {
      let editor = window.firstResponder as? NSTextView
      return firstView.window == nil && editor?.isFieldEditor == true && editor?.string == previousURL.absoluteString
    }
    await browser.flush()
  }

  func testMemoryCleanupProtectsAllFourVisiblePanesAndRechecksAReviewedPartner() async throws {
    let (browser, _, _) = try await makeBrowser()
    let (left, _) = try await navigate("index.html", in: browser)
    browser.openRegularTab()
    let (right, _) = try await navigate("second.html", in: browser)
    let rightPage = try XCTUnwrap(browser.selectedPage)
    browser.openRegularTab()
    let (third, _) = try await navigate("article.html", in: browser)
    browser.openRegularTab()
    let (fourth, _) = try await navigate("print.html", in: browser)
    browser.selectTab(left)
    browser.openMemoryCleanup()
    let cleanup = try XCTUnwrap(browser.memoryCleanup)
    await cleanup.reload()
    XCTAssertEqual(cleanup.rows.first { $0.id == right }?.status, .available)
    cleanup.setSelected(true, id: right)
    cleanup.preparePreview()
    XCTAssertNotNil(cleanup.preview)
    browser.splitWithTab(right)
    XCTAssertTrue(browser.placeSplitTab(third, beside: right, before: false))
    XCTAssertTrue(browser.placeSplitTab(fourth, beside: third, before: false))
    XCTAssertEqual(browser.session.activeSplit?.tabs, [left, right, third, fourth])
    await cleanup.confirm()
    XCTAssertTrue(browser.page(for: right) === rightPage)
    browser.closeMemoryCleanup()

    browser.openMemoryCleanup()
    let visible = try XCTUnwrap(browser.memoryCleanup)
    await visible.reload()
    for id in [left, right, third, fourth] {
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

  func testRestoreRealizesOnlyFourVisibleTabsAndOmitsPrivateGroupsAcrossSpacesAndProfiles() async throws {
    let (browser, directory, defaults) = try await makeBrowser()
    let profile = try XCTUnwrap(browser.profile.id)
    let personal = browser.session.selectedSpaceID
    let (spare, _) = try await navigate("index.html?dormant", in: browser)
    browser.openRegularTab()
    let (left, leftURL) = try await navigate("index.html?left", in: browser)
    browser.openRegularTab()
    let (right, rightURL) = try await navigate("second.html?right", in: browser)
    browser.openRegularTab()
    let (third, thirdURL) = try await navigate("article.html?third", in: browser)
    browser.openRegularTab()
    let (fourth, fourthURL) = try await navigate("print.html?fourth", in: browser)
    browser.selectTab(left)
    browser.splitWithTab(right)
    XCTAssertTrue(browser.placeSplitTab(third, beside: right, before: true))
    XCTAssertTrue(browser.placeSplitTab(fourth, beside: right, before: false))
    browser.focusSplitPane(right)
    browser.resizeSplitDivider(after: left, to: 0.29)
    browser.resizeSplitDivider(after: right, to: 0.34)
    XCTAssertFalse(browser.canPlaceSplitTab(spare, beside: fourth))
    XCTAssertFalse(browser.placeSplitTab(spare, beside: fourth, before: true))
    let expected = try XCTUnwrap(browser.session.activeSplit)
    XCTAssertEqual(expected.tabs, [left, third, right, fourth])
    XCTAssertEqual(expected.sizes[0], 0.29, accuracy: 0.000001)
    XCTAssertEqual(expected.sizes[2], 0.34, accuracy: 0.000001)

    browser.createSpace("Work fixture")
    let work = browser.session.selectedSpaceID
    let (workLeft, _) = try await navigate("index.html?work", in: browser)
    browser.openRegularTab()
    let (workRight, _) = try await navigate("second.html?work", in: browser)
    XCTAssertFalse(browser.canSplit(with: left))
    XCTAssertFalse(browser.canPlaceSplitTab(left, beside: workRight))
    XCTAssertFalse(browser.placeSplitTab(spare, beside: left, before: false))
    browser.selectTab(workLeft)
    browser.splitWithTab(workRight)
    browser.resizeSplit(to: 0.36)
    browser.openRegularTab()
    let otherFirst = try XCTUnwrap(browser.session.selectedID)
    browser.openRegularTab()
    let otherSecond = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(otherFirst)
    browser.splitWithTab(otherSecond)
    browser.selectTab(workLeft)
    XCTAssertFalse(browser.canPlaceSplitTab(otherSecond, beside: workLeft))
    XCTAssertFalse(browser.placeSplitTab(otherSecond, beside: workLeft, before: false))
    XCTAssertEqual(browser.session.activeSplit?.tabs, [workLeft, workRight])

    browser.createSpace("Privacy fixture")
    let privateSpace = browser.session.selectedSpaceID
    browser.openPrivateTab()
    let (privateLeft, _) = try await navigate("index.html?private-split-marker", in: browser)
    browser.openPrivateTab()
    let (privateRight, _) = try await navigate("second.html?private-split-marker", in: browser)
    browser.openPrivateTab()
    let (privateThird, _) = try await navigate("article.html?private-split-marker", in: browser)
    browser.openPrivateTab()
    let (privateFourth, _) = try await navigate("print.html?private-split-marker", in: browser)
    browser.selectTab(privateLeft)
    browser.splitWithTab(privateRight)
    XCTAssertTrue(browser.placeSplitTab(privateThird, beside: privateRight, before: false))
    browser.openRegularTab()
    let regularID = try XCTUnwrap(browser.session.selectedID)
    XCTAssertFalse(browser.canSplit(with: privateRight))
    browser.selectTab(privateLeft)
    XCTAssertFalse(browser.canPlaceSplitTab(regularID, beside: privateRight))
    XCTAssertFalse(browser.placeSplitTab(regularID, beside: privateRight, before: false))
    XCTAssertTrue(browser.placeSplitTab(privateFourth, beside: privateThird, before: false))
    let privateIDs = [privateLeft, privateRight, privateThird, privateFourth]
    XCTAssertEqual(browser.session.activeSplit?.tabs, privateIDs)
    browser.selectSpace(personal)
    XCTAssertEqual(browser.session.selectedID, right)
    await browser.flush()
    let archive = try WorkspaceArchive.encode(browser.session)
    let bytes = String(decoding: archive, as: UTF8.self).lowercased()
    for marker in ["private-split-marker"] + privateIDs.map({ $0.uuidString.lowercased() }) {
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
        && reopened.status(for: third).committedURL == thirdURL && reopened.status(for: fourth).committedURL == fourthURL
    }
    XCTAssertEqual(reopened.session.activeSplit, expected)
    XCTAssertEqual(reopened.session.selectedID, right)
    XCTAssertEqual(reopened.realizedPageCount, 4)
    XCTAssertNil(reopened.page(for: spare))
    XCTAssertNil(reopened.page(for: workLeft))
    XCTAssertNil(reopened.page(for: workRight))
    reopened.selectSpace(work)
    XCTAssertEqual(reopened.session.activeSplit?.left, workLeft)
    XCTAssertEqual(reopened.session.activeSplit?.right, workRight)
    XCTAssertEqual(reopened.session.activeSplit?.fraction, 0.36)
    XCTAssertEqual(reopened.realizedPageCount, 6)
    reopened.selectSpace(privateSpace)
    XCTAssertNil(reopened.session.activeSplit)
    for id in privateIDs { XCTAssertNil(reopened.session.tab(id)) }
    await reopened.flush()
  }

  private func host(_ browser: BrowserController) -> NSPanel {
    // A nonactivating panel can receive genuine WebKit input without taking the desktop foreground.
    let window = NSPanel(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: BrowserView(browser: browser))
    window.makeKeyAndOrderFront(nil)
    return window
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
    removeProfileAfterTest(profile)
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
