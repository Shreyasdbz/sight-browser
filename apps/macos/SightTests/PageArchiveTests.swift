// SPDX-License-Identifier: MPL-2.0
import CoreServices
import Foundation
import SightCore
import WebKit
import XCTest

@testable import Sight

@MainActor
final class PageArchiveTests: XCTestCase {
  func testPageArchiveSavesFocusedSplitPaneAndReopensWithSourceResourcesOffline() async throws {
    let browser = try await makePageCommandBrowser()
    let run = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let base = URL(string: "http://127.0.0.1:8765/archive-test/\(run)/")!
    let page = base.appendingPathComponent("page")
    let other = URL(string: "http://127.0.0.1:8765/second.html")!
    let sourceID = try await loadArchivePage(page, in: browser)
    browser.openTab()
    let otherID = try await loadArchivePage(other, in: browser)
    browser.splitWithTab(sourceID)
    browser.focusSplitPane(sourceID)
    XCTAssertEqual(browser.session.selectedID, sourceID)
    let source = try XCTUnwrap(browser.pageArchiveSource())
    XCTAssertEqual(source.suggestedFilename, "Archive notebook.webarchive")
    browser.focusSplitPane(otherID)
    XCTAssertEqual(browser.session.selectedID, otherID)
    let otherSource = try XCTUnwrap(browser.pageArchiveSource())
    XCTAssertNotEqual(source.suggestedFilename, otherSource.suggestedFilename)

    let directory = try archiveOutputDirectory()
    let destination = directory.appendingPathComponent("Notebook.webarchive")
    try Data("Original contents".utf8).write(to: destination)
    let library = browser.library
    let workspace = try WorkspaceArchive.encode(browser.session)
    try await source.save(to: destination)
    XCTAssertEqual(browser.library, library)
    XCTAssertEqual(try WorkspaceArchive.encode(browser.session), workspace)
    let archiveBytes = try Data(contentsOf: destination)
    let archive = try XCTUnwrap(PropertyListSerialization.propertyList(from: archiveBytes, format: nil) as? [String: Any])
    let main = try XCTUnwrap(archive["WebMainResource"] as? [String: Any])
    XCTAssertEqual(main["WebResourceURL"] as? String, page.absoluteString)
    let resources = try XCTUnwrap(archive["WebSubresources"] as? [[String: Any]])
    for name in ["theme.css", "figure.svg"] {
      let resource = try XCTUnwrap(resources.first { $0["WebResourceURL"] as? String == base.appendingPathComponent(name).absoluteString })
      XCTAssertFalse(try XCTUnwrap(resource["WebResourceData"] as? Data).isEmpty)
    }
    try assertQuarantinedArchive(at: destination)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Notebook.webarchive"])

    var retire = URLRequest(url: base.appendingPathComponent("retire"))
    retire.httpMethod = "POST"
    let (_, retired) = try await URLSession.shared.data(for: retire)
    XCTAssertEqual((retired as? HTTPURLResponse)?.statusCode, 204)
    for resource in ["page", "theme.css", "figure.svg"] {
      var request = URLRequest(url: base.appendingPathComponent(resource))
      request.cachePolicy = .reloadIgnoringLocalCacheData
      let (_, response) = try await URLSession.shared.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 410)
    }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let reader = WKWebView(frame: .zero, configuration: configuration)
    reader.load(archiveBytes, mimeType: "application/x-webarchive", characterEncodingName: "utf-8",
                baseURL: directory)
    let read = await waitUntil { reader.title == "Archive notebook" && !reader.isLoading }
    XCTAssertTrue(read)
    let rendered = try await reader.callAsyncJavaScript("""
      return document.querySelector("h1").textContent === "Field notes from the orchard"
        && getComputedStyle(document.querySelector("h1")).color === "rgb(31, 81, 47)"
        && document.images[0].naturalWidth === 37 && document.images[0].naturalHeight === 19;
      """, arguments: [:], in: nil, contentWorld: .defaultClient)
    XCTAssertEqual(rendered as? Bool, true)
    await browser.flush()
  }

  func testPageArchivePrivateSaveKeepsItsFileAndTitleOutOfProfileRecords() async throws {
    let storage = try archiveOutputDirectory()
    let defaultsName = "Sight.PageArchive." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
    defer { defaults.removePersistentDomain(forName: defaultsName) }
    let browser = BrowserController(sessionDirectory: storage, profileDefaults: defaults)
    await browser.start()
    XCTAssertNil(browser.pageArchiveSource())
    let url = URL(string: "http://127.0.0.1:8765/index.html")!
    _ = try await loadArchivePage(url, in: browser)
    browser.openPrivateTab()
    let marker = UUID().uuidString
    let privateURL = URL(string: "http://127.0.0.1:8765/second.html?\(marker)")!
    _ = try await loadArchivePage(privateURL, in: browser)
    let source = try XCTUnwrap(browser.pageArchiveSource())
    XCTAssertEqual(source.suggestedFilename, "Private Page.webarchive")
    let directory = try archiveOutputDirectory()
    let destination = directory.appendingPathComponent("Chosen-\(marker).webarchive")
    try await source.save(to: destination)
    try assertQuarantinedArchive(at: destination)
    let bytes = try Data(contentsOf: destination)
    let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any])
    let main = try XCTUnwrap(plist["WebMainResource"] as? [String: Any])
    XCTAssertEqual(main["WebResourceURL"] as? String, privateURL.absoluteString)
    browser.closeSelected()
    await browser.flush()
    XCTAssertEqual(browser.library.history.map(\.url), [url])
    let json = try FileManager.default.subpathsOfDirectory(atPath: storage.path).filter { $0.hasSuffix(".json") }
    XCTAssertFalse(json.isEmpty)
    for path in json {
      let bytes = try Data(contentsOf: storage.appendingPathComponent(path))
      let saved = String(decoding: bytes, as: UTF8.self)
      for privateValue in [marker, "Second Fixture", directory.lastPathComponent] {
        XCTAssertFalse(saved.contains(privateValue), "Private save entered profile data")
      }
    }
  }

  func testPageArchiveRejectsRetiredDocumentsAndPreservesDestination() async throws {
    let browser = try await makePageCommandBrowser()
    let directory = try archiveOutputDirectory()
    let destination = directory.appendingPathComponent("Existing.webarchive")
    let previous = Data("Existing archive fixture bytes".utf8)
    try previous.write(to: destination)
    let url = URL(string: "http://127.0.0.1:8765/index.html")!
    let changed = URL(string: "http://127.0.0.1:8765/second.html")!
    _ = try await loadArchivePage(url, in: browser)
    let reloaded = try XCTUnwrap(browser.pageArchiveSource())
    browser.reload()
    try await expectArchiveFailure(reloaded, at: destination)
    let available = await waitUntil { browser.pageArchiveSource() != nil }
    XCTAssertTrue(available)
    let navigated = try XCTUnwrap(browser.pageArchiveSource())
    _ = try await loadArchivePage(changed, in: browser)
    try await expectArchiveFailure(navigated, at: destination)
    let closed = try XCTUnwrap(browser.pageArchiveSource())
    var validations = 0
    let retiredDuringCapture = PageArchiveSource(suggestedFilename: closed.suggestedFilename) {
      validations += 1
      // Retire the genuine source after WebKit delivers bytes, immediately before validation.
      if validations == 2 { browser.closeSelected() }
      return closed.currentView()
    }
    try await expectArchiveFailure(retiredDuringCapture, at: destination)
    XCTAssertEqual(validations, 2)
    try await expectArchiveFailure(closed, at: destination)
    _ = try await loadArchivePage(url, in: browser)
    let switched = try XCTUnwrap(browser.pageArchiveSource())
    await browser.selectProfile(nil)
    try await expectArchiveFailure(switched, at: destination)
    XCTAssertEqual(try Data(contentsOf: destination), previous)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Existing.webarchive"])
    await browser.flush()
  }

  func testPageArchiveRequiresFinishedPageAndRecoversFromFailedDestination() async throws {
    let browser = try await makePageCommandBrowser()
    browser.addressText = "http://127.0.0.1:8765/slow-frame"
    XCTAssertTrue(browser.submitAddress())
    let loading = await waitUntil { browser.status.isLoading }
    XCTAssertTrue(loading)
    XCTAssertNil(browser.pageArchiveSource())
    browser.addressText = "https://127.0.0.1:8766/index.html"
    XCTAssertTrue(browser.submitAddress())
    let failed = await waitUntil { browser.status.error != nil }
    XCTAssertTrue(failed)
    XCTAssertNil(browser.pageArchiveSource())
    let url = URL(string: "http://127.0.0.1:8765/index.html")!
    _ = try await loadArchivePage(url, in: browser)
    let webView = try XCTUnwrap(browser.selectedPage?.webView)
    let title = "Trail / north: " + String(repeating: "森林", count: 80)
    _ = try await webView.callAsyncJavaScript("document.title = title", arguments: ["title": title],
                                              in: nil, contentWorld: .defaultClient)
    let renamed = await waitUntil { webView.title == title }
    XCTAssertTrue(renamed)
    let source = try XCTUnwrap(browser.pageArchiveSource())
    XCTAssertFalse(source.suggestedFilename.contains("/"))
    XCTAssertFalse(source.suggestedFilename.contains(":"))
    XCTAssertTrue(source.suggestedFilename.hasSuffix(".webarchive"))
    XCTAssertLessThanOrEqual(source.suggestedFilename.utf8.count, 255)
    let directory = try archiveOutputDirectory()
    let occupied = directory.appendingPathComponent("Existing.webarchive", isDirectory: true)
    try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: false)
    let kept = occupied.appendingPathComponent("Existing.txt")
    let bytes = Data("Preserve the existing directory".utf8)
    try bytes.write(to: kept)
    try await expectArchiveFailure(source, at: occupied, expecting: .couldNotSave)
    XCTAssertEqual(try Data(contentsOf: kept), bytes)
    let valid = directory.appendingPathComponent("Retry.webarchive")
    try await source.save(to: valid)
    try assertQuarantinedArchive(at: valid)
    XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["Existing.webarchive", "Retry.webarchive"])
    await browser.flush()
  }

  private func loadArchivePage(_ url: URL, in browser: BrowserController) async throws -> UUID {
    browser.addressText = url.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let settled = await waitUntil {
      browser.status.committedURL == url && !browser.status.isLoading && browser.pageArchiveSource() != nil
    }
    XCTAssertTrue(settled)
    return try XCTUnwrap(browser.session.selectedID)
  }

  private func expectArchiveFailure(_ source: PageArchiveSource, at destination: URL,
                                    expecting expected: PageArchiveSource.Failure = .pageChanged,
                                    file: StaticString = #filePath, line: UInt = #line) async throws {
    do {
      try await source.save(to: destination)
      XCTFail("Expected the archive save to fail", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? PageArchiveSource.Failure, expected, file: file, line: line)
    }
  }

  private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(8)
    while !predicate() && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return predicate()
  }

  private func archiveOutputDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    return directory
  }

  private func assertQuarantinedArchive(at destination: URL,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
    let quarantine = try XCTUnwrap(try destination.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
                                   file: file, line: line)
    XCTAssertEqual(quarantine[kLSQuarantineAgentNameKey as String] as? String, "Sight", file: file, line: line)
    XCTAssertEqual(quarantine[kLSQuarantineTypeKey as String] as? String, kLSQuarantineTypeWebDownload as String,
                   file: file, line: line)
    XCTAssertNil(quarantine[kLSQuarantineOriginURLKey as String], file: file, line: line)
    XCTAssertNil(quarantine[kLSQuarantineDataURLKey as String], file: file, line: line)
  }
}
