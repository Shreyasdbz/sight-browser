// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// AppKit window controls for layouts whose content extends to the top of the window.
struct BrowserWindowControls: NSViewRepresentable {
  static let width: CGFloat = 70
  static let height: CGFloat = 30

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
      if addedFullSize { setFullSizeContent(true, in: window) }
      let style = window.styleMask
      controls = types.compactMap { type in
        guard let button = NSWindow.standardWindowButton(type, for: style) else { return nil }
        button.target = self
        switch type {
        case .closeButton: button.action = #selector(closeWindow)
        case .miniaturizeButton: button.action = #selector(minimizeWindow)
        default: button.action = #selector(zoomWindow)
        }
        button.isEnabled = window.standardWindowButton(type)?.isEnabled ?? false
        addSubview(button)
        return button
      }
      updateChrome()
      let center = NotificationCenter.default
      for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                   NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
        center.addObserver(self, selector: #selector(updateChrome), name: name, object: window)
      }
      needsLayout = true
    }

    private func restoreWindow() {
      guard let window = decoratedWindow else { return }
      decoratedWindow = nil
      NotificationCenter.default.removeObserver(self, name: nil, object: window)
      controls.forEach { $0.removeFromSuperview() }
      controls.removeAll()
      restoreTitlebar()
      window.titlebarAppearsTransparent = originalTransparency
      if addedFullSize { setFullSizeContent(false, in: window) }
    }

    private func setFullSizeContent(_ enabled: Bool, in window: NSWindow) {
      let frame = window.frame
      if enabled { window.styleMask.insert(.fullSizeContentView) }
      else { window.styleMask.remove(.fullSizeContentView) }
      if window.frame != frame { window.setFrame(frame, display: true) }
    }

    /// Keep the titled window and its responder chain. Only the native title-bar container
    /// above the content is hidden; otherwise its transparent drag region consumes page clicks.
    private func titlebarContainer(for window: NSWindow) -> NSView? {
      guard let content = window.contentView, let frameView = content.superview,
        var chrome = window.standardWindowButton(.closeButton)?.superview
      else { return nil }
      while let parent = chrome.superview, parent !== frameView { chrome = parent }
      return chrome.superview === frameView && chrome !== content ? chrome : nil
    }

    private func restoreTitlebar() {
      hiddenChrome?.isHidden = chromeWasHidden
      hiddenChrome = nil
    }

    @objc private func updateChrome() {
      guard let window = decoratedWindow else { return }
      let fullScreen = window.styleMask.contains(.fullScreen)
      if controls.count == types.count, let chrome = titlebarContainer(for: window) {
        if hiddenChrome !== chrome {
          restoreTitlebar()
          hiddenChrome = chrome
          chromeWasHidden = chrome.isHidden
        }
        if !chrome.isHidden { chrome.isHidden = true }
      } else {
        restoreTitlebar()
        // Fullscreen reparents the system title bar into the menu-bar window.
        // Keep an exit control over the page even when AppKit retracts its bar.
        if !fullScreen || controls.count != types.count {
          controls.forEach { $0.isHidden = true }
          return
        }
      }

      for (button, type) in zip(controls, types) {
        button.isHidden = false
        if fullScreen && type == .zoomButton {
          button.isEnabled = window.attachedSheet == nil
        } else {
          button.isEnabled = window.standardWindowButton(type)?.isEnabled ?? false
        }
      }
    }

    override func layout() {
      super.layout()
      updateChrome()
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
    @objc private func minimizeWindow() { window?.performMiniaturize(nil) }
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
