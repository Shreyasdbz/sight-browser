// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import WebKit

/// Appends Safari's compatibility tokens while letting WebKit supply the base user agent.
enum BrowserUserAgent {
  static let applicationName: String = {
    let safari = Bundle(path: "/Applications/Safari.app")
    let version = safari?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let safariMajor = version?.split(separator: ".").first.flatMap { Int($0) }
    let macOSMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    let bundledSafariMajor = macOSMajor >= 26 ? macOSMajor : 18
    return "Version/\(safariMajor ?? bundledSafariMajor) Safari/605.1.15"
  }()
}

/// Tracks the main frame separately from WebKit's aggregate loading indicator.
/// Requests hold retry metadata but do not start or replace the active main-frame
/// load until WebKit sends a provisional callback. Only a matching commit may
/// replace the URL during a provisional load. URL observations
/// for other changes are checked against the rendered main frame, not subresources
/// or the history cursor. Retry targets never replace the last committed URL.
@MainActor
final class PageDriver: NSObject, WKNavigationDelegate, WKUIDelegate {

  private enum Direction {
    case back
    case forward
  }

  private enum Target {
    case address(URL)
    case history(WKBackForwardListItem)
    case directionalHistory(Direction, from: WKBackForwardListItem)

    var url: URL? {
      switch self {
      case .address(let url): url
      case .history(let item): item.url
      case .directionalHistory: nil
      }
    }
  }

  private struct Attempt {
    let navigation: WKNavigation?
    let target: Target?
    let restoring: Bool
  }

  private enum Phase {
    case idle
    case provisional(Attempt)
    case committed(WKNavigation?)
  }

  private let floatingVideo = FloatingVideo()
  var onFloatingVideoEnded: (() -> Void)? {
    get { floatingVideo.onEnded }
    set { floatingVideo.onEnded = newValue }
  }

  /// Starts floating only a loaded video in this selected page's main document.
  func prepareFloatingVideo() async -> Bool {
    guard isSelected(), !isExtensionPage, reader.view == nil, requested == nil,
      !isMainFrameProvisional, webView.fullscreenState == .notInFullscreen,
      let url = committedURL, WebOrigin(url) != nil, webView.url == url
    else { return false }
    let generation = documentGeneration
    let request = UUID().uuidString
    guard await floatingVideo.prepare(in: webView, url: url, request: request),
      floatingVideo.matches(request)
    else { return false }
    guard !Task.isCancelled, isSelected(), documentGeneration == generation, requested == nil,
      !isMainFrameProvisional, committedURL == url, webView.url == url,
      reader.view == nil, webView.fullscreenState == .notInFullscreen
    else { floatingVideo.end(); return false }
    return true
  }

  /// Restores the source player without replacing or seeking its media.
  func endFloatingVideo() { floatingVideo.end() }

  let reader = ArticleReader()
  var displayedView: WKWebView { reader.view ?? webView }
  var canReadArticle: Bool {
    guard let committedURL else { return false }
    return isSelected() && !isExtensionPage && requested == nil && !isMainFrameProvisional
      && webView.url == committedURL && AddressIntent.allowsNavigation(to: committedURL)
  }

  let webView: WKWebView
  let instanceID: UUID
  private let publish: (NavigationChange) -> Void
  private let isSelected: () -> Bool
  private let awaitTrackerRules: () async -> Void
  private var attachedTrackerRules: WKContentRuleList?
  private let onLinkTab: (URL, Bool) -> Void
  private let onDownload: (WKDownload, NSWindow?) -> Void
  private weak var extensionContext: WKWebExtensionContext?
  let isExtensionPage: Bool
  var isUnavailableExtensionPage: Bool { isExtensionPage && extensionContext?.isLoaded != true }
  // Invalidate pending document-scoped operations on navigation, termination or permission reset.
  private(set) var documentGeneration = 0
  private var pendingWakeURL: URL?
  private(set) var releaseScrollPosition: CGPoint?
  private var wakeScroll: (url: URL, point: CGPoint)?
  private var pendingNonGet = false
  private var nonGetDocument = false
  private var routedDocument = false
  private var mediaConsentPending = false
  private(set) var paletteText: String?
  private var paletteGeneration = UUID()
  private var paletteResponseNavigation: WKNavigation?
  private var paletteDocumentEligible = false

  func invalidatePaletteText() {
    paletteGeneration = UUID()
    paletteText = nil
  }

  /// Reads WebKit’s estimate for the already loaded regular origin. Missing estimates are unknown.
  func storageEstimate() async -> (origin: String, bytes: Int64)? {
    guard let origin = storageEstimateOrigin else { return nil }
    let generation = documentGeneration
    let script = """
      if (location.origin !== expectedOrigin || !navigator.storage?.estimate) return null;
      const {usage} = await navigator.storage.estimate();
      return location.origin === expectedOrigin && Number.isSafeInteger(usage) && usage >= 0
        ? usage : null;
      """
    let result = try? await webView.callAsyncJavaScript(
      script, arguments: ["expectedOrigin": origin], in: nil, contentWorld: .defaultClient)
    guard !Task.isCancelled, generation == documentGeneration, storageEstimateOrigin == origin,
      let value = result as? NSNumber, let bytes = Int64(exactly: value.doubleValue), bytes >= 0
    else { return nil }
    return (origin, bytes)
  }

  /// A settled HTTP(S) main document, including when Reader covers its view.
  var settledWebURL: URL? {
    guard !isExtensionPage, case .idle = phase, requested == nil, let committedURL,
      webView.url == committedURL, WebOrigin(committedURL) != nil else { return nil }
    return committedURL
  }

  /// The origin of a settled main frame that can be queried without opening or navigating a page.
  var storageEstimateOrigin: String? {
    guard webView.configuration.websiteDataStore.isPersistent, let url = settledWebURL else { return nil }
    return WebOrigin(url)?.displayName
  }

  /// Synchronous checks are repeated immediately before dropping a view.
  var immediateReleaseBlocker: String? {
    if isSelected() { return "Selected tab" }
    if !webView.configuration.websiteDataStore.isPersistent { return "Private tab" }
    if isExtensionPage { return "Extension page" }
    if reader.view != nil { return "Reader is open" }
    if floatingVideo.isActive { return "Video is floating" }
    if mediaConsentPending { return "Permission request in progress" }
    if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none {
      return "Camera or microphone capture"
    }
    if webView.fullscreenState != .notInFullscreen { return "Fullscreen content" }
    if nonGetDocument { return "Page was opened by a form submission" }
    if routedDocument { return "Page may contain interactive work" }
    if pendingWakeURL != nil || webView.isLoading || storageEstimateOrigin == nil {
      return "Page is still loading or unavailable"
    }
    if retryTarget != nil { return "Navigation needs attention" }
    return nil
  }

  func releaseBlocker() async -> String? {
    releaseScrollPosition = nil
    if let blocker = immediateReleaseBlocker { return blocker }
    guard let url = committedURL else { return PageReleaseSafety.unavailable }
    let generation = documentGeneration
    let activity = await PageReleaseSafety.inspect(webView, url: url)
    guard !Task.isCancelled, generation == documentGeneration, committedURL == url else {
      return "Page changed during inspection"
    }
    if let blocker = immediateReleaseBlocker { return blocker }
    switch activity {
    case .clean(let point): releaseScrollPosition = point; return nil
    case .blocked(let reason): return reason
    }
  }

  /// Index bounded main-frame prose only. Skip editable, hidden and embedded subtrees.
  func capturePaletteText(for url: URL, updated: @escaping @MainActor () -> Void) {
    guard canCapturePaletteText(for: url) else { return }
    let generation = paletteGeneration
    let script = """
      (() => {
        if (!document.body || document.designMode.toLowerCase() === 'on') return '';
        const skip = 'head,input,textarea,select,button,form,script,style,noscript,iframe,object,embed,template,dialog:not([open]),[contenteditable],[role~=textbox i],[role~=searchbox i],[aria-hidden=true i],[hidden],[inert]';
        let text = '', examined = 0;
        function visit(node, depth) {
          if (++examined > 4000 || depth > 64 || text.length >= 8192) return;
          if (node.nodeType === Node.TEXT_NODE) {
            const value = node.nodeValue.slice(0, 8192 - text.length).trim();
            if (value) text += value + ' ';
          } else if (node.nodeType === Node.ELEMENT_NODE && !node.matches(skip)) {
            const style = getComputedStyle(node);
            if (style.display === 'none' || style.visibility !== 'visible' || style.opacity === '0'
                || style.contentVisibility === 'hidden' || node.isContentEditable) return;
            if (node.localName === 'details' && !node.open) {
              for (let child = node.firstChild; child && ++examined < 4000; child = child.nextSibling) {
                if (child.localName === 'summary') { visit(child, depth + 1); break; }
              }
              return;
            }
            for (let child = node.firstChild; child && examined < 4000 && text.length < 8192; child = child.nextSibling)
              visit(child, depth + 1);
          }
        }
        visit(document.documentElement, 0);
        return text.trim();
      })()
      """
    webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
      guard let self, paletteGeneration == generation, canCapturePaletteText(for: url),
        case .success(let value) = result, let text = value as? String
      else { return }
      paletteText = text
      updated()
    }
  }

  private func canCapturePaletteText(for url: URL) -> Bool {
    paletteDocumentEligible && requested == nil && !isMainFrameProvisional
      && webView.url == url && committedURL == url
  }

  private(set) var committedURL: URL?
  private var phase = Phase.idle
  private var requested: Attempt?
  private var stoppedNavigation: WKNavigation?
  private var retryTarget: Target?
  private var titleObservation: NSKeyValueObservation?
  private var urlObservation: NSKeyValueObservation?

  var isMainFrameProvisional: Bool {
    if case .provisional = phase { return true }
    return false
  }

  init(
    dataStore: WKWebsiteDataStore, instanceID: UUID = UUID(),
    extensionController: WKWebExtensionController? = nil,
    extensionContext: WKWebExtensionContext? = nil,
    extensionConfiguration: WKWebViewConfiguration? = nil,
    trackerRules: WKContentRuleList? = nil,
    awaitTrackerRules: @escaping () async -> Void = {},
    isSelected: @escaping () -> Bool = { false },
    onLinkTab: @escaping (URL, Bool) -> Void = { _, _ in },
    onDownload: @escaping (WKDownload, NSWindow?) -> Void = { download, _ in download.cancel(nil) },
    publish: @escaping (NavigationChange) -> Void
  ) {
    self.publish = publish
    self.instanceID = instanceID
    self.onLinkTab = onLinkTab
    self.isSelected = isSelected
    self.onDownload = onDownload
    self.extensionContext = extensionContext
    self.awaitTrackerRules = awaitTrackerRules
    isExtensionPage = extensionConfiguration != nil
    let configuration = extensionConfiguration ?? WKWebViewConfiguration()
    if extensionConfiguration == nil {
      configuration.applicationNameForUserAgent = BrowserUserAgent.applicationName
      configuration.websiteDataStore = dataStore
      configuration.webExtensionController = extensionController
      if dataStore.isPersistent { PageReleaseSafety.install(in: configuration) }
    }
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    setTrackerRules(trackerRules)
    webView.navigationDelegate = self
    webView.uiDelegate = self
    titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.publishCurrentTitle() }
    }
    urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.publishSameDocumentURL() }
    }
  }

  /// Replaces only Sight's list, preserving content installed by other owners.
  func setTrackerRules(_ rules: WKContentRuleList?) {
    guard !isExtensionPage, rules !== attachedTrackerRules else { return }
    let controller = webView.configuration.userContentController
    if let attachedTrackerRules { controller.remove(attachedTrackerRules) }
    if let rules { controller.add(rules) }
    attachedTrackerRules = rules
  }

  func open(_ url: URL, restoring: Bool = false) {
    guard allowsPageURL(url) else {
      publish(.failed("Only HTTP and HTTPS pages can be opened."))
      return
    }
    load(URLRequest(url: url), restoring: restoring)
  }

  /// Applies this tab’s in-memory WebKit history, or restores its saved web address.
  func wake(state: Any, url: URL, scrollPosition: CGPoint? = nil) {
    guard allowsPageURL(url), committedURL == nil, requested == nil else { return }
    wakeScroll = scrollPosition.map { (url, $0) }
    pendingWakeURL = url
    webView.interactionState = state
    // An unrecognized interaction state is ignored by WebKit and sends no navigation callbacks.
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(750))
      guard let self, pendingWakeURL == url, !webView.isLoading else { return }
      pendingWakeURL = nil
      open(url, restoring: true)
    }
  }

  private func load(_ request: URLRequest, restoring: Bool = false) {
    begin(webView.load(request), target: request.url.map(Target.address), restoring: restoring)
  }

  @discardableResult
  private func begin(_ navigation: WKNavigation?, target: Target?, restoring: Bool = false) -> Bool
  {
    guard let navigation else { return false }
    floatingVideo.end(notify: true)
    pendingWakeURL = nil
    if !restoring { wakeScroll = nil }
    documentGeneration += 1
    retryTarget = nil
    reader.dismiss()
    invalidatePaletteText()
    requested = Attempt(navigation: navigation, target: target, restoring: restoring)
    return true
  }

  func goBack() { traverse(.back) }

  func goForward() { traverse(.forward) }

  @discardableResult
  private func traverse(_ direction: Direction) -> Bool {
    let history = webView.backForwardList
    guard let origin = history.currentItem else { return false }
    let candidates = direction == .back ? history.backList : history.forwardList
    let navigation = direction == .back ? webView.goBack() : webView.goForward()
    guard let navigation else { return false }
    let matching = candidates.filter { $0.url == webView.url }
    let target: Target =
      matching.count == 1 ? .history(matching[0]) : .directionalHistory(direction, from: origin)
    return begin(navigation, target: target)
  }

  /// Retries unfinished navigation or reloads the current document.
  func reload() -> Bool {
    let currentItem = webView.backForwardList.currentItem
    switch retryTarget {
    case .address(let url):
      open(url)
      return true
    case .history(let item):
      if begin(webView.go(to: item), target: .history(item)) { return true }
    case .directionalHistory(let direction, let origin):
      if currentItem === origin, traverse(direction) { return true }
    case nil:
      break
    }

    return reloadDocument(fromOrigin: false)
  }

  func reloadFromOrigin() {
    _ = reloadDocument(fromOrigin: true)
  }

  private func reloadDocument(fromOrigin: Bool) -> Bool {
    // A same-document traversal can move the cursor while the document is still loading.
    guard let committedURL else { return false }
    let target = webView.backForwardList.currentItem.map(Target.history) ?? .address(committedURL)
    let navigation = fromOrigin ? webView.reloadFromOrigin() : webView.reload()
    return begin(navigation, target: target)
  }

  func stop() {
    let attempt: Attempt?
    if case .provisional(let active) = phase {
      attempt = active
    } else {
      attempt = requested
    }
    if let attempt {
      stoppedNavigation = attempt.navigation
      retryTarget = attempt.target
    }
    phase = .idle
    requested = nil
    webView.stopLoading()
    publishSameDocumentURL()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    guard let url = navigationAction.request.url else { return .cancel }
    let isWebAddress = AddressIntent.allowsNavigation(to: url)
    let scheme = url.scheme?.lowercased()
    let modifiers = navigationAction.modifierFlags.intersection([.command, .shift, .control, .option])
    if navigationAction.navigationType == .linkActivated, modifiers == .command || modifiers == [.command, .shift],
      !navigationAction.shouldPerformDownload, !isExtensionPage {
      if isSelected(), isWebAddress, navigationAction.request.httpMethod == "GET" {
        onLinkTab(url, navigationAction.modifierFlags.contains(.shift))
      }
      return .cancel
    }
    if navigationAction.targetFrame?.isMainFrame == true {
      pendingNonGet = navigationAction.request.httpMethod?.uppercased() != "GET"
    }
    if navigationAction.shouldPerformDownload {
      guard isSelected(), navigationAction.sourceFrame.isMainFrame,
        isWebAddress || scheme == "blob" || scheme == "data"
      else { return .cancel }
      return .download
    }
    if isExtensionPage, navigationAction.targetFrame?.isMainFrame != false {
      return allowsPageURL(url) ? .allow : .cancel
    }
    if isWebAddress {
      if navigationAction.targetFrame?.isMainFrame == true { await awaitTrackerRules() }
      return .allow
    }
    if navigationAction.targetFrame?.isMainFrame == false,
      scheme == "about" || scheme == "blob" || scheme == "data"
    {
      return .allow
    }
    if navigationAction.targetFrame?.isMainFrame != false {
      publish(.failed("Sight did not open a non-web address."))
    }
    return .cancel
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
  ) async -> WKNavigationResponsePolicy {
    guard navigationResponse.isForMainFrame,
      let response = navigationResponse.response as? HTTPURLResponse,
      let url = response.url, AddressIntent.allowsNavigation(to: url)
    else { return .allow }
    let disposition = response.value(forHTTPHeaderField: "Content-Disposition")?
      .split(separator: ";", maxSplits: 1).first?
      .trimmingCharacters(in: .whitespaces).lowercased()
    if disposition == "attachment" || !navigationResponse.canShowMIMEType {
      guard isSelected() else { return .cancel }
      return .download
    }
    // A WebKit finish also fires for rendered HTTP error pages and other formats.
    // Bind approval to this main-frame navigation; a same-document URL keeps the response.
    if case .provisional(let attempt) = phase, !isExtensionPage,
      webView.configuration.websiteDataStore.isPersistent, WebOrigin(url) != nil,
      (200..<300).contains(response.statusCode),
      ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? "")
    {
      paletteResponseNavigation = attempt.navigation
    }
    return .allow
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    beginDownload(download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    beginDownload(download)
  }

  private func beginDownload(_ download: WKDownload) {
    guard isSelected() else {
      download.cancel(nil)
      return
    }
    phase = .idle
    requested = nil
    retryTarget = nil
    publish(.loadEnded)
    onDownload(download, webView.window)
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

  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
    initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision {
    guard let origin = WebOrigin(scheme: origin.protocol, host: origin.host, port: origin.port),
      let window = webView.window
    else { return .deny }
    let capability: String
    switch type {
    case .camera: capability = "camera"
    case .microphone: capability = "microphone"
    case .cameraAndMicrophone: capability = "camera and microphone"
    @unknown default: return .deny
    }
    return await authorizeMedia(origin, mainFrame: frame.isMainFrame) {
      let alert = NSAlert()
      alert.messageText = "Allow access to your \(capability)?"
      alert.informativeText = "\(origin.displayName) is requesting access for this page."
      alert.addButton(withTitle: "Don't Allow")
      alert.addButton(withTitle: "Allow").keyEquivalent = ""
      return await withCheckedContinuation { reply in
        alert.beginSheetModal(for: window) { response in
          reply.resume(returning: response == .alertSecondButtonReturn)
        }
      }
    }
  }

  /// Revalidates the active document after asynchronous consent.
  func authorizeMedia(
    _ origin: WebOrigin, mainFrame: Bool, consent: () async -> Bool
  ) async -> WKPermissionDecision {
    guard mainFrame, !mediaConsentPending, canAuthorizeMedia(origin) else { return .deny }
    let epoch = documentGeneration
    mediaConsentPending = true
    defer { mediaConsentPending = false }
    guard await consent(), epoch == documentGeneration, canAuthorizeMedia(origin)
    else { return .deny }
    return .grant
  }

  /// Stops current capture and clears WebKit's cached access without replacing the page.
  func revokeMediaPermissions() {
    documentGeneration += 1
    webView.setCameraCaptureState(.none, completionHandler: nil)
    webView.setMicrophoneCaptureState(.none, completionHandler: nil)
  }

  private func canAuthorizeMedia(_ origin: WebOrigin) -> Bool {
    isSelected() && requested == nil && !isMainFrameProvisional && origin.canRequestMedia
      && committedURL.flatMap(WebOrigin.init) == origin
      && webView.url.flatMap(WebOrigin.init) == origin
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if let stoppedNavigation, stoppedNavigation == navigation { return }
    floatingVideo.end(notify: true)
    paletteResponseNavigation = nil
    paletteDocumentEligible = false
    reader.dismiss()
    documentGeneration += 1
    let matched = requested.flatMap { $0.navigation == navigation ? $0 : nil }
    let target = matched?.target ?? webView.url.flatMap(addressTarget)
    requested = nil
    retryTarget = nil
    let restoring = matched?.restoring ?? (pendingWakeURL != nil)
    if !restoring { wakeScroll = nil }
    phase = .provisional(Attempt(navigation: navigation, target: target, restoring: restoring))
    pendingWakeURL = nil
    publish(.started)
  }

  func webView(
    _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    guard case .provisional(let attempt) = phase, attempt.navigation == navigation,
      case .address = attempt.target, let url = webView.url, let target = addressTarget(url)
    else { return }
    phase = .provisional(
      Attempt(navigation: navigation, target: target, restoring: attempt.restoring))
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard case .provisional(let attempt) = phase, navigation == attempt.navigation,
      let url = webView.url, allowsPageURL(url)
    else { return }
    phase = .committed(navigation)
    nonGetDocument = pendingNonGet
    routedDocument = false
    paletteDocumentEligible = navigation != nil && navigation == paletteResponseNavigation
    paletteResponseNavigation = nil
    committedURL = url
    publish(.committed(url, webView.title, restoring: attempt.restoring))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard case .committed(let active) = phase, navigation == active, let url = committedURL
    else { return }
    phase = .idle
    if let position = wakeScroll, position.url == url, webView.url == url {
      let script = """
        const lifetime = new AbortController();
        const cancel = () => lifetime.abort();
        for (const event of ['pagehide', 'popstate', 'hashchange'])
          addEventListener(event, cancel, {capture: true, signal: lifetime.signal});
        globalThis.navigation?.addEventListener('currententrychange', cancel, {signal: lifetime.signal});
        const restore = () => {
          if (lifetime.signal.aborted) return;
          if (location.href !== expected || globalThis.sightCanRestoreScroll !== true) { cancel(); return; }
          if ((scrollX === 0 || scrollX === x) && (scrollY === 0 || scrollY === y))
            window.scrollTo({left: x, top: y, behavior: 'instant'});
        };
        restore();
        // WebKit can apply its own history scroll position after didFinish, during the first layouts.
        for (const delay of [75, 250]) setTimeout(restore, delay);
        setTimeout(() => { restore(); cancel(); }, 600);
        """
      webView.callAsyncJavaScript(script, arguments: [
        "expected": url.absoluteString, "x": position.point.x, "y": position.point.y,
      ], in: nil, in: .defaultClient, completionHandler: nil)
    }
    wakeScroll = nil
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
    let attempt: Attempt
    let endedActiveLoad: Bool
    if case .provisional(let active) = phase, active.navigation == navigation {
      attempt = active
      phase = .idle
      endedActiveLoad = true
    } else if let requested, requested.navigation == navigation {
      attempt = requested
      self.requested = nil
      endedActiveLoad = false
    } else {
      return
    }
    let failure = error as NSError
    // WebKit can interrupt the provisional frame before handing off an attachment
    // to WKDownload. The policy interruption does not indicate a failed page load.
    let interruptedByPolicy = failure.domain == "WebKitErrorDomain" && failure.code == 102
    if failure.code == NSURLErrorCancelled || interruptedByPolicy {
      if endedActiveLoad { publish(.loadEnded) }
    } else {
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
    floatingVideo.end(notify: true)
    documentGeneration += 1
    reader.dismiss()
    committedURL = nil
    paletteDocumentEligible = false
    phase = .idle
    requested = nil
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
      allowsPageURL(url)
    else { return }
    webView.evaluateJavaScript("globalThis.location.href", in: nil, in: .defaultClient) {
      [weak self] result in
      guard let self, !isMainFrameProvisional, webView.url == url, committedURL != url,
        let actual = (try? result.get()) as? String, URL(string: actual) == url
      else { return }
      if requested?.target?.url == url { requested = nil }
      floatingVideo.end(notify: true)
      documentGeneration += 1
      reader.dismiss()
      if previous.absoluteString.components(separatedBy: "#").first != url.absoluteString.components(separatedBy: "#").first {
        routedDocument = true
      }
      committedURL = url
      retryTarget = nil
      publish(.sameDocument(url, webView.title))
    }
  }

  private func retryDestination(for error: Error, attempt: Attempt) -> Target? {
    switch attempt.target {
    case .history, .directionalHistory: return attempt.target
    case .address, nil: break
    }
    let error = error as NSError
    let url =
      error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
      ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap { URL(string: $0) }
    return url.flatMap(addressTarget) ?? attempt.target
  }

  private func addressTarget(_ url: URL) -> Target? {
    allowsPageURL(url) ? .address(url) : nil
  }

  private func allowsPageURL(_ url: URL) -> Bool {
    guard isExtensionPage else { return AddressIntent.allowsNavigation(to: url) }
    guard let extensionContext, extensionContext.isLoaded else { return false }
    let base = extensionContext.baseURL
    return url.scheme == base.scheme && url.host == base.host && url.port == base.port
      && url.user == nil && url.password == nil
  }

  private func publishFailure() {
    publish(.failed("The page could not load. Check the address or try reloading."))
  }
}
