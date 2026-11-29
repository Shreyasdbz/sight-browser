// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// AppKit's own controls over the page. The rest of the window belongs to web hit testing.
struct ZenWindowControls: NSViewRepresentable {
  let enabled: Bool

  func makeNSView(context: Context) -> Host { Host() }
  func updateNSView(_ view: Host, context: Context) { view.setEnabled(enabled) }
  static func dismantleNSView(_ view: Host, coordinator: Void) { view.setEnabled(false) }

  final class Host: NSView {
    private var enabled = false
    private weak var decoratedWindow: NSWindow?
    private var addedFullSize = false
    private var originalTransparency = false
    private weak var hiddenChrome: NSView?
    private var chromeWasHidden = false
    private var controls: [NSButton] = []
    private let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if decoratedWindow !== window { restoreWindow() }
      scheduleUpdate()
    }

    func setEnabled(_ value: Bool) {
      guard enabled != value else { return }
      enabled = value
      if value { scheduleUpdate() } else { restoreWindow() }
    }

    private func scheduleUpdate() {
      // Changing the title bar while SwiftUI is mounting the host can re-enter view layout.
      DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
      guard enabled, let window, decoratedWindow !== window else { return }
      decoratedWindow = window
      addedFullSize = !window.styleMask.contains(.fullSizeContentView)
      originalTransparency = window.titlebarAppearsTransparent
      window.titlebarAppearsTransparent = true
      if addedFullSize { window.styleMask.insert(.fullSizeContentView) }
      hideTitlebar()
      let style = window.styleMask.union([.titled, .closable, .miniaturizable, .resizable])
      controls = types.compactMap { type in
        guard let button = NSWindow.standardWindowButton(type, for: style) else { return nil }
        button.target = self
        switch type {
        case .closeButton: button.action = #selector(closeWindow)
        case .miniaturizeButton: button.action = #selector(minimizeWindow)
        default: button.action = #selector(zoomWindow)
        }
        addSubview(button)
        return button
      }
      let center = NotificationCenter.default
      for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                   NSWindow.didDeminiaturizeNotification] {
        center.addObserver(self, selector: #selector(hideTitlebar), name: name, object: window)
      }
      needsLayout = true
    }

    private func restoreWindow() {
      guard let window = decoratedWindow else { return }
      decoratedWindow = nil
      NotificationCenter.default.removeObserver(self, name: nil, object: window)
      controls.forEach { $0.removeFromSuperview() }
      controls.removeAll()
      hiddenChrome?.isHidden = chromeWasHidden
      hiddenChrome = nil
      window.titlebarAppearsTransparent = originalTransparency
      if addedFullSize { window.styleMask.remove(.fullSizeContentView) }
    }

    /// Keep the titled window and its responder chain. Only the native title-bar container
    /// above the content is hidden; otherwise its transparent drag region consumes page clicks.
    @objc private func hideTitlebar() {
      guard let window = decoratedWindow, let content = window.contentView,
        let frameView = content.superview,
        var chrome = window.standardWindowButton(.closeButton)?.superview
      else { return }
      while let parent = chrome.superview, parent !== frameView { chrome = parent }
      guard chrome.superview === frameView, chrome !== content else { return }
      if hiddenChrome !== chrome {
        hiddenChrome?.isHidden = chromeWasHidden
        hiddenChrome = chrome
        chromeWasHidden = chrome.isHidden
      }
      chrome.isHidden = true
    }

    override func layout() {
      super.layout()
      for (index, button) in controls.enumerated() {
        let size = button.fittingSize
        button.frame = NSRect(x: 8 + CGFloat(index) * 20, y: 8,
                              width: max(14, size.width), height: max(14, size.height))
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    @objc private func closeWindow() { window?.performClose(nil) }
    @objc private func minimizeWindow() { window?.miniaturize(nil) }
    @objc private func zoomWindow() {
      guard let window else { return }
      if NSEvent.modifierFlags.contains(.option) {
        window.zoom(nil)
      } else {
        window.toggleFullScreen(nil)
      }
    }
  }
}
