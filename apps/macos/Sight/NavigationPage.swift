// SPDX-License-Identifier: MPL-2.0
import WebKit

/// The displayed view owns zoom, including when Reader replaces a tab's original page.
@MainActor
protocol PageZooming {
  func increasePageZoom()
  func decreasePageZoom()
  func resetPageZoom()
}

extension WKWebView: PageZooming {
  func increasePageZoom() { pageZoom = min(3, max(0.5, pageZoom + 0.1)) }
  func decreasePageZoom() { pageZoom = min(3, max(0.5, pageZoom - 0.1)) }
  func resetPageZoom() { pageZoom = 1 }
}

enum NavigationChange {
  case started
  case committed(URL, String?, restoring: Bool)
  case finished(URL, String?)
  case sameDocument(URL, String?)
  case titleChanged(URL, String?)
  case failed(String)
  case loadEnded
  case terminated
}

/// The window owns tab identity. The adapter owns the live view and navigation history.
@MainActor
protocol NavigationPage: AnyObject {
  var instanceID: UUID { get }
  var contentView: NSView { get }
  var canGoBack: Bool { get }
  var canGoForward: Bool { get }
  func open(_ url: URL, restoring: Bool)
  func goBack()
  func goForward()
  @discardableResult func reload() -> Bool
  func stop()
  func close()
}

extension PageDriver: NavigationPage {
  var contentView: NSView { displayedView }
  var canGoBack: Bool { webView.canGoBack }
  var canGoForward: Bool { webView.canGoForward }
  func close() {}
}

#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF

extension SightCEFPage: PageZooming {}

@MainActor
final class ChromiumPage: NavigationPage {
  let instanceID: UUID
  private let native: SightCEFPage
  private var restoring = false
  private var committed: URL?
  private var lastAddress: URL?
  var contentView: NSView { native }
  var canGoBack: Bool { native.canGoBack }
  var canGoForward: Bool { native.canGoForward }

  init(instanceID: UUID, context: SightCEFContext,
       onDownload: @escaping (SightCEFDownload, String) -> Void, publish: @escaping (NavigationChange) -> Void) {
    self.instanceID = instanceID
    native = SightCEFPage(context: context)
    native.downloadRequested = onDownload
    native.changed = { [weak self] event, value in
      guard let self else { return }
      switch event {
      case .committed:
        guard let value, let url = URL(string: value), url != committed else { return }
        committed = url
        lastAddress = url
        publish(.committed(url, nil, restoring: restoring))
        restoring = false
      case .title:
        if let committed { publish(.titleChanged(committed, value)) }
      case .loading: publish(.started)
      case .idle: publish(.loadEnded)
      case .failed: publish(.failed("The Chromium development tab could not load this fixture."))
      case .terminated:
        committed = nil
        publish(.terminated)
      @unknown default: break
      }
    }
  }

  func open(_ url: URL, restoring: Bool) {
    self.restoring = restoring
    lastAddress = url
    native.open(url)
  }
  func goBack() { native.goBack() }
  func goForward() { native.goForward() }
  func reload() -> Bool {
    if committed != nil {
      native.reload()
    } else if let lastAddress {
      open(lastAddress, restoring: false)
    } else {
      return false
    }
    return true
  }
  func stop() { native.stop() }
  func close() { native.close() }
}
#endif
