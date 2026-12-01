// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import WebKit

/// A window-modal web preview. Only explicit promotion creates a tab or records a visit.
@MainActor
final class LinkPeek: NSObject {
  enum Exit {
    case dismiss, promote(URL), invalidate
  }

  let source: PageDriver
  private let initialURL: URL
  private let initialGeneration: Int
  private let rules: WKContentRuleList?
  private let awaitRules: () async -> Void
  private let onEnd: (LinkPeek, Exit) -> Void
  private let panel = NSPanel()
  private let heading = NSTextField(labelWithString: "")
  private let origin = NSTextField(labelWithString: "")
  private let promote = NSButton()
  private var destination: URL?
  private var exit: Exit?
  private var monitor: Any?

  private(set) lazy var page = PageDriver(
    dataStore: source.webView.configuration.websiteDataStore, trackerRules: rules,
    awaitTrackerRules: awaitRules, publish: { [weak self] change in self?.receive(change) })

  init(source: PageDriver, url: URL, rules: WKContentRuleList?, awaitRules: @escaping () async -> Void,
       onEnd: @escaping (LinkPeek, Exit) -> Void) {
    self.source = source
    initialURL = url
    initialGeneration = source.documentGeneration
    self.rules = rules
    self.awaitRules = awaitRules
    self.onEnd = onEnd
  }

  private static let focusWorld = WKContentWorld.world(name: "Sight Peek Focus")

  /// Pointer activation normally focuses the link before the navigation delegate is called.
  /// Keep a one-use selection in the document. No page text crosses into the browser.
  static func installFocusCapture(in configuration: WKWebViewConfiguration) {
    let script = """
      (() => {
        const capture = () => { \(WKWebView.captureFocusedElement) };
        let pending, timer, restore;
        const clear = () => { clearTimeout(timer); pending = null; };
        addEventListener('mousedown', e => {
          clear();
          if (!e.isTrusted || e.button !== 0 || !e.shiftKey || e.metaKey || e.ctrlKey || e.altKey) return;
          const link = e.composedPath().find(el => el instanceof HTMLAnchorElement);
          if (!link || link.hasAttribute('download') || !['http:', 'https:'].includes(link.protocol)) return;
          pending = {url: link.href, restore: capture()};
          timer = setTimeout(clear, 3000);
        }, true);
        addEventListener('keydown', clear, true);
        globalThis.beginPeek = url => {
          restore = (pending?.url === url ? pending.restore : null) || capture();
          clear();
        };
        globalThis.endPeek = apply => {
          const action = restore;
          restore = null;
          if (apply) action?.();
        };
      })();
      """
    configuration.userContentController.addUserScript(WKUserScript(
      source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: focusWorld))
  }

  func restoreSourceFocus() { finishFocus(apply: true) }

  private func finishFocus(apply: Bool) {
    guard source.documentGeneration == initialGeneration else { return }
    source.webView.callAsyncJavaScript("globalThis.endPeek?.(apply)", arguments: ["apply": apply],
      in: nil, in: Self.focusWorld, completionHandler: nil)
  }

  func present(in parent: NSWindow) {
    source.webView.callAsyncJavaScript("globalThis.beginPeek?.(url)", arguments: ["url": initialURL.absoluteString],
      in: nil, in: Self.focusWorld, completionHandler: nil)
    let isPrivate = !source.webView.configuration.websiteDataStore.isPersistent
    let label = isPrivate ? "Private Peek" : "Peek"
    panel.title = label
    panel.identifier = NSUserInterfaceItemIdentifier("link-peek")
    panel.isRestorable = false
    panel.isReleasedWhenClosed = false
    panel.styleMask = [.titled, .fullSizeContentView]
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.setContentSize(NSSize(width: min(820, max(360, parent.frame.width - 48)),
                                height: min(620, max(240, parent.frame.height - 110))))
    let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)!,
                         target: self, action: #selector(closePreview))
    close.bezelStyle = .accessoryBarAction
    close.toolTip = "Close Peek (Esc)"
    close.setAccessibilityLabel("Close Peek")
    close.setAccessibilityIdentifier("close-peek")
    promote.title = "Open in Tab"
    promote.image = NSImage(systemSymbolName: "arrow.up.forward.square", accessibilityDescription: nil)
    promote.imagePosition = .imageLeading
    promote.bezelStyle = .rounded
    promote.target = self
    promote.action = #selector(openInTab)
    promote.setAccessibilityIdentifier("promote-peek")
    promote.isEnabled = false

    heading.stringValue = label
    heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    origin.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    origin.textColor = .secondaryLabelColor
    origin.lineBreakMode = .byTruncatingTail
    heading.lineBreakMode = .byTruncatingTail
    origin.stringValue = WebOrigin(initialURL)?.displayName ?? ""
    let identity = NSStackView(views: [heading, origin])
    identity.orientation = .vertical
    identity.alignment = .leading
    identity.spacing = 2
    let chrome = NSView()
    for child in [close, identity, promote] {
      child.translatesAutoresizingMaskIntoConstraints = false
      chrome.addSubview(child)
    }
    let divider = NSBox()
    divider.boxType = .separator
    guard let content = panel.contentView else { return }
    let web = page.webView
    for view in [chrome, divider, web] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }
    NSLayoutConstraint.activate([
      close.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
      close.centerYAnchor.constraint(equalTo: chrome.centerYAnchor),
      identity.leadingAnchor.constraint(equalTo: close.trailingAnchor, constant: 10),
      identity.centerYAnchor.constraint(equalTo: chrome.centerYAnchor),
      identity.trailingAnchor.constraint(lessThanOrEqualTo: promote.leadingAnchor, constant: -12),
      promote.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
      promote.centerYAnchor.constraint(equalTo: chrome.centerYAnchor),
      chrome.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
      chrome.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
      chrome.topAnchor.constraint(equalTo: content.topAnchor), chrome.heightAnchor.constraint(equalToConstant: 54),
      divider.topAnchor.constraint(equalTo: chrome.bottomAnchor), divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      web.topAnchor.constraint(equalTo: divider.bottomAnchor), web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      web.leadingAnchor.constraint(equalTo: content.leadingAnchor), web.trailingAnchor.constraint(equalTo: content.trailingAnchor)
    ])
    panel.initialFirstResponder = close
    close.nextKeyView = promote
    promote.nextKeyView = web
    web.nextKeyView = close
    parent.beginSheet(panel) { [self] _ in
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      panel.orderOut(nil)
      onEnd(self, exit ?? .invalidate)
    }
    panel.makeFirstResponder(close)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === panel, event.keyCode == 53,
        event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return event }
      end(.dismiss)
      return nil
    }
    page.open(initialURL)
  }

  private func receive(_ change: NavigationChange) {
    guard exit == nil else { return }
    switch change {
    case .started:
      destination = nil
      origin.toolTip = nil
    case .committed(let url, _, _), .sameDocument(let url, _), .finished(let url, _):
      destination = url
      origin.stringValue = WebOrigin(url)?.displayName ?? ""
      origin.toolTip = url.absoluteString
    case .terminated, .failed:
      destination = nil
      origin.stringValue = "Page unavailable"
      origin.toolTip = nil
    default: break
    }
    promote.isEnabled = destination != nil
  }

  @objc private func closePreview() { end(.dismiss) }
  @objc private func openInTab() {
    if let destination, destination == page.webView.url { end(.promote(destination)) }
  }

  func end(_ action: Exit) {
    guard exit == nil else { return }
    exit = action
    switch action {
    case .dismiss: break
    case .invalidate, .promote: finishFocus(apply: false)
    }
    page.webView.stopLoading()
    panel.sheetParent?.endSheet(panel)
  }
}
