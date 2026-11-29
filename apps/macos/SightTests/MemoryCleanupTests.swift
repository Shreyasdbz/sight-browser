// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import WebKit
import XCTest

@testable import Sight

@MainActor
final class MemoryCleanupTests: XCTestCase {
  func testRowReviewChecksOnlyTheOriginalBackgroundDocument() async throws {
    let browser = try await makeBrowser()
    let url = try await navigate("index.html", in: browser)
    let id = try XCTUnwrap(browser.session.selectedID)
    let page = try XCTUnwrap(browser.selectedPage)
    browser.openMemoryCleanup(forTab: id)
    XCTAssertNil(browser.memoryCleanup)
    browser.openRegularTab()
    _ = try await navigate("second.html", in: browser)
    let foreground = try XCTUnwrap(browser.session.selectedID)
    browser.openMemoryCleanup(forTab: id)
    let panel = try XCTUnwrap(browser.memoryCleanup)
    await panel.reload()
    XCTAssertEqual(panel.rows.map(\.id), [id])
    XCTAssertEqual(panel.preview?.map(\.id), [id])
    page.open(url)
    try await waitFor { page.paletteText != nil && !page.webView.isLoading }
    await panel.confirm()
    XCTAssertNil(panel.preview)
    assertProtected(id, in: panel)
    XCTAssertTrue(browser.page(for: id) === page)
    XCTAssertEqual(browser.session.selectedID, foreground)
    browser.closeMemoryCleanup()

    browser.openMemoryCleanup(forTab: id)
    let fresh = try XCTUnwrap(browser.memoryCleanup)
    await fresh.reload()
    await fresh.confirm()
    XCTAssertNil(browser.memoryCleanup)
    XCTAssertNil(browser.page(for: id))
    XCTAssertNotNil(browser.page(for: foreground))
    XCTAssertFalse(browser.canReviewForSleep(try XCTUnwrap(browser.session.tab(id))))
    XCTAssertEqual(browser.session.selectedID, foreground)
    await browser.flush()
  }

  func testCancelAndReleasePreserveTabIdentityScrollBackListAndHistory() async throws {
    let browser = try await makeBrowser()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    defer { window.contentView = nil }
    let id = try XCTUnwrap(browser.session.selectedID)
    let first = try await navigate("index.html", in: browser)
    browser.togglePin(id)
    browser.createGroup("Reference", parentID: nil)
    let group = try XCTUnwrap(browser.session.selectedSpace.groups.first?.id)
    browser.groupTab(id, in: group)
    window.contentView = browser.selectedPage?.webView
    let article = try await navigate("article.html", in: browser)
    try await waitFor { browser.session.tab(id)?.title == "Field report | Journal" }
    weak var original = browser.selectedPage?.webView
    weak var originalPage = browser.selectedPage
    XCTAssertEqual(original?.backForwardList.backItem?.url, first)
    let y = try await original?.evaluateJavaScript("scrollTo(0, 640); scrollY") as? Int
    XCTAssertEqual(y, 640)
    let coordinates = try XCTUnwrap(y)
    let originalTab = try XCTUnwrap(browser.session.tab(id))
    XCTAssertEqual(originalTab.pin?.home, first)
    XCTAssertEqual(originalTab.pin?.groupID, group)
    window.contentView = nil
    browser.openRegularTab()
    _ = try await navigate("second.html", in: browser)
    let history = browser.library.history.map(\.url)
    let selected = try XCTUnwrap(browser.session.selectedID)
    let panel = try await openPanel(browser)
    XCTAssertEqual(panel.rows.first { $0.id == id }?.status, .available)
    XCTAssertEqual(originalPage?.releaseScrollPosition?.y, CGFloat(coordinates), "Available document position")
    let backgroundPosition = try await original?.evaluateJavaScript("scrollY") as? Int
    XCTAssertEqual(backgroundPosition, coordinates, "Still-loaded background tab")
    assertProtected(selected, in: panel)
    XCTAssertEqual(browser.realizedPageCount, 2)
    panel.setSelected(true, id: selected)
    XCTAssertTrue(panel.selection.isEmpty)
    panel.setSelected(true, id: id)
    panel.preparePreview()
    XCTAssertNotNil(panel.preview)
    panel.cancelPreview()
    await panel.confirm()
    XCTAssertNotNil(original)
    XCTAssertEqual(browser.realizedPageCount, 2)

    panel.setSelected(true, id: id)
    panel.preparePreview()
    await panel.confirm()
    try await waitFor { original == nil }
    XCTAssertEqual(browser.realizedPageCount, 1)
    XCTAssertEqual(panel.rows.first { $0.id == id }?.status, .dormant)
    XCTAssertEqual(browser.session.tab(id), originalTab)
    XCTAssertEqual(browser.session.selectedID, selected)
    XCTAssertGreaterThan(try XCTUnwrap(panel.footprintBytes), 0)
    XCTAssertGreaterThan(try XCTUnwrap(panel.beforeBytes), 0)
    await panel.reload()
    XCTAssertEqual(browser.realizedPageCount, 1)
    browser.closeMemoryCleanup()

    browser.selectTab(id)
    let replacement = try XCTUnwrap(browser.selectedPage?.webView)
    window.contentView = replacement
    try await waitFor { browser.status.committedURL == article && !browser.status.isLoading && replacement.canGoBack }
    // Page state can arrive in the first layout after the restored navigation finishes.
    let deadline = ContinuousClock.now + .seconds(5)
    var restoredY: Int?
    repeat {
      restoredY = try await replacement.evaluateJavaScript("scrollY") as? Int
      if restoredY == coordinates { break }
      try await Task.sleep(for: .milliseconds(25))
    } while ContinuousClock.now < deadline
    XCTAssertEqual(restoredY, coordinates)
    let settledPosition = try await replacement.callAsyncJavaScript("""
      await new Promise(resolve => setTimeout(resolve, 900));
      return scrollY;
      """, contentWorld: .defaultClient) as? Int
    XCTAssertEqual(settledPosition, coordinates, "Reading position after WebKit's first layouts")
    XCTAssertEqual(browser.library.history.map(\.url), history)
    XCTAssertEqual(replacement.backForwardList.backItem?.url, first)
    browser.goBack()
    try await waitFor { browser.status.committedURL == first && !browser.status.isLoading }
    XCTAssertEqual(browser.session.selectedID, id)
    await browser.flush()
  }

  func testRecheckProtectsSelectedTabAndEditsCreatedAfterPreview() async throws {
    let browser = try await makeBrowser()
    _ = try await navigate("index.html", in: browser)
    let id = try XCTUnwrap(browser.session.selectedID)
    let original = try XCTUnwrap(browser.selectedPage?.webView)
    browser.openRegularTab()
    let idle = try XCTUnwrap(browser.session.selectedID)
    let panel = try await openPanel(browser)
    panel.setSelected(true, id: id)
    panel.preparePreview()
    XCTAssertNotNil(panel.preview)
    browser.selectTab(id)
    await panel.confirm()
    XCTAssertTrue(browser.selectedPage?.webView === original)
    browser.selectTab(idle)
    browser.closeMemoryCleanup()

    let next = try await openPanel(browser)
    next.setSelected(true, id: id)
    next.preparePreview()
    XCTAssertNotNil(next.preview)
    _ = try await original.evaluateJavaScript("""
      const field = document.createElement('textarea');
      document.body.append(field);
      field.value = 'unfinished synthetic draft';
      field.dispatchEvent(new Event('input', { bubbles: true }));
      true
      """)
    await next.confirm()
    XCTAssertEqual(browser.realizedPageCount, 1)
    assertProtected(id, in: next)
    browser.closeMemoryCleanup()
    browser.selectTab(id)
    XCTAssertTrue(browser.selectedPage?.webView === original)
    let draft = try await original.evaluateJavaScript("document.querySelector('textarea').value") as? String
    XCTAssertEqual(draft, "unfinished synthetic draft")
    await browser.flush()
  }

  func testReloadOfReviewedDocumentRequiresNewSelection() async throws {
    let browser = try await makeBrowser()
    let url = try await navigate("index.html", in: browser)
    let id = try XCTUnwrap(browser.session.selectedID)
    let page = try XCTUnwrap(browser.selectedPage)
    browser.openRegularTab()
    let panel = try await openPanel(browser)
    panel.setSelected(true, id: id)
    XCTAssertEqual(panel.selection, [id])
    page.open(url)
    try await waitFor { page.paletteText != nil && !page.webView.isLoading }
    await panel.reload()
    XCTAssertEqual(panel.rows.first { $0.id == id }?.status, .available)
    XCTAssertTrue(panel.selection.isEmpty)

    panel.setSelected(true, id: id)
    panel.preparePreview()
    XCTAssertNotNil(panel.preview)
    page.open(url)
    try await waitFor { page.paletteText != nil && !page.webView.isLoading }
    await panel.confirm()
    XCTAssertEqual(browser.realizedPageCount, 1)
    XCTAssertNotEqual(panel.rows.first { $0.id == id }?.status, .dormant)
    XCTAssertTrue(panel.selection.isEmpty)
    browser.closeMemoryCleanup()
    browser.selectTab(id)
    XCTAssertTrue(browser.selectedPage === page)
    await browser.flush()
  }

  func testPrivateAndProfileSwitchesRetireOldReviewsAndKeepInventoriesIsolated() async throws {
    let browser = try await makeBrowser()
    let firstProfile = try XCTUnwrap(browser.profile.id)
    _ = try await navigate("index.html", in: browser)
    let regular = try XCTUnwrap(browser.session.selectedID)
    browser.openRegularTab()
    let regularBlank = try XCTUnwrap(browser.session.selectedID)
    let panel = try await openPanel(browser)
    panel.setSelected(true, id: regular)
    panel.preparePreview()
    XCTAssertNotNil(panel.preview)
    browser.openPrivateTab()
    let privateTab = try XCTUnwrap(browser.session.selectedID)
    _ = try await navigate("second.html", in: browser)
    XCTAssertNil(browser.memoryCleanup)
    await panel.confirm()
    XCTAssertEqual(browser.realizedPageCount, 2)
    browser.openPrivateTab()
    let privateBlank = try XCTUnwrap(browser.session.selectedID)
    let privatePanel = try await openPanel(browser)
    XCTAssertEqual(Set(privatePanel.rows.map(\.id)), [privateTab, privateBlank])
    assertProtected(privateTab, in: privatePanel)
    privatePanel.setSelected(true, id: privateTab)
    privatePanel.preparePreview()
    XCTAssertNil(privatePanel.preview)
    browser.selectTab(regularBlank)
    XCTAssertNil(browser.memoryCleanup)
    await privatePanel.confirm()
    XCTAssertEqual(browser.realizedPageCount, 2)
    let next = try await openPanel(browser)
    XCTAssertEqual(Set(next.rows.map(\.id)), [regular, regularBlank])
    next.setSelected(true, id: regular)
    next.preparePreview()
    try await createProfile("Other", in: browser)
    let otherBlank = try XCTUnwrap(browser.session.selectedID)
    XCTAssertNil(browser.memoryCleanup)
    let other = try await openPanel(browser)
    XCTAssertEqual(other.rows.map(\.id), [otherBlank])
    await next.confirm()
    XCTAssertEqual(browser.session.selectedID, otherBlank)
    await browser.selectProfile(firstProfile)
    XCTAssertNil(browser.memoryCleanup)
    let returned = try await openPanel(browser)
    XCTAssertFalse(returned.rows.contains { $0.id == otherBlank || $0.id == privateTab })
    await browser.flush()
  }

  func testDownloadProtectionTracksOnlyOriginatingTabUntilPickerFinishes() async throws {
    let permit = AsyncStream<Void>.makeStream()
    defer { permit.continuation.finish() }
    let downloads = DownloadCenter { _ in
      var iterator = permit.stream.makeAsyncIterator()
      _ = await iterator.next()
      return nil
    }
    let browser = try await makeBrowser(downloads: downloads)
    _ = try await navigate("download-auth", in: browser)
    let id = try XCTUnwrap(browser.session.selectedID)
    let page = try XCTUnwrap(browser.selectedPage)
    _ = try await page.webView.evaluateJavaScript("document.querySelector('a').click()")
    try await waitFor { downloads.hasActiveDownload(for: id) }
    browser.openRegularTab()
    let next = try XCTUnwrap(browser.session.selectedID)
    XCTAssertFalse(downloads.hasActiveDownload(for: next))
    let panel = try await openPanel(browser)
    assertProtected(id, in: panel)
    panel.setSelected(true, id: id)
    XCTAssertTrue(panel.selection.isEmpty)
    permit.continuation.yield(())
    try await waitFor { downloads.items.first?.state == .cancelled }
    XCTAssertFalse(downloads.hasActiveDownload(for: id))
    await panel.reload()
    XCTAssertEqual(panel.rows.first { $0.id == id }?.status, .available)
    await browser.flush()
  }

  private func assertProtected(_ id: UUID, in panel: MemoryCleanup, file: StaticString = #filePath, line: UInt = #line) {
    guard case .protected = panel.rows.first(where: { $0.id == id })?.status else {
      return XCTFail("Expected a protected tab", file: file, line: line)
    }
  }

  private func openPanel(_ browser: BrowserController) async throws -> MemoryCleanup {
    browser.openMemoryCleanup()
    let panel = try XCTUnwrap(browser.memoryCleanup)
    await panel.reload()
    return panel
  }

  private func navigate(_ path: String, in browser: BrowserController) async throws -> URL {
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/" + path))
    browser.addressText = url.absoluteString
    XCTAssertTrue(browser.submitAddress())
    try await waitFor { browser.status.committedURL == url && !browser.status.isLoading }
    return url
  }

  private func makeBrowser(downloads: DownloadCenter? = nil) async throws -> BrowserController {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "Sight.MemoryCleanupTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults, downloads: downloads)
    await browser.start()
    try await createProfile("Memory fixture", in: browser)
    return browser
  }

  private func createProfile(_ name: String, in browser: BrowserController) async throws {
    await browser.createProfile(name)
    XCTAssertEqual(browser.profile.name, name)
    let id = try XCTUnwrap(browser.profile.id)
    addTeardownBlock {
      for attempt in 0...20 {
        do {
          try await WKWebsiteDataStore.remove(forIdentifier: id)
          return
        } catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
  }

  private func waitFor(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    _ = try XCTUnwrap(predicate() ? true : nil, "Timed out waiting for browser state", file: file, line: line)
  }
}
