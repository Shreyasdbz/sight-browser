// SPDX-License-Identifier: MPL-2.0
import SightCore
import WebKit

/// Tracks the main frame separately from WebKit's aggregate loading indicator.
/// A requested load can become provisional or stay in the same document; only a
/// matching commit may replace the URL during a provisional load. URL observations
/// for other changes are checked against the rendered main frame, not subresources
/// or the history cursor. Retry targets never replace the last committed URL.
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

  private enum Target {
    case address(URL)
    case history(WKBackForwardListItem)
  }

  private struct Attempt {
    let navigation: WKNavigation?
    let target: Target?
  }

  private enum Phase {
    case idle
    case requested(Attempt)
    case provisional(Attempt)
    case committed(WKNavigation?)

    var attempt: Attempt? {
      switch self {
      case .requested(let attempt), .provisional(let attempt): attempt
      case .idle, .committed: nil
      }
    }
  }

  let webView: WKWebView
  private let publish: (Change) -> Void
  private(set) var committedURL: URL?
  private var phase = Phase.idle
  private var stoppedNavigation: WKNavigation?
  private var retryTarget: Target?
  private var titleObservation: NSKeyValueObservation?
  private var urlObservation: NSKeyValueObservation?

  var isMainFrameProvisional: Bool {
    if case .provisional = phase { return true }
    return false
  }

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
  }

  func open(_ url: URL) {
    guard AddressIntent.allowsNavigation(to: url) else {
      publish(.failed("Only HTTP and HTTPS pages can be opened."))
      return
    }
    load(URLRequest(url: url))
  }

  private func load(_ request: URLRequest) {
    begin(webView.load(request), target: request.url.map(Target.address))
  }

  private func begin(_ navigation: WKNavigation?, target: Target?) {
    guard let navigation else { return }
    retryTarget = nil
    phase = .requested(Attempt(navigation: navigation, target: target))
  }

  func goBack() {
    guard let item = webView.backForwardList.backItem else { return }
    traverse(to: item)
  }

  func goForward() {
    guard let item = webView.backForwardList.forwardItem else { return }
    traverse(to: item)
  }

  private func traverse(to item: WKBackForwardListItem) {
    begin(webView.go(to: item), target: .history(item))
  }

  func reload() -> Bool {
    switch retryTarget {
    case .address(let url): open(url)
    case .history(let item): traverse(to: item)
    case nil:
      guard let committedURL else { return false }
      let target = webView.backForwardList.currentItem.map(Target.history) ?? .address(committedURL)
      begin(webView.reload(), target: target)
    }
    return true
  }

  func stop() {
    if let attempt = phase.attempt {
      stoppedNavigation = attempt.navigation
      retryTarget = attempt.target
    }
    phase = .idle
    webView.stopLoading()
    publishSameDocumentURL()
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
      load(navigationAction.request)
    }
    return nil
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if let stoppedNavigation, stoppedNavigation == navigation { return }
    if let requested = phase.attempt?.navigation, requested != navigation { return }
    let target = phase.attempt?.target ?? webView.url.flatMap(addressTarget)
    retryTarget = nil
    phase = .provisional(Attempt(navigation: navigation, target: target))
    publish(.started)
  }

  func webView(
    _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    guard case .provisional(let attempt) = phase, attempt.navigation == navigation,
      case .address = attempt.target, let url = webView.url, let target = addressTarget(url)
    else { return }
    phase = .provisional(Attempt(navigation: navigation, target: target))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard let attempt = phase.attempt, navigation == attempt.navigation,
      let url = webView.url, AddressIntent.allowsNavigation(to: url)
    else { return }
    phase = .committed(navigation)
    committedURL = url
    publish(.committed(url, webView.title))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard case .committed(let active) = phase, navigation == active, let url = committedURL
    else { return }
    phase = .idle
    publish(.finished(url, webView.title))
    publishSameDocumentURL()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    if let stoppedNavigation, stoppedNavigation == navigation {
      self.stoppedNavigation = nil
      return
    }
    guard let attempt = phase.attempt, navigation == attempt.navigation else { return }
    phase = .idle
    if (error as NSError).code != NSURLErrorCancelled {
      retryTarget = retryDestination(for: error, attempt: attempt)
      publishFailure()
    }
    publishSameDocumentURL()
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard case .committed(let active) = phase, navigation == active else { return }
    phase = .idle
    if (error as NSError).code != NSURLErrorCancelled { publishFailure() }
    publishSameDocumentURL()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    committedURL = nil
    phase = .idle
    stoppedNavigation = nil
    retryTarget = nil
    publish(.terminated)
  }

  private func publishCurrentTitle() {
    guard !isMainFrameProvisional, let url = committedURL, webView.url == url else { return }
    publish(.titleChanged(url, webView.title))
  }

  private func publishSameDocumentURL() {
    guard !isMainFrameProvisional, let previous = committedURL, let url = webView.url,
      previous != url,
      AddressIntent.allowsNavigation(to: url)
    else { return }
    webView.evaluateJavaScript("globalThis.location.href", in: nil, in: .defaultClient) {
      [weak self] result in
      guard let self, !isMainFrameProvisional, webView.url == url, committedURL != url,
        let actual = (try? result.get()) as? String, URL(string: actual) == url
      else { return }
      if case .requested = phase { phase = .idle }
      committedURL = url
      retryTarget = nil
      publish(.sameDocument(url, webView.title))
    }
  }

  private func retryDestination(for error: Error, attempt: Attempt) -> Target? {
    if case .history = attempt.target { return attempt.target }
    let error = error as NSError
    let url =
      error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
      ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap { URL(string: $0) }
    return url.flatMap(addressTarget) ?? attempt.target
  }

  private func addressTarget(_ url: URL) -> Target? {
    AddressIntent.allowsNavigation(to: url) ? .address(url) : nil
  }

  private func publishFailure() {
    publish(.failed("The page could not load. Check the address or try reloading."))
  }
}
