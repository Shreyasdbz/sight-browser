// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI

/// The desktop entry point owns one restorable browser window.
@main
@MainActor
struct SightApp: App {
  @NSApplicationDelegateAdaptor(SightDelegate.self) private var delegate

  var body: some Scene {
    Window("Sight", id: "sight-browser") {
      BrowserView(browser: delegate.browser)
        .frame(minWidth: 640, minHeight: 420)
        .focusedSceneValue(\.sightBrowserWindow, true)
        .task { await delegate.browser.start() }
        .onDisappear { delegate.browser.endFloatingVideo() }
        .onOpenURL { delegate.browser.openExternalLink($0) }
    }
    .defaultSize(width: 1000, height: 680)
    .commands { BrowserCommands(browser: delegate.browser) }

    Settings { BrowserAppearanceSettings(appearance: delegate.browser.appearance, browser: delegate.browser) }
  }
}

@MainActor
final class SightDelegate: NSObject, NSApplicationDelegate {
  let browser = BrowserController(enableExtensions: true)

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    browser.endFloatingVideo()
    Task {
      await browser.flush()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

private extension FocusedValues {
  @Entry var sightBrowserWindow: Bool?
}

@MainActor
private struct BrowserCommands: Commands {
  let browser: BrowserController
  @FocusedValue(\.sightBrowserWindow) private var browserWindow
  @State private var requestingDefault = false
  @State private var defaultBrowserResult: String?

  private func requestDefaultBrowser() {
    guard !requestingDefault else { return }
    requestingDefault = true
    Task { @MainActor in
      defer { requestingDefault = false }
      let workspace = NSWorkspace.shared
      let application = Bundle.main.bundleURL.standardizedFileURL
      let probes = [URL(string: "http://example.invalid/")!, URL(string: "https://example.invalid/")!]
      func isHandled(_ url: URL) -> Bool {
        workspace.urlForApplication(toOpen: url)?.standardizedFileURL == application
      }
      for url in probes where !isHandled(url) {
        guard let scheme = url.scheme else { continue }
        do {
          try await workspace.setDefaultApplication(at: application, toOpenURLsWithScheme: scheme)
        } catch {
          break
        }
        // A single system confirmation may update both web schemes.
        guard isHandled(url) else { break }
      }
      let handled = probes.filter(isHandled)
      switch handled.count {
      case 2: defaultBrowserResult = "Sight is the default browser."
      case 1: defaultBrowserResult = "Sight handles only " + (handled[0].scheme ?? "").uppercased() + " links."
      default: defaultBrowserResult = "Your existing default browser was kept."
      }
    }
  }

  private var addressPasteboard: NSPasteboard {
    #if DEBUG
      let environment = ProcessInfo.processInfo.environment
      if environment["SIGHT_TEST_SESSION_PATH"] != nil, let name = environment["SIGHT_TEST_PASTEBOARD"] {
        return NSPasteboard(name: NSPasteboard.Name(name))
      }
    #endif
    return .general
  }

  @ViewBuilder private var splitCommands: some View {
    let candidates = browser.session.splitCandidates
    let group = browser.session.activeSplit
    Menu(group == nil ? "Split Tab With" : "Add Tab to Split") {
      ForEach(candidates) { tab in
        Button(tab.title ?? tab.url?.host ?? "New Tab") {
          if let selected = browser.session.selectedID {
            browser.placeSplitTab(tab.id, beside: selected, before: false)
          }
        }
      }
    }
    .disabled(browserWindow != true || !browser.ready || candidates.isEmpty)
    if let group {
      Button(group.tabs.count == 2 ? "Focus Left Pane" : "Focus Previous Pane") {
        if group.tabs.count == 2 { browser.focusSplitPaneFromMenu(group.left) }
        else { browser.focusNextSplitPane(-1) }
      }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
        .disabled(browserWindow != true || (group.tabs.count > 2 && !browser.canMoveFocusedPane(by: -1)))
      Button(group.tabs.count == 2 ? "Focus Right Pane" : "Focus Next Pane") {
        if group.tabs.count == 2 { browser.focusSplitPaneFromMenu(group.right) }
        else { browser.focusNextSplitPane(1) }
      }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
        .disabled(browserWindow != true || (group.tabs.count > 2 && !browser.canMoveFocusedPane(by: 1)))
      Button("Move Pane Left") { browser.moveFocusedPane(by: -1) }
        .keyboardShortcut(.leftArrow, modifiers: [.control, .command, .shift])
        .disabled(browserWindow != true || !browser.canMoveFocusedPane(by: -1))
      Button("Move Pane Right") { browser.moveFocusedPane(by: 1) }
        .keyboardShortcut(.rightArrow, modifiers: [.control, .command, .shift])
        .disabled(browserWindow != true || !browser.canMoveFocusedPane(by: 1))
      if group.tabs.count > 2 {
        Button("Remove Pane from Split", action: browser.removeFocusedPane)
          .disabled(browserWindow != true)
      }
      Button("Separate Split Tabs", action: browser.separateSplit)
        .disabled(browserWindow != true)
    }
    Divider()
  }

  var body: some Commands {
    CommandGroup(after: .appSettings) {
      Button("Make Sight the Default Browser…", action: requestDefaultBrowser)
        .disabled(requestingDefault)
      if let defaultBrowserResult { Text(defaultBrowserResult) }
    }
    CommandGroup(replacing: .newItem) {
      Button("New Tab", action: browser.openTab)
        .keyboardShortcut("t", modifiers: .command)
        .disabled(!browser.ready)
      Button("New Private Tab", action: browser.openPrivateTab)
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .disabled(!browser.ready)
      Button("New Regular Tab", action: browser.openRegularTab)
        .disabled(!browser.ready || !browser.isPrivateSelection)
    }
    CommandGroup(replacing: .saveItem) {
      Button("Close Tab", action: browser.closeSelected)
        .keyboardShortcut("w", modifiers: .command)
        .disabled(!browser.ready)
      Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
        .keyboardShortcut("w", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .printItem) {
      Button("Share Page…", action: browser.shareSelectedPage)
        .disabled(browserWindow != true || browser.shareablePageURL == nil)
      Button("Print…") {
        guard let window = browser.selectedPage?.displayedView.window,
          let operation = browser.printOperation()
        else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
      }
      .keyboardShortcut("p", modifiers: .command)
      .disabled(!browser.canPrint)
    }
    CommandGroup(after: .textEditing) {
      Button("Find in Page", action: browser.requestFind)
        .keyboardShortcut("f", modifiers: .command)
        .disabled(browser.selectedPage == nil)
    }
    CommandGroup(after: .toolbar) {
      Picker("Browser Layout", selection: Binding(
        get: { browser.appearance.layout },
        set: { browser.appearance.layout = $0 }
      )) {
        ForEach(BrowserLayout.allCases) { layout in Text(layout.title).tag(layout) }
      }
      .pickerStyle(.menu)
      Button(browser.appearance.showsBookmarks ? "Hide Bookmarks Bar" : "Show Bookmarks Bar") {
        browser.appearance.showsBookmarks.toggle()
      }.keyboardShortcut("d", modifiers: [.command, .shift])
      Button(browser.appearance.autoHidesRail ? "Keep Tab Rail Visible" : "Auto-Hide Tab Rail") {
        browser.appearance.autoHidesRail.toggle()
      }
      .keyboardShortcut("b", modifiers: .command)
      .disabled(browser.appearance.layout == .horizontal)
    }
    CommandMenu("Library") {
      Button("History") { browser.showLibrary(.history) }
        .keyboardShortcut("y", modifiers: .command)
      Button("Reading List") { browser.showLibrary(.readingList) }
      Button("Bookmarks") { browser.showLibrary(.bookmarks) }
        .keyboardShortcut("b", modifiers: [.command, .shift])
      Button("Add Bookmark", action: browser.bookmarkSelected)
        .keyboardShortcut("d", modifiers: .command)
        .disabled(browser.status.committedURL == nil || browser.isPrivateSelection || browser.savingBookmarkImport)
    }
    CommandMenu("Browser") {
      splitCommands
      if browser.floatingVideoTabID != nil {
        Button("Return Video to Tab") { browser.endFloatingVideo(returnToSource: true) }
      } else {
        Button("Float Video", action: browser.requestFloatingVideo)
          .disabled(browserWindow != true || !browser.canFloatVideo)
      }
      Button("Manage Tab Memory…") {
        guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
        browser.openMemoryCleanup()
      }
      .disabled(browserWindow != true || !browser.ready || browser.memoryCleanup != nil || browser.diskCleanup != nil || browser.libraryPanel != nil)
      Button("Manage Website Data…") {
        guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
        browser.openDiskCleanup()
      }
      .disabled(browserWindow != true || !browser.ready || browser.isPrivateSelection || browser.memoryCleanup != nil || browser.diskCleanup != nil || browser.libraryPanel != nil)
      Button("Command Palette…") {
        guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
        browser.togglePalette()
      }
        .keyboardShortcut(browser.siteUsesPaletteKey ? nil : KeyboardShortcut("k", modifiers: .command))
        .disabled(browserWindow != true || !browser.ready || browser.libraryPanel != nil)
      Button("Copy Address") { browser.copyAddress(clean: false, to: addressPasteboard) }
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .disabled(browser.addressForCopy == nil)
      Button("Copy Clean Link") { browser.copyAddress(clean: true, to: addressPasteboard) }
        .disabled(browser.addressForCopy == nil)
      Button("Paste and Go") { browser.pasteAndGo(from: addressPasteboard) }
        .keyboardShortcut(.return, modifiers: [.command, .option])
        .disabled(!browser.ready)
      Button("Focus Address", action: browser.focusAddress)
        .keyboardShortcut("l", modifiers: .command)
      Button("Reopen Closed Tab", action: browser.reopenTab)
        .keyboardShortcut("t", modifiers: [.command, .shift])
        .disabled(!browser.session.canReopen)
      Divider()
      Button("Next Tab") { browser.stepSelection(1) }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
      Button("Previous Tab") { browser.stepSelection(-1) }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
      Button("Move Tab Down") { browser.moveSelected(towardStart: false) }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
      Button("Move Tab Up") { browser.moveSelected(towardStart: true) }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
      Button("Next Space") { browser.stepSpace(1) }
        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        .disabled(!browser.ready || browser.session.spaces.count < 2)
      Button("Previous Space") { browser.stepSpace(-1) }
        .keyboardShortcut(.upArrow, modifiers: [.command, .option])
        .disabled(!browser.ready || browser.session.spaces.count < 2)
      Button("Pin or Unpin Tab", action: browser.toggleSelectedPin)
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .disabled(!browser.ready || browser.session.selectedID == nil)
      Button("Go to Pin Home", action: browser.goToSelectedPinHome)
        .keyboardShortcut("h", modifiers: [.command, .shift])
        .disabled(
          !browser.ready || browser.session.selectedID.flatMap(browser.session.tab)?.pin == nil)
      Divider()
      Button("Go Back", action: browser.goBack)
        .keyboardShortcut("[", modifiers: .command)
      Button("Go Forward", action: browser.goForward)
        .keyboardShortcut("]", modifiers: .command)
      Button("Reload", action: browser.reload)
        .keyboardShortcut("r", modifiers: .command)
      Button("Stop Loading", action: browser.stop)
        .keyboardShortcut(".", modifiers: .command)
      Divider()
      Button(browser.selectedPage?.reader.view == nil ? "Show Reader" : "Hide Reader", action: browser.toggleReader)
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(!browser.canToggleReader)
      Button("Zoom In") { browser.zoom(by: 0.1) }
        .keyboardShortcut("=", modifiers: .command)
      Button("Zoom Out") { browser.zoom(by: -0.1) }
        .keyboardShortcut("-", modifiers: .command)
      Button("Actual Size", action: browser.resetZoom)
        .keyboardShortcut("0", modifiers: .command)
      Button("Revoke Camera and Microphone Access", action: browser.revokePagePermissions)
        .disabled(browser.status.committedURL == nil)
    }
  }
}
