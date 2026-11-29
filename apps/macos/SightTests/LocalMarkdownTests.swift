// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import WebKit
import XCTest

@testable import Sight

@MainActor
final class LocalMarkdownTests: LocalDocumentTestCase {
  func testChosenUTF8DocumentReadHonorsExactByteLimitAndOptionalBOM() throws {
    let files = try fixture()
    let url = files.documents.appendingPathComponent("Chosen.markdown")
    let limit = 4 * 1024 * 1024
    var bytes = Data([0xef, 0xbb, 0xbf])
    bytes.append(Data(repeating: 65, count: limit - bytes.count))
    try bytes.write(to: url)
    let file = try XCTUnwrap(LocalDocumentFile(url))
    guard case .markdown(let source) = try file.read() else { return XCTFail("Expected Markdown") }
    XCTAssertEqual(source.utf8.count, limit - 3)
    XCTAssertEqual(source.first, "A")
    bytes.append(65)
    try bytes.write(to: url)
    XCTAssertThrowsError(try file.read()) { error in
      guard case LocalDocumentFile.ReadError.tooLarge = error else { return XCTFail("Expected the document size limit") }
    }
  }

  func testSingleColdFinderOpenUsesOnlyOneDocumentTab() async throws {
    let files = try fixture()
    let document = try files.write("Cold-open.md", "# Cold open")
    let browser = BrowserController(sessionDirectory: files.session, profileDefaults: files.defaults)
    browser.openDocumentOrLink(document)
    await browser.start()
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    XCTAssertEqual(browser.session.tabs.map(\.id), [id])
    XCTAssertEqual(browser.realizedPageCount, 0)
    await browser.flush()
  }

  func testFinderQueuePreservesOrderAndSkipsUnsupportedFiles() async throws {
    let files = try fixture()
    let one = try files.write("First.MD", "# First local document")
    let two = try files.write("Second\nSection.md", "# Second local document")
    let unsupported = try files.write("Not Markdown.txt", "A plain-text fixture")
    let savedURL = URL(string: "http://127.0.0.1:8765/index.html?saved")!
    let web = URL(string: "http://127.0.0.1:8765/second.html?finder")!
    let store = SessionStore(directory: files.session)
    var saved = BrowserSession()
    let dormant = saved.open(url: savedURL)
    try await store.save(saved)
    let browser = BrowserController(store: store, sessionDirectory: files.session, profileDefaults: files.defaults)
    for url in [one, unsupported, web, two] { browser.openDocumentOrLink(url) }
    XCTAssertEqual(browser.realizedPageCount, 0)
    await browser.start()
    try await waitFor {
      let tabs = browser.session.tabs
      return tabs.count == 4 && browser.document(for: tabs[1].id)?.isReady == true
        && browser.status(for: tabs[2].id).committedURL == web && browser.document(for: tabs[3].id)?.isReady == true
    }
    let tabs = browser.session.tabs
    XCTAssertEqual(tabs[0].id, dormant)
    XCTAssertNil(browser.page(for: dormant))
    XCTAssertEqual(browser.document(for: tabs[1].id)?.name, one.lastPathComponent)
    XCTAssertEqual(browser.document(for: tabs[3].id)?.name, two.lastPathComponent)
    XCTAssertEqual(tabs[3].title, #"Second\nSection.md"#)
    XCTAssertEqual(browser.session.selectedID, tabs[3].id)
    browser.openDocumentOrLink(unsupported)
    XCTAssertEqual(browser.session.tabs.map(\.id), tabs.map(\.id))
    XCTAssertEqual(browser.session.selectedID, tabs[3].id)
    await browser.flush()
  }

  func testTrustedDocumentLinksOpenSeparateTabsInTheSameBrowsingMode() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let profile = try XCTUnwrap(browser.profile.id)
    let panel = host(browser)
    defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
    let destination = URL(string: "http://127.0.0.1:8765/index.html?document-link")!
    let content = "# Field notes\n\n[Open web fixture](\(destination.absoluteString))"
    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() }
      let file = try files.write(isPrivate ? "Private-readme.md" : "Regular-readme.md", content)
      browser.openDocumentOrLink(file)
      let source = try XCTUnwrap(browser.session.selectedID)
      try await waitFor { browser.document(for: source)?.isReady == true }
      let document = try XCTUnwrap(browser.document(for: source))
      XCTAssertEqual(document.name, file.lastPathComponent)
      XCTAssertFalse(document.webView.configuration.websiteDataStore.isPersistent)
      XCTAssertNil(browser.shareablePageURL)
      XCTAssertNil(browser.selectedPage)
      let exactHeading = await browser.find("Field notes", backwards: false, matchCase: true)
      let wrongCase = await browser.find("FIELD NOTES", backwards: false, matchCase: true)
      XCTAssertEqual(exactHeading, .match)
      XCTAssertEqual(wrongCase, .noMatches)
      XCTAssertTrue(browser.canPrint)
      let printJob = try XCTUnwrap(browser.printOperation())
      if isPrivate { XCTAssertEqual(printJob.jobTitle, "Private Page") }
      let count = browser.session.tabs.count
      try await clickLink(to: destination, in: document.webView, panel: panel)
      try await waitFor { browser.status.committedURL == destination && !browser.status.isLoading }
      let opened = try XCTUnwrap(browser.session.selectedID)
      XCTAssertNotEqual(opened, source)
      XCTAssertEqual(browser.session.tabs.count, count + 1)
      XCTAssertEqual(browser.isPrivateSelection, isPrivate)
      let webView = try XCTUnwrap(browser.selectedPage?.webView)
      if isPrivate {
        XCTAssertFalse(webView.configuration.websiteDataStore.isPersistent)
      } else {
        XCTAssertEqual(webView.configuration.websiteDataStore.identifier, profile)
      }
      browser.selectTab(source)
      XCTAssertTrue(browser.document(for: source) === document)
      browser.zoomTarget?.increasePageZoom()
      XCTAssertEqual(document.webView.pageZoom, 1.1, accuracy: 0.001)
      XCTAssertEqual(webView.pageZoom, 1)
      XCTAssertEqual(browser.isPrivateSelection, isPrivate)
    }
    XCTAssertEqual(browser.library.history.map(\.url), [destination])
    await browser.flush()
  }

  func testSiblingDocumentClickRequiresApprovalForTheExactFile() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    browser.openPrivateTab()
    let destination = try files.write("Nearby notes.md", "# Nearby notes")
    let source = try files.write("Index.md", "# Index\n\n[Read nearby](Nearby%20notes.md)")
    let panel = host(browser)
    defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
    browser.openDocumentOrLink(source)
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    let view = try XCTUnwrap(browser.document(for: id)?.webView)
    let initialTabs = browser.session.tabs.map(\.id)
    let reference = URL(string: "sight-document://file/0")!
    for action in ["Cancel", "Open Document"] {
      try await clickLink(to: reference, in: view, panel: panel)
      try await waitFor { panel.attachedSheet != nil }
      let sheet = try XCTUnwrap(panel.attachedSheet)
      let content = try XCTUnwrap(sheet.contentView)
      func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
      let controls = descendants(content)
      XCTAssertTrue(controls.compactMap { ($0 as? NSTextField)?.stringValue }.contains {
        $0.contains(destination.path(percentEncoded: false))
      })
      XCTAssertEqual(browser.session.tabs.map(\.id), initialTabs)
      let button = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == action })
      button.performClick(nil)
      try await waitFor { panel.attachedSheet == nil }
      if action == "Cancel" { XCTAssertEqual(browser.session.tabs.map(\.id), initialTabs) }
    }
    try await waitFor {
      guard let selected = browser.session.selectedID, selected != id else { return false }
      return browser.document(for: selected)?.isReady == true
    }
    let opened = try XCTUnwrap(browser.session.selectedID)
    XCTAssertEqual(browser.document(for: opened)?.name, destination.lastPathComponent)
    XCTAssertTrue(browser.isPrivateSelection)
    XCTAssertTrue(browser.document(for: id)?.webView === view)
    XCTAssertTrue(browser.library.history.isEmpty)
    await browser.flush()
  }

  func testKeyboardScrollingAndNativeSelectionWriteToANamedPasteboard() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let panel = host(browser)
    defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
    let marker = "Copyable orchard passage"
    let paragraphs = (1...90).map { "Paragraph " + String($0) + " in the reading fixture." }
    let file = try files.write("Keyboard.md", "# Local reading\n\n" + marker + "\n\n" + paragraphs.joined(separator: "\n\n"))
    browser.openDocumentOrLink(file)
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    let view = try XCTUnwrap(browser.document(for: id)?.webView)
    try await scrollWithPageDown(in: view, panel: panel)
    XCTAssertTrue(view.tryToPerform(#selector(NSText.selectAll(_:)), with: nil))
    try await waitFor {
      let selection = try await view.callAsyncJavaScript("return String(getSelection())", arguments: [:], in: nil, contentWorld: .defaultClient)
      return (selection as? String)?.contains(marker) == true
    }
    let board = NSPasteboard(name: .init("Sight.LocalMarkdownTests." + UUID().uuidString))
    defer { board.releaseGlobally() }
    // WebKit's AppKit Services implementation accepts the original plain-text pasteboard type.
    let textType = NSPasteboard.PasteboardType(rawValue: "NSStringPboardType")
    try await waitFor { view.validRequestor(forSendType: textType, returnType: nil) != nil }
    let requestor = try XCTUnwrap(view.validRequestor(forSendType: textType, returnType: nil) as AnyObject?)
    XCTAssertTrue(requestor.writeSelection?(to: board, types: [textType]) == true)
    XCTAssertTrue(board.string(forType: textType)?.contains(marker) == true)
    await browser.flush()
  }

  func testLocalContentDoesNotEnterWebCommandsPaletteArchivesOrClosedTabUndo() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files, enableExtensions: true)
    let profile = try XCTUnwrap(browser.profile.id)
    let observer = files.documents.deletingLastPathComponent().appendingPathComponent("Extension", isDirectory: true)
    try FileManager.default.createDirectory(at: observer, withIntermediateDirectories: true)
    let manifest = #"{"manifest_version":3,"name":"Tab list fixture","version":"1.0"}"#
    try Data(manifest.utf8).write(to: observer.appendingPathComponent("manifest.json"))
    let manager = try XCTUnwrap(browser.extensions)
    await manager.prepareDeveloperInstall(from: observer)
    await manager.approve()
    let context = try XCTUnwrap(manager.controller.extensionContexts.first)
    let web = URL(string: "http://127.0.0.1:8765/second.html?keep")!
    browser.openDocumentOrLink(web)
    try await waitFor { browser.status.committedURL == web }
    let regular = try XCTUnwrap(browser.session.selectedID)
    let regularExtensionTab = try XCTUnwrap(manager.activeTab(for: context))
    let marker = "unindexedOrchard" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let file = try files.write("LocalOnly-\(UUID()).md", "# Field notes\n\n\(marker)")
    browser.openExternalLink(file)
    XCTAssertEqual(browser.session.selectedID, regular)
    browser.addressText = file.absoluteString
    XCTAssertFalse(browser.submitAddress())
    XCTAssertEqual(browser.status.committedURL, web)
    browser.openRegularTab()
    let blank = try XCTUnwrap(browser.session.selectedID)
    let previousHandle = try XCTUnwrap(manager.activeTab(for: context))
    XCTAssertFalse(previousHandle === regularExtensionTab)
    await browser.flush()
    browser.openDocumentOrLink(file)
    let local = try XCTUnwrap(browser.session.selectedID)
    XCTAssertEqual(local, blank)
    XCTAssertNil(previousHandle.title?(for: context) ?? nil)
    XCTAssertNil(previousHandle.url?(for: context) ?? nil)
    XCTAssertNil(previousHandle.webView?(for: context) ?? nil)
    XCTAssertEqual(regularExtensionTab.url?(for: context) ?? nil, web)
    XCTAssertNil(manager.activeTab(for: context))
    try await waitFor { browser.document(for: local)?.isReady == true }
    let listed = manager.tabs(for: context)
    XCTAssertEqual(listed.count, 1)
    XCTAssertTrue(listed.first === regularExtensionTab)
    XCTAssertNil(manager.activeTab(for: context))
    XCTAssertNil(browser.status.committedURL)
    XCTAssertNil(browser.shareablePageURL)
    browser.bookmarkSelected()
    browser.saveSelectedForReading()
    XCTAssertTrue(browser.library.bookmarks.isEmpty)
    XCTAssertTrue(browser.library.readingList.isEmpty)
    browser.togglePalette()
    let palette = try XCTUnwrap(browser.palette)
    palette.query = marker
    try await waitFor { !palette.searching }
    XCTAssertFalse(palette.rows.contains { $0.id == .match(.tab(local)) })
    browser.dismissPalette()

    browser.openPrivateTab()
    let privateFile = try files.write("PrivateOnly-\(UUID()).md", "# Private field notes\n\n\(marker)")
    browser.openDocumentOrLink(privateFile)
    let privateID = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: privateID)?.isReady == true }
    XCTAssertTrue(browser.isPrivateSelection)
    XCTAssertNil(manager.activeTab(for: context))
    XCTAssertEqual(manager.tabs(for: context).count, 1)
    await browser.flush()
    let markers = [file.lastPathComponent, privateFile.lastPathComponent, marker, privateID.uuidString]
    let primary = files.session.appending(path: "Profiles/\(profile.uuidString)/session.json")
    XCTAssertEqual(try WorkspaceArchive.decode(Data(contentsOf: primary)).tabs.map(\.id), [regular])
    let archive = try WorkspaceArchive.encode(browser.session)
    assertAbsent(markers + [local.uuidString], from: archive)
    XCTAssertEqual(try WorkspaceArchive.decode(archive).tabs.map(\.id), [regular])
    browser.closeTab(privateID)
    browser.closeTab(local)
    XCTAssertNil(browser.document(for: local))
    XCTAssertNil(browser.document(for: privateID))
    XCTAssertFalse(browser.session.canReopen)
    browser.reopenTab()
    XCTAssertTrue(browser.session.tabs.allSatisfy { $0.id != privateID && $0.id != local })
    await browser.flush()
    let paths = try FileManager.default.subpathsOfDirectory(atPath: files.session.path)
    let snapshots = paths.filter { $0.hasSuffix(".json") }
    XCTAssertFalse(snapshots.isEmpty)
    for path in snapshots {
      let bytes = try Data(contentsOf: files.session.appendingPathComponent(path))
      assertAbsent(markers, from: bytes)
      // The preceding snapshot can legitimately contain this ID as the ordinary blank tab it used to be.
      if path.hasSuffix("session.previous.json"), let earlier = try WorkspaceArchive.decode(bytes).tab(local) {
        XCTAssertNil(earlier.url)
        XCTAssertNil(earlier.title)
      } else {
        assertAbsent([local.uuidString], from: bytes)
      }
    }
    let restarted = BrowserController(sessionDirectory: files.session, profileDefaults: files.defaults)
    await restarted.start()
    await restarted.selectProfile(profile)
    XCTAssertEqual(restarted.session.tabs.compactMap(\.url), [web])
    XCTAssertEqual(restarted.library.history.map(\.url), [web])
    XCTAssertTrue(restarted.session.tabs.allSatisfy { restarted.document(for: $0.id) == nil })
    await restarted.flush()
  }

  func testClosingOrSwitchingAwayFromAnOpeningDocumentKeepsTheNewSelection() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let profile = try XCTUnwrap(browser.profile.id)
    let web = URL(string: "http://127.0.0.1:8765/index.html?existing")!
    browser.openDocumentOrLink(web)
    try await waitFor { browser.status.committedURL == web }
    let original = try XCTUnwrap(browser.session.selectedID)
    let file = try files.write("Reservations.md", "# Reserved slot\n\n" + String(repeating: "Fixture text. ", count: 5_000))
    browser.openDocumentOrLink(file)
    let closed = try XCTUnwrap(browser.session.selectedID)
    browser.closeTab(closed)
    browser.openDocumentOrLink(file)
    let kept = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(original)
    try await waitFor { browser.document(for: kept)?.isReady == true }
    XCTAssertNil(browser.document(for: closed))
    XCTAssertNil(browser.session.tab(closed))
    XCTAssertEqual(browser.session.selectedID, original)
    browser.selectTab(kept)
    browser.addressText = web.appending(queryItems: [URLQueryItem(name: "replace", value: "yes")]).absoluteString
    XCTAssertTrue(browser.submitAddress())
    try await waitFor { browser.status.committedURL?.query?.contains("replace=yes") == true }
    XCTAssertEqual(browser.session.selectedID, kept)
    XCTAssertNil(browser.document(for: kept))

    let another = try files.write("Profile-local.md", "# Scoped to the profile")
    browser.openDocumentOrLink(another)
    let switched = try XCTUnwrap(browser.session.selectedID)
    await browser.selectProfile(nil)
    XCTAssertNil(browser.document(for: switched))
    await browser.selectProfile(profile)
    XCTAssertNil(browser.session.tab(switched))
    XCTAssertNil(browser.document(for: switched))
    XCTAssertNotNil(browser.session.tab(kept)?.url)
    await browser.flush()
  }

  func testUnreadableOrMalformedFilesShowAnErrorAndLeaveTheNextOpenUsable() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let malformed = files.documents.appendingPathComponent("Malformed-\(UUID()).md")
    try Data([0xff, 0xff, 0x00]).write(to: malformed)
    let original = try XCTUnwrap(browser.session.selectedID)
    browser.addressText = "Existing draft"
    browser.openDocumentOrLink(malformed)
    let pending = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(original)
    browser.addressText = "Unsubmitted next address"
    try await waitFor { browser.session.tab(pending) == nil }
    XCTAssertEqual(browser.session.selectedID, original)
    XCTAssertEqual(browser.addressText, "Unsubmitted next address")
    XCTAssertNil(browser.documentOpenError)
    browser.openDocumentOrLink(malformed)
    try await waitFor { browser.documentOpenError != nil }
    XCTAssertNil(browser.document(for: pending))
    XCTAssertFalse(browser.documentOpenError?.contains(malformed.path) == true)
    let valid = try files.write("Recovered.md", "# Recovered document")
    browser.openDocumentOrLink(valid)
    let read = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: read)?.isReady == true }
    XCTAssertEqual(browser.document(for: read)?.name, valid.lastPathComponent)
    assertAbsent([malformed.lastPathComponent, valid.lastPathComponent], from: try WorkspaceArchive.encode(browser.session))
    await browser.flush()
  }
}
