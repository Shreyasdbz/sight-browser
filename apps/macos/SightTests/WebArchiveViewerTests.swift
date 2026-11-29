// SPDX-License-Identifier: MPL-2.0
import AppKit
import Foundation
import SightCore
import WebKit
import XCTest

@testable import Sight

@MainActor
final class WebArchiveViewerTests: LocalDocumentTestCase {
  func testColdOpenRendersPackagedResourcesAndKeepsMissingResourcesOffline() async throws {
    let files = try fixture()
    let sample = ArchiveFixture()
    let bytes = try sample.data(format: .xml)
    let file = files.documents.appendingPathComponent("Field notebook.WEBARCHIVE")
    try bytes.write(to: file)
    let browser = BrowserController(sessionDirectory: files.session, profileDefaults: files.defaults)
    browser.openDocumentOrLink(file)
    try await waitFor { try await sample.missingImageRequests() == 0 }
    await browser.start()
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    let document = try XCTUnwrap(browser.document(for: id))
    XCTAssertEqual(browser.session.tabs.map(\.id), [id])
    XCTAssertEqual(document.name, file.lastPathComponent)
    XCTAssertEqual(browser.origin, "Local document")
    XCTAssertNil(browser.selectedPage)
    let view = document.webView
    browser.zoomTarget?.decreasePageZoom()
    XCTAssertEqual(view.pageZoom, 0.9, accuracy: 0.001)
    browser.zoomTarget?.resetPageZoom()
    XCTAssertEqual(view.pageZoom, 1)
    XCTAssertFalse(view.configuration.websiteDataStore.isPersistent)
    XCTAssertFalse(view.configuration.defaultWebpagePreferences.allowsContentJavaScript)
    let displayed = try await view.callAsyncJavaScript("""
      const heading = document.querySelector("h1");
      const img = Array.from(document.images).find(image => image.alt === "Orchard leaf");
      return {heading: heading?.textContent, color: heading && getComputedStyle(heading).color,
              weight: heading && getComputedStyle(heading).fontWeight,
              width: img?.naturalWidth, height: img?.naturalHeight,
              inlineWidth: document.querySelector("#inline-leaf")?.naturalWidth,
              svgWidth: document.querySelector("#plot")?.naturalWidth,
              documentLanguage: document.documentElement.lang,
              missing: [...document.images].find(image => image.alt.includes("Uncaptured illustration"))?.alt,
              scriptRan: document.documentElement.hasAttribute("data-fixture-ran"),
              interactiveElements: document.querySelectorAll("form, iframe").length};
      """, arguments: [:], in: nil, contentWorld: .defaultClient)
    let state = try XCTUnwrap(displayed as? [String: Any])
    XCTAssertEqual(state["heading"] as? String, sample.heading)
    XCTAssertEqual(state["color"] as? String, "rgb(31, 81, 47)")
    XCTAssertEqual(state["weight"] as? String, "400")
    XCTAssertEqual(state["width"] as? Int, 3)
    XCTAssertEqual(state["height"] as? Int, 2)
    XCTAssertEqual(state["inlineWidth"] as? Int, 3)
    XCTAssertEqual(state["svgWidth"] as? Int, 17)
    XCTAssertEqual(state["documentLanguage"] as? String, "en")
    XCTAssertEqual(state["scriptRan"] as? Bool, false)
    XCTAssertEqual(state["interactiveElements"] as? Int, 0)
    XCTAssertTrue((state["missing"] as? String)?.lowercased().contains("unavailable") == true)
    XCTAssertEqual(try Data(contentsOf: file), bytes)

    let whileViewing = try await sample.missingImageRequests()
    XCTAssertEqual(whileViewing, 0)
    let controlConfiguration = WKWebViewConfiguration()
    controlConfiguration.websiteDataStore = .nonPersistent()
    let control = WKWebView(frame: .zero, configuration: controlConfiguration)
    control.load(URLRequest(url: sample.missing, cachePolicy: .reloadIgnoringLocalCacheData))
    try await waitFor { control.url == sample.missing && !control.isLoading }
    let positiveControl = try await sample.missingImageRequests()
    XCTAssertEqual(positiveControl, 1)
    XCTAssertTrue(browser.library.history.isEmpty)
    await browser.flush()
  }

  func testArchiveSavedBySightReopensAfterAllOriginalResourcesGoOffline() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let run = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let base = URL(string: "http://127.0.0.1:8765/archive-test/\(run)/")!
    let url = base.appendingPathComponent("page")
    browser.openDocumentOrLink(url)
    try await waitFor { browser.status.committedURL == url && browser.pageExportSource(.webArchive) != nil }
    let source = try XCTUnwrap(browser.pageExportSource(.webArchive))
    let file = files.documents.appendingPathComponent(source.suggestedFilename)
    try await source.save(to: file)
    let saved = try Data(contentsOf: file)
    browser.closeSelected()
    var retire = URLRequest(url: base.appendingPathComponent("retire"))
    retire.httpMethod = "POST"
    let (_, response) = try await URLSession.shared.data(for: retire)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    for resource in ["page", "theme.css", "figure.svg"] {
      var request = URLRequest(url: base.appendingPathComponent(resource))
      request.cachePolicy = .reloadIgnoringLocalCacheData
      let (_, gone) = try await URLSession.shared.data(for: request)
      XCTAssertEqual((gone as? HTTPURLResponse)?.statusCode, 410)
    }
    browser.openDocumentOrLink(file)
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    let view = try XCTUnwrap(browser.document(for: id)?.webView)
    let correct = try await view.callAsyncJavaScript("""
      const heading = document.querySelector("h1"), img = document.images[0];
      return heading?.textContent === "Field notes from the orchard"
          && getComputedStyle(heading).color === "rgb(31, 81, 47)"
          && img?.naturalWidth === 37 && img?.naturalHeight === 19;
      """, arguments: [:], in: nil, contentWorld: .defaultClient)
    XCTAssertEqual(correct as? Bool, true)
    XCTAssertEqual(try Data(contentsOf: file), saved)
    await browser.flush()
  }

  func testOnlyAnActivatedArchiveLinkOpensAWebTabInItsSourceMode() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let profile = try XCTUnwrap(browser.profile.id)
    let panel = host(browser)
    defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
    let sample = ArchiveFixture()
    let file = files.documents.appendingPathComponent("Linked.webarchive")
    try sample.data(longArticle: true).write(to: file)
    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() }
      browser.openDocumentOrLink(file)
      let id = try XCTUnwrap(browser.session.selectedID)
      let initial = browser.session.tabs.map(\.id)
      try await waitFor { browser.document(for: id)?.isReady == true }
      let view = try XCTUnwrap(browser.document(for: id)?.webView)
      XCTAssertEqual(browser.session.tabs.map(\.id), initial)
      XCTAssertEqual(browser.session.selectedID, id)
      XCTAssertNil(browser.status.committedURL)
      if !isPrivate { try await scrollWithPageDown(in: view, panel: panel) }
      try await clickLink(to: sample.link, in: view, panel: panel)
      try await waitFor { browser.status.committedURL == sample.link && !browser.status.isLoading }
      let opened = try XCTUnwrap(browser.session.selectedID)
      XCTAssertNotEqual(opened, id)
      XCTAssertEqual(browser.session.tabs.count, initial.count + 1)
      XCTAssertEqual(browser.isPrivateSelection, isPrivate)
      let store = try XCTUnwrap(browser.selectedPage?.webView.configuration.websiteDataStore)
      if isPrivate { XCTAssertFalse(store.isPersistent) } else { XCTAssertEqual(store.identifier, profile) }
      XCTAssertTrue(browser.document(for: id)?.webView === view)
    }
    XCTAssertEqual(browser.library.history.map(\.url), [sample.link])
    await browser.flush()
  }

  func testArchiveIsExcludedFromExtensionsHistorySnapshotsAndProfileRestore() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files, enableExtensions: true)
    let profile = try XCTUnwrap(browser.profile.id)
    let dir = files.documents.deletingLastPathComponent().appendingPathComponent("Fixture extension", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let manifest = #"{"manifest_version":3,"name":"Archive tab list fixture","version":"1.0"}"#
    try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
    let manager = try XCTUnwrap(browser.extensions)
    await manager.prepareDeveloperInstall(from: dir)
    await manager.approve()
    let context = try XCTUnwrap(manager.controller.extensionContexts.first)
    let site = URL(string: "http://127.0.0.1:8765/index.html?keep")!
    browser.openDocumentOrLink(site)
    try await waitFor { browser.status.committedURL == site && !browser.status.isLoading }
    let regular = try XCTUnwrap(browser.session.selectedID)
    let sample = ArchiveFixture()
    var markers = [sample.heading, sample.base.absoluteString]
    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() } else { browser.openRegularTab() }
      let handle = manager.activeTab(for: context)
      let file = files.documents.appendingPathComponent("Archive-\(UUID()).webarchive")
      try sample.data().write(to: file)
      browser.openDocumentOrLink(file)
      let id = try XCTUnwrap(browser.session.selectedID)
      try await waitFor { browser.document(for: id)?.isReady == true }
      XCTAssertNil(manager.activeTab(for: context))
      XCTAssertNil(handle?.title?(for: context) ?? nil)
      XCTAssertNil(handle?.webView?(for: context) ?? nil)
      XCTAssertEqual(manager.tabs(for: context).count, 1)
      XCTAssertNil(browser.shareablePageURL)
      XCTAssertFalse(browser.canReloadFromOrigin)
      browser.reloadFromOrigin()
      XCTAssertNil(browser.selectedNavigationPage)
      XCTAssertNil(browser.pageExportSource(.webArchive))
      XCTAssertTrue(browser.addressText.isEmpty)
      browser.togglePalette()
      let palette = try XCTUnwrap(browser.palette)
      palette.query = sample.heading
      try await waitFor { !palette.searching }
      XCTAssertFalse(palette.rows.contains { $0.id == .match(.tab(id)) })
      browser.dismissPalette()
      markers.append(file.lastPathComponent)
    }
    await browser.flush()
    let archive = try WorkspaceArchive.encode(browser.session)
    assertAbsent(markers, from: archive)
    XCTAssertEqual(try WorkspaceArchive.decode(archive).tabs.map(\.id), [regular])
    XCTAssertEqual(browser.library.history.map(\.url), [site])
    await browser.selectProfile(nil)
    await browser.selectProfile(profile)
    XCTAssertEqual(browser.session.tabs.map(\.id), [regular])
    XCTAssertNil(browser.document(for: regular))
    let records = try FileManager.default.subpathsOfDirectory(atPath: files.session.path).filter { $0.hasSuffix(".json") }
    XCTAssertFalse(records.isEmpty)
    for path in records { assertAbsent(markers, from: try Data(contentsOf: files.session.appendingPathComponent(path))) }
    await browser.flush()
  }

  func testDisplayedDocumentShowsFeedbackIfItsRendererTerminates() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let url = files.documents.appendingPathComponent("Read again.webarchive")
    let bytes = try ArchiveFixture().data()
    try bytes.write(to: url)
    browser.openDocumentOrLink(url)
    let id = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: id)?.isReady == true }
    let document = try XCTUnwrap(browser.document(for: id) as? LocalWebArchiveDocument)
    document.webViewWebContentProcessDidTerminate(document.webView)
    try await waitFor {
      guard !document.webView.isLoading else { return false }
      let shown = try await document.webView.callAsyncJavaScript(
        "return document.body.innerText", arguments: [:], in: nil, contentWorld: .defaultClient)
      return (shown as? String)?.contains("could not be displayed") == true
    }
    XCTAssertEqual(browser.session.selectedID, id)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    await browser.flush()
  }

  func testMalformedAndOversizedArchivesAreRecoverableWithoutRealizingAWebPage() async throws {
    let files = try fixture()
    let browser = try await namedBrowser(files)
    let sample = ArchiveFixture()
    let invalid = files.documents.appendingPathComponent("Invalid.webarchive")
    let invalidData = Data("An ordinary non-plist text document.".utf8)
    try invalidData.write(to: invalid)
    XCTAssertThrowsError(try WebArchiveContents(data: invalidData))
    let tooMany = try sample.data(extraResources: WebArchiveContents.maximumResources + 1)
    XCTAssertThrowsError(try WebArchiveContents(data: tooMany))
    let tooLarge = files.documents.appendingPathComponent("Large.webarchive")
    XCTAssertTrue(FileManager.default.createFile(atPath: tooLarge.path, contents: nil))
    let handle = try FileHandle(forWritingTo: tooLarge)
    try handle.truncate(atOffset: UInt64(WebArchiveContents.maximumBytes) + 1)
    try handle.close()
    for file in [invalid, tooLarge] {
      browser.openDocumentOrLink(file)
      let id = try XCTUnwrap(browser.session.selectedID)
      try await waitFor { browser.documentOpenError != nil }
      XCTAssertNil(browser.document(for: id))
      XCTAssertNil(browser.session.tab(id))
      XCTAssertEqual(browser.realizedPageCount, 0)
      XCTAssertTrue(browser.library.history.isEmpty)
    }
    let valid = files.documents.appendingPathComponent("Recovered.webarchive")
    try sample.data().write(to: valid)
    browser.openDocumentOrLink(valid)
    let recovered = try XCTUnwrap(browser.session.selectedID)
    try await waitFor { browser.document(for: recovered)?.isReady == true }
    XCTAssertNil(browser.documentOpenError)
    XCTAssertEqual(browser.document(for: recovered)?.name, valid.lastPathComponent)
    await browser.flush()
  }
}

private struct ArchiveFixture {
  private let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  var heading: String { "Orchard reading notes " + token }
  var base: URL { URL(string: "http://127.0.0.1:8765/viewer-\(token)/")! }
  var link: URL { URL(string: "http://127.0.0.1:8765/second.html?\(token)")! }
  private var observer: URL { URL(string: "http://127.0.0.1:8765/tracker-test/\(token)/")! }
  var missing: URL { observer.appendingPathComponent("unlisted") }

  func missingImageRequests() async throws -> Int {
    var request = URLRequest(url: observer.appendingPathComponent("counts"))
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let (bytes, response) = try await URLSession.shared.data(for: request)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    return try XCTUnwrap(JSONDecoder().decode([String: Int].self, from: bytes)["unlisted"])
  }

  func data(format: PropertyListSerialization.PropertyListFormat = .binary,
            extraResources: Int = 0, longArticle: Bool = false) throws -> Data {
    func resource(_ url: URL, _ mime: String, _ bytes: Data) -> [String: Any] {
      ["WebResourceURL": url.absoluteString, "WebResourceMIMEType": mime, "WebResourceData": bytes]
    }
    let figure = URL(string: "http://localhost:8765/figures/\(token)/leaf.png")!
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAD0lEQVR4nGNgKGCAIjgLABpUAqGlZ2+jAAAAAElFTkSuQmCC")!
    let notes = longArticle ? (1...80).map { "<p>Field note " + String($0) + "</p>" }.joined() : ""
    let html = """
      <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Field notebook</title>
      <link rel="stylesheet" href="css/notes.css">
      <script>document.documentElement.setAttribute('data-fixture-ran', 'yes')</script></head>
      <body class="notebook"><h1>\(heading)</h1><img src="\(figure.absoluteString)" alt="Orchard leaf">
      <img src="\(missing.absoluteString)" alt="Uncaptured illustration">
      <img id="inline-leaf" src="data:image/png;base64,\(png.base64EncodedString())" alt="Inline leaf">
      <svg id="plot" width="17" height="9" aria-label="Growth chart"><rect width="17" height="9" fill="green"/></svg>
      <form><label>Filed by <input name="name"></label></form><iframe src="about:blank" title="Project preview"></iframe>
      <a href="\(link.absoluteString)">Visit the orchard</a>\(notes)</body></html>
      """
    let main = resource(base.appendingPathComponent("index.html"), "text/html", Data(html.utf8))
    let style = "@import url('details/typography.css'); h1 {font-weight: 400;}"
    let nested = "html[lang=en] body.notebook h1 {color: rgb(31, 81, 47);}"
    var assets = [
      resource(base.appendingPathComponent("css/notes.css"), "text/css", Data(style.utf8)),
      resource(base.appendingPathComponent("css/details/typography.css"), "text/css", Data(nested.utf8)),
      resource(figure, "image/png", png),
    ]
    for index in 0..<extraResources {
      assets.append(resource(base.appendingPathComponent("styles/\(index).css"), "text/css", Data(nested.utf8)))
    }
    return try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": main, "WebSubresources": assets],
                                              format: format, options: 0)
  }
}
