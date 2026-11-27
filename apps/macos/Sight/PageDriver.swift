// SPDX-License-Identifier: MPL-2.0
import SightCore
import WebKit

/// Owns one tab's page and translates WebKit policy and navigation events for the shell.
@MainActor
final class PageDriver: NSObject, WKNavigationDelegate, WKUIDelegate {
  enum Change {
    case started
    case committed(URL, String?)
    case finished(URL, String?)
    case sameDocument(URL, String?)
    case titleChanged(URL, String?)
    case failed(String)
    case terminated
  }

  let webView: WKWebView
  private let publish: (Change) -> Void
  private(set) var committedURL: URL?
  private var activeNavigation: WKNavigation?
  private var explicitLoad: (navigation: WKNavigation, url: URL)?
  private var retryURL: URL?
  private var titleObservation: NSKeyValueObservation?
  private var urlObservation: NSKeyValueObservation?
  private var loadingObservation: NSKeyValueObservation?

  init(publish: @escaping (Change) -> Void) {
    self.publish = publish
    let configuration = WKWebViewConfiguration()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.publishCurrentTitle() }
    }
    urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.publishSameDocumentURL() }
    }
    loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.publishSameDocumentURL() }
    }
  }

  func open(_ url: URL) {
    guard AddressIntent.allowsNavigation(to: url) else {
      publish(.failed("Only HTTP and HTTPS pages can be opened."))
      return
    }
    retryURL = nil
    let navigation = webView.load(URLRequest(url: url))
    activeNavigation = navigation
    explicitLoad = navigation.map { ($0, url) }
  }

  func retryProvisionalNavigation() -> Bool {
    guard let url = retryURL else { return false }
    open(url)
    return true
  }

  func stop() {
    if webView.isLoading, let url = webView.url, url != committedURL,
      AddressIntent.allowsNavigation(to: url)
    {
      retryURL = url
    }
    webView.stopLoading()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    guard let url = navigationAction.request.url else { return .cancel }
    if AddressIntent.allowsNavigation(to: url) { return .allow }
    if navigationAction.targetFrame?.isMainFrame == false,
      ["about", "blob", "data"].contains(url.scheme ?? "")
    {
      return .allow
    }
    if navigationAction.targetFrame?.isMainFrame != false {
      publish(.failed("Sight did not open a non-web address."))
    }
    return .cancel
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if navigationAction.targetFrame == nil, navigationAction.navigationType == .linkActivated,
      let url = navigationAction.request.url, AddressIntent.allowsNavigation(to: url)
    {
      activeNavigation = webView.load(navigationAction.request)
    }
    return nil
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    retryURL = nil
    activeNavigation = navigation
    publish(.started)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard navigation == activeNavigation, let url = webView.url else { return }
    committedURL = url
    publish(.committed(url, webView.title))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard navigation == activeNavigation, let url = committedURL else { return }
    explicitLoad = nil
    publish(.finished(url, webView.title))
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    report(error, navigation: navigation, provisional: true)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    report(error, navigation: navigation, provisional: false)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    committedURL = nil
    activeNavigation = nil
    explicitLoad = nil
    retryURL = nil
    publish(.terminated)
  }

  private func publishCurrentTitle() {
    guard let url = committedURL, webView.url == url else { return }
    publish(.titleChanged(url, webView.title))
  }

  private func publishSameDocumentURL() {
    guard !webView.isLoading, let previous = committedURL, let url = webView.url, previous != url,
      AddressIntent.allowsNavigation(to: url)
    else { return }
    committedURL = url
    retryURL = nil
    publish(.sameDocument(url, webView.title))
  }

  private func report(_ error: Error, navigation: WKNavigation?, provisional: Bool) {
    guard navigation == activeNavigation else { return }
    activeNavigation = nil
    let requestedURL = explicitLoad.flatMap { $0.navigation == navigation ? $0.url : nil }
    explicitLoad = nil
    let error = error as NSError
    guard error.code != NSURLErrorCancelled else { return }
    if provisional {
      let url =
        error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap {
          URL(string: $0)
        }
        ?? requestedURL
      if let url, AddressIntent.allowsNavigation(to: url) {
        retryURL = url
      }
    }
    publish(.failed("The page could not load. Check the address or try reloading."))
  }
}
