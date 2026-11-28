// SPDX-License-Identifier: MPL-2.0
import AppKit
import WebKit

/// Presents the source tab's live web view without starting another player.
@MainActor
final class FloatingVideoPanel: NSObject, NSWindowDelegate {
  private let webView: WKWebView
  private let onReturn: () -> Void
  private let onClose: () -> Void
  private var panel: NSPanel?

  init(webView: WKWebView, onReturn: @escaping () -> Void, onClose: @escaping () -> Void) {
    self.webView = webView
    self.onReturn = onReturn
    self.onClose = onClose
  }

  func show() {
    guard panel == nil else { return }
    let size = NSSize(width: 480, height: 270)
    let screen = webView.window?.screen ?? NSScreen.main
    let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
    let frame = NSRect(x: area.maxX - size.width - 20, y: area.minY + 20,
                       width: size.width, height: size.height)
    let window = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                         backing: .buffered, defer: false)
    window.title = "Floating Video"
    window.identifier = NSUserInterfaceItemIdentifier("floating-video")
    window.contentMinSize = NSSize(width: 320, height: 160)
    window.isReleasedWhenClosed = false
    window.isFloatingPanel = true
    window.level = .floating
    window.hidesOnDeactivate = false
    window.becomesKeyOnlyIfNeeded = true
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.backgroundColor = .black
    window.delegate = self
    let close = window.standardWindowButton(.closeButton)
    close?.setAccessibilityLabel("Close Floating Video")
    close?.setAccessibilityIdentifier("close-floating-video")

    let button = NSButton(title: "Return to Tab", target: self, action: #selector(returnToTab))
    button.bezelStyle = .rounded
    button.controlSize = .small
    button.setAccessibilityIdentifier("return-to-video-tab")
    button.sizeToFit()
    let accessory = NSTitlebarAccessoryViewController()
    accessory.layoutAttribute = .right
    let bar = NSView(frame: NSRect(x: 0, y: 0, width: button.frame.width + 12,
                                   height: max(button.frame.height, 24)))
    button.frame.origin = NSPoint(x: 4, y: (bar.bounds.height - button.frame.height) / 2)
    bar.addSubview(button)
    accessory.view = bar
    window.addTitlebarAccessoryViewController(accessory)

    guard let container = window.contentView else { return }
    webView.removeFromSuperview()
    webView.frame = container.bounds
    webView.autoresizingMask = [.width, .height]
    container.addSubview(webView)
    panel = window
    window.orderFront(nil)
  }

  /// The browser restores the source tab after its web view leaves the panel.
  func dismiss() {
    guard let window = panel else { return }
    panel = nil
    window.delegate = nil
    if webView.window === window { webView.removeFromSuperview() }
    window.close()
  }

  @objc private func returnToTab() { onReturn() }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    onClose()
    return false
  }
}
