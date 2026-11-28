// SPDX-License-Identifier: MPL-2.0
import Observation
import SightCore
import WebKit

/// Transient reading surface for one live page. The source keeps its scroll position and history.
@MainActor
@Observable
final class ArticleReader: NSObject, WKNavigationDelegate {
  private(set) var view: WKWebView?
  private(set) var unavailable = false
  private var request: UUID?
  private var followLink: ((URL) -> Void)?
  private static let extract = Bundle.main.url(forResource: "ArticleReader", withExtension: "js")
    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

  func dismiss() {
    request = nil
    view = nil
    unavailable = false
    followLink = nil
  }

  func toggle(for page: PageDriver) async {
    if view != nil || request != nil { dismiss(); return }
    guard page.canReadArticle, let url = page.committedURL, let script = Self.extract else { return }
    let token = UUID()
    request = token
    unavailable = false
    let result = try? await page.webView.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
    guard request == token else { return }
    request = nil
    guard page.canReadArticle, page.committedURL == url else { return }
    guard let article = result as? String, !article.isEmpty else {
      unavailable = true
      return
    }

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let reader = WKWebView(frame: page.webView.bounds, configuration: configuration)
    reader.navigationDelegate = self
    reader.pageZoom = page.webView.pageZoom
    followLink = { [weak page] destination in
      guard let page, page.canReadArticle, page.committedURL == url else { return }
      page.open(destination)
    }
    view = reader
    reader.loadHTMLString(Self.document(article), baseURL: nil)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    guard webView === view, let url = action.request.url else { return .cancel }
    if action.navigationType == .other, url.absoluteString == "about:blank",
      action.targetFrame?.isMainFrame == true { return .allow }
    if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame,
      AddressIntent.allowsNavigation(to: url) {
      followLink?(url)
    }
    return .cancel
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if webView === view { dismiss() }
  }

  private static func document(_ article: String) -> String {
    """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
    <style>
    :root { color-scheme: light dark; }
    body { margin: 0 auto; padding: 3rem clamp(1rem, 5vw, 4rem) 6rem; max-width: 38em;
      font: 1.2rem/1.65 Charter, Georgia, serif; overflow-wrap: anywhere; }
    h1,h2,h3,h4,h5,h6 { line-height: 1.25; text-wrap: balance; }
    p,blockquote,pre { margin: 0 0 1.15em; } pre,table { overflow: auto; }
    blockquote { border-inline-start: .18em solid GrayText; padding-inline-start: 1em; }
    a { text-underline-offset: .15em; } pre { white-space: pre-wrap; }
    </style></head><body><main>\(article)</main></body></html>
    """
  }
}
