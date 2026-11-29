// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import WebKit

/// All subresource responses come from this document's bounded, in-memory archive.
@MainActor
private final class ArchiveResources: NSObject, WKURLSchemeHandler {
  struct Entry {
    let mime: String
    let bytes: Data
  }

  static let scheme = "sight-archive"
  var entries: [URL: Entry] = [:]

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, let entry = entries[url] else {
      task.didFailWithError(URLError(.resourceUnavailable))
      return
    }
    let response = URLResponse(
      url: url, mimeType: entry.mime, expectedContentLength: entry.bytes.count,
      textEncodingName: entry.mime == "text/css" || entry.mime == "image/svg+xml" ? "utf-8" : nil)
    task.didReceive(response)
    task.didReceive(entry.bytes)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// A static reader for WebArchive content. Original URLs identify archived bytes and user-activated
/// web links; the reading view has neither filesystem access nor a network resource origin.
@MainActor
final class LocalWebArchiveDocument: NSObject, LocalDocument, WKNavigationDelegate {
  let name: String
  let webView: WKWebView
  private(set) var isReady = false

  private var archive: WebArchiveContents?
  private let resources = ArchiveResources()
  private let openLink: (URL) -> Void
  private var isClosed = false
  private var renderStarted = false
  private var showingError = false
  private var task: Task<Void, Never>?
  private var outstanding: CheckedContinuation<Any?, Error>?
  private var deadline: Task<Void, Never>?
  private static let realm = WKContentWorld.world(name: "SightLocalWebArchive")
  private static let script = Bundle.main.url(forResource: "LocalWebArchive", withExtension: "js")
    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

  init(fileURL: URL, archive: WebArchiveContents, openLink: @escaping (URL) -> Void) {
    name = fileURL.lastPathComponent
    self.archive = archive
    self.openLink = openLink
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.setURLSchemeHandler(resources, forURLScheme: ArchiveResources.scheme)
    webView = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 820, height: 680), configuration: configuration)
    super.init()
    webView.navigationDelegate = self
    task = Task { [weak self] in
      let rules = await Self.requestRules()
      guard let self, !isClosed else { return }
      guard let rules else {
        showError()
        return
      }
      webView.configuration.userContentController.add(rules)
      webView.loadHTMLString(Self.shell, baseURL: nil)
    }
  }

  func close() {
    isClosed = true
    archive = nil
    resources.entries.removeAll()
    task?.cancel()
    task = nil
    complete(.failure(CancellationError()))
    webView.navigationDelegate = nil
    webView.stopLoading()
  }

  func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
    guard !isClosed, !renderStarted, !showingError else { return }
    renderStarted = true
    task = Task { [weak self] in await self?.render() }
  }

  func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
    guard !isClosed else { return }
    complete(.failure(URLError(.cannotDecodeContentData)))
    showError()
  }

  func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    guard !isClosed, let url = action.request.url, action.targetFrame?.isMainFrame == true
    else { return .cancel }
    if action.navigationType == .other, url.absoluteString == "about:blank" { return .allow }
    guard action.navigationType == .linkActivated, action.sourceFrame.isMainFrame else {
      return .cancel
    }
    if url.scheme == "about", url.path == "blank", url.fragment != nil { return .allow }
    if AddressIntent.allowsNavigation(to: url), url.user == nil, url.password == nil {
      openLink(url)
    }
    return .cancel
  }

  private func complete(_ result: Result<Any?, Error>) {
    deadline?.cancel()
    deadline = nil
    outstanding?.resume(with: result)
    outstanding = nil
  }

  /// Calls are sequential. Dropping or timing out a document releases its outstanding native wait.
  private func evaluate(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
    guard !isClosed, !Task.isCancelled else { throw CancellationError() }
    return try await withCheckedThrowingContinuation { continuation in
      outstanding = continuation
      deadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(8)) } catch { return }
        self?.complete(.failure(URLError(.timedOut)))
      }
      webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: Self.realm) {
        [weak self] result in
        self?.complete(result.map { $0 as Any? })
      }
    }
  }

  private func render() async {
    guard let archive, let script = Self.script else {
      showError()
      return
    }
    self.archive = nil
    let prefix = "\(ArchiveResources.scheme)://\(UUID().uuidString.lowercased())/"
    var inputs: [[String: String]] = []
    var pendingText: [URL: String] = [:]
    for (original, resource) in archive.resources {
      let mime = resource.mimeType.lowercased()
      guard resource.kind != nil else { continue }
      let local = URL(string: prefix + String(inputs.count))!
      var input = [
        "original": original.absoluteString, "local": local.absoluteString, "type": mime,
      ]
      if mime == "text/css" || mime == "image/svg+xml" {
        guard let text = String(data: resource.data, encoding: .utf8) else { continue }
        input["text"] = text
        pendingText[local] = mime
      } else {
        resources.entries[local] = .init(mime: mime, bytes: resource.data)
      }
      inputs.append(input)
    }
    do {
      let result = try await evaluate(
        script + "\nreturn sightArchive.prepare(html, baseURL, resources, missing)",
        [
          "html": archive.html, "baseURL": archive.mainURL.absoluteString, "resources": inputs,
          "missing": prefix + "missing",
        ])
      guard let payload = result as? [String: Any],
        let converted = payload["converted"] as? [String: String],
        let inline = payload["inline"] as? [[String: Any]], !isClosed, !showingError
      else {
        showError()
        return
      }
      for (url, mime) in pendingText {
        if let text = converted[url.absoluteString] {
          resources.entries[url] = .init(mime: mime, bytes: Data(text.utf8))
        }
      }
      for (index, item) in inline.enumerated() {
        guard let local = item["local"] as? String, local == prefix + "inline/" + String(index),
          let url = URL(string: local), let mime = item["type"] as? String,
          let text = item["payload"] as? String, let base64 = item["base64"] as? Bool
        else { continue }
        if base64, let bytes = Data(base64Encoded: text) {
          resources.entries[url] = .init(mime: mime, bytes: bytes)
        } else if !base64, mime == "image/svg+xml" {
          resources.entries[url] = .init(mime: mime, bytes: Data(text.utf8))
        }
      }
      _ = try await evaluate(
        "document.title = title; await sightArchive.display()", ["title": name])
      if !isClosed { isReady = true }
    } catch { showError() }
  }

  private func showError() {
    guard !isClosed, !showingError else { return }
    showingError = true
    archive = nil
    resources.entries.removeAll()
    isReady = true
    webView.loadHTMLString(
      Self.shell.replacingOccurrences(
        of: "<body></body>", with: "<body><p>This archived page could not be displayed.</p></body>"),
      baseURL: nil)
  }

  // The rule is independent of archive URLs. It also protects the detached HTML parser
  // and denies requests from CSS constructs the local resource rewriter does not recognize.
  private static var compiledRules: WKContentRuleList?
  private static func requestRules() async -> WKContentRuleList? {
    if let compiledRules { return compiledRules }
    guard let store = WKContentRuleListStore.default() else { return nil }
    let identifier = "sight-offline-web-archive-v1"
    if let cached = try? await store.contentRuleList(forIdentifier: identifier) {
      compiledRules = cached
      return cached
    }
    let rules = """
      [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
       {"trigger":{"url-filter":"^sight-archive:"},"action":{"type":"ignore-previous-rules"}},
       {"trigger":{"url-filter":"^about:blank"},"action":{"type":"ignore-previous-rules"}}]
      """
    compiledRules = try? await store.compileContentRuleList(
      forIdentifier: identifier, encodedContentRuleList: rules)
    return compiledRules
  }

  private static let shell = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src sight-archive:; style-src 'unsafe-inline' sight-archive:; font-src sight-archive:; script-src 'none'; frame-src 'none'; connect-src 'none'; form-action 'none'; base-uri 'none'">
    <meta http-equiv="x-dns-prefetch-control" content="off"><meta name="referrer" content="no-referrer">
    </head><body></body></html>
    """
}
