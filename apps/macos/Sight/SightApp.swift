// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The desktop entry point owns one restorable browser window.
#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF
#endif

@main
private enum SightMain {
  @MainActor static func main() {
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    guard SightCEFStart() else {
      fputs("Sight could not initialize the Chromium study. Check the fixture, profile and signing configuration.\n", stderr)
      exit(EX_CONFIG)
    }
    #endif
    SightApp.main()
  }
}

@MainActor
struct SightApp: App {
  @NSApplicationDelegateAdaptor(SightDelegate.self) private var delegate
  @State private var settingsPage = SettingsPage.general

  private var windowTitle: LocalizedStringKey {
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    "Sight — Chromium Development"
    #else
    "Sight"
    #endif
  }

  var body: some Scene {
    Window(windowTitle, id: "sight-browser") {
      BrowserView(browser: delegate.browser)
        .frame(minWidth: 640, minHeight: 420)
        .focusedSceneValue(\.sightBrowserWindow, true)
        .task {
          await delegate.browser.start()
          delegate.startWorkspace()
        }
        .onDisappear { delegate.browser.endFloatingVideo() }
        .onOpenURL { delegate.browser.openDocumentOrLink($0) }
    }
    .defaultSize(BrowserWindowSize.standard)
    .commands { BrowserCommands(browser: delegate.browser, settingsPage: $settingsPage) }

    Settings {
      VStack(spacing: 0) {
        Picker("Settings section", selection: $settingsPage) {
          Text("General").tag(SettingsPage.general)
          Text("Privacy").tag(SettingsPage.privacy)
          Text("Workspace").tag(SettingsPage.workspace)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .focusable(interactions: .edit)
        .onKeyPress(.leftArrow) {
          settingsPage = settingsPage.previous
          return .handled
        }
        .onKeyPress(.rightArrow) {
          settingsPage = settingsPage.next
          return .handled
        }
        .padding(.vertical, 12)
        Divider()
        switch settingsPage {
        case .general: BrowserAppearanceSettings(appearance: delegate.browser.appearance, browser: delegate.browser)
        case .privacy: TrackerProtectionSettings(browser: delegate.browser)
        case .workspace: WorkspaceSettings(sync: delegate.workspace)
        }
      }
      .frame(width: 440, height: 340)
      .focusedSceneValue(\.sightBrowserWindow, false)
    }
  }
}

private enum SettingsPage: Int {
  case general, privacy, workspace
  var previous: Self { Self(rawValue: rawValue - 1) ?? self }
  var next: Self { Self(rawValue: rawValue + 1) ?? self }
}

private struct WorkspaceSettings: View {
  let sync: WorkspaceSync

  var body: some View {
    Form {
      Section {
        if let path = sync.path {
          Text(verbatim: path).font(.callout).textSelection(.enabled)
        }
        Text(sync.status).foregroundStyle(.secondary).accessibilityIdentifier("workspace-status")
        Button("Choose Workspace Folder…") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          panel.canCreateDirectories = true
          panel.allowsMultipleSelection = false
          if let path = sync.path { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
          panel.prompt = "Use Folder"
          panel.message = "Merge this Mac’s saved profile with the workspace in this folder."
          panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await sync.select(url) }
          }
        }
        .accessibilityIdentifier("choose-workspace-folder")
        if sync.custom || sync.requiresSelection {
          Button("Use iCloud Drive") { Task { await sync.select(nil) } }
        }
        if let error = sync.selectionError { Text(error).foregroundStyle(.secondary) }
      } header: {
        Text("Workspace folder")
      } footer: {
        Text("Profiles, Spaces, pins, saved pages and browser appearance sync through this folder. Open tabs stay on this Mac.")
      }
    }
    .formStyle(.grouped)
    .disabled(sync.changing)
  }
}

private struct TrackerProtectionSettings: View {
  let browser: BrowserController

  var body: some View {
    Form {
      Section {
        if browser.trackerProtectionUnavailable {
          Label("WebKit couldn’t load the blocking rules. Tracker protection is unavailable.", systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("tracker-protection-unavailable")
        } else if browser.trackerExceptionsUnavailable {
          Label(browser.trackerProtectionEnabled
            ? "WebKit couldn’t apply site exceptions. Standard protection is still on."
            : "WebKit couldn’t apply site exceptions. Turning protection on will use the standard rules.",
            systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("tracker-exceptions-unavailable")
        }
        Toggle("Block known third-party trackers", isOn: Binding(
          get: { browser.trackerProtectionEnabled }, set: browser.setTrackerProtectionEnabled
        ))
        .accessibilityLabel("Block known third-party trackers")
        .focusable(interactions: .edit)
        .onKeyPress(.space) {
          browser.setTrackerProtectionEnabled(!browser.trackerProtectionEnabled)
          return .handled
        }
        .accessibilityIdentifier("tracker-protection")
      } header: {
        Text("WebKit tracking protection")
      } footer: {
        Text(browser.isPrivateSelection
          ? "Private tabs share this setting. Closing the last private tab restores the default protection."
          : "Applies to the \(browser.profile.name) profile. Protection is on by default.")
      }

      Section {
        if browser.isPrivateSelection {
          Text("Site exceptions are available in regular profiles.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("tracker-private-site-scope")
        } else if let host = browser.trackerSiteHost {
          Toggle(isOn: Binding(
            get: { browser.trackerSiteExcepted },
            set: { excepted in
              guard host == browser.trackerSiteHost else { return }
              browser.setTrackerSiteExcepted(excepted)
            }
          )) {
            VStack(alignment: .leading, spacing: 3) {
              Text("Allow trackers on this site")
              Text(verbatim: host).font(.callout).foregroundStyle(.secondary)
            }
          }
          .accessibilityLabel("Allow trackers on " + host)
          .focusable(interactions: .edit)
          .onKeyPress(.space) {
            if host == browser.trackerSiteHost { browser.setTrackerSiteExcepted(!browser.trackerSiteExcepted) }
            return .handled
          }
          .accessibilityIdentifier("tracker-site-exception")
        } else {
          Text("Open a website to change its exception.").foregroundStyle(.secondary)
        }
      } header: {
        Text(browser.isPrivateSelection ? "Site exceptions" : "Current site")
      } footer: {
        if !browser.isPrivateSelection && browser.trackerSiteHost != nil {
          if !browser.trackerProtectionEnabled {
            Text("Site exceptions take effect when protection is on.")
          } else {
            Text("Reload the page to retry previously blocked requests.")
          }
        }
      }
    }
    .formStyle(.grouped)
    .disabled(!browser.ready)
  }
}

@MainActor
final class SightDelegate: NSObject, NSApplicationDelegate {
  #if DEBUG && SIGHT_CHROMIUM_STUDY
  let browser = BrowserController(enableExtensions: false)
  #else
  let browser = BrowserController(enableExtensions: true)
  #endif

  lazy var workspace: WorkspaceSync = {
    let location: WorkspaceLocation
    #if DEBUG
    if ProcessInfo.processInfo.environment["SIGHT_TEST_SESSION_PATH"] != nil {
      location = WorkspaceLocation(local: browser.sessionDirectory, cloud: { nil })
    } else {
      location = WorkspaceLocation(local: browser.sessionDirectory)
    }
    #else
    location = WorkspaceLocation(local: browser.sessionDirectory)
    #endif
    return WorkspaceSync(browser: browser, locations: location)
  }()

  func startWorkspace() {
    #if DEBUG
    if NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      return
    }
    #endif
    workspace.start()
  }

  func applicationDidBecomeActive(_ notification: Notification) { workspace.request(force: true) }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    browser.endFloatingVideo()
    Task {
      workspace.stop()
      await workspace.flushLocalReceipt()
      await browser.flush()
      #if DEBUG && SIGHT_CHROMIUM_STUDY
      browser.closePages()
      await browser.downloads.stopForShutdown()
      SightCEFShutdown { sender.reply(toApplicationShouldTerminate: true) }
      #else
      sender.reply(toApplicationShouldTerminate: true)
      #endif
    }
    return .terminateLater
  }
}

extension FocusedValues {
  @Entry var revealSightRail: (() -> Void)?
  @Entry var numberedSightTabs: DisplayedTabs?
  @Entry var sightBrowserWindow: Bool?
}

@MainActor
private struct BrowserCommands: Commands {
  let browser: BrowserController
  @Binding var settingsPage: SettingsPage
  @Environment(\.openSettings) private var openSettings
  @FocusedValue(\.revealSightRail) private var revealRail
  @FocusedValue(\.numberedSightTabs) private var numberedTabs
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

  private func chooseDocument() {
    guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil else { return }
    let panel = NSOpenPanel()
    panel.title = "Open File"
    panel.allowedContentTypes = [.webArchive, UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.beginSheetModal(for: window) { result in
      guard result == .OK, let url = panel.url else { return }
      browser.openDocumentOrLink(url)
    }
  }

  private func exportPage(_ format: PageExportSource.Format) {
    guard let source = browser.pageExportSource(format), let window = browser.pageActionAnchor?.window,
      window.attachedSheet == nil else { return }
    let panel = NSSavePanel()
    panel.title = format.panelTitle
    panel.allowedContentTypes = [format.contentType]
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = source.suggestedFilename
    panel.beginSheetModal(for: window) { result in
      guard result == .OK, let destination = panel.url else { return }
      Task { @MainActor in
        do {
          try await source.save(to: destination)
        } catch {
          let alert = NSAlert()
          alert.messageText = "Couldn’t Save Page"
          alert.informativeText = (error as? PageExportSource.Failure ?? .couldNotSave).localizedDescription
          _ = await alert.beginSheetModal(for: window)
        }
      }
    }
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
    #if !(DEBUG && SIGHT_CHROMIUM_STUDY)
    CommandGroup(after: .appSettings) {
      Button("Make Sight the Default Browser…", action: requestDefaultBrowser)
        .disabled(requestingDefault)
      if let defaultBrowserResult { Text(defaultBrowserResult) }
    }
    #endif
    CommandGroup(replacing: .newItem) {
      Button("New Tab", action: browser.openTab)
        .keyboardShortcut("t", modifiers: .command)
        .disabled(!browser.ready)
      Button("New Private Tab", action: browser.openPrivateTab)
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .disabled(!browser.ready)
      Button("New Regular Tab", action: browser.openRegularTab)
        .disabled(!browser.ready || !browser.isPrivateSelection)
      Button("Duplicate Tab") { browser.duplicateTab(browser.session.selectedID) }
        .disabled(browserWindow != true || !browser.canDuplicateSelectedTab)
      Divider()
      Button("Open File…", action: chooseDocument)
        .keyboardShortcut("o", modifiers: .command)
        .disabled(browserWindow != true || !browser.ready)
    }
    CommandGroup(replacing: .saveItem) {
      Button("Export as PDF…") { exportPage(.pdf) }
        .disabled(browserWindow != true || browser.exportablePageURL == nil)
      Button("Save Page As…") { exportPage(.webArchive) }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(browserWindow != true || browser.exportablePageURL == nil)
      Divider()
      if browserWindow == false {
        Button("Close Settings") { NSApp.keyWindow?.performClose(nil) }
          .keyboardShortcut("w", modifiers: .command)
      } else {
        Button("Close Tab", action: browser.closeSelected)
          .keyboardShortcut("w", modifiers: .command)
          .disabled(!browser.ready)
      }
      if browserWindow == true, let numberedTabs {
        RelatedTabCloseButtons(browser: browser, reference: nil, spaceID: browser.session.selectedSpaceID,
                               profileID: browser.profile.id, expanded: numberedTabs.expanded)
      }
      Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
        .keyboardShortcut("w", modifiers: [.command, .shift])
    }
    CommandGroup(replacing: .printItem) {
      Button("Share Page…", action: browser.shareSelectedPage)
        .disabled(browserWindow != true || browser.shareablePageURL == nil)
      Button("Print…") {
        guard let window = browser.selectedDisplayedView?.window,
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
        .disabled(!browser.canFind)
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
      Button(browser.appearance.layout == .vertical
             ? (browser.appearance.zenMode ? "Exit Zen Mode" : "Enter Zen Mode")
             : (browser.appearance.autoHidesRail ? "Keep Tab Rail Visible" : "Auto-Hide Tab Rail")) {
        browser.appearance.autoHidesRail.toggle()
      }
      .keyboardShortcut("b", modifiers: .command)
      .disabled(browser.appearance.layout == .horizontal)
      Button("Reveal Tab Rail") { revealRail?() }
        .keyboardShortcut("b", modifiers: [.command, .option])
        .disabled(revealRail == nil)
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
      Button("Downloads") { browser.showsDownloads.toggle() }
        .keyboardShortcut("l", modifiers: [.command, .option])
        .disabled(browserWindow != true || !browser.ready || NSApp.keyWindow?.attachedSheet != nil)
      if let id = browser.session.selectedID, let document = browser.document(for: id) as? LocalMarkdownDocument {
        Button("Previous Document Heading") { document.moveHeading(forward: false) }
          .keyboardShortcut(.upArrow, modifiers: [.command, .control])
          .disabled(browserWindow != true)
        Button("Next Document Heading") { document.moveHeading(forward: true) }
          .keyboardShortcut(.downArrow, modifiers: [.command, .control])
          .disabled(browserWindow != true)
        Divider()
      }
      Button("Tracking Protection Settings…") {
        settingsPage = .privacy
        openSettings()
      }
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
      Button("Switch to Last Used Tab") {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
          browser.stepRecentTab(backwards: false) else { return }
        browser.finishRecentTabSwitch()
      }
      .keyboardShortcut(.tab, modifiers: .control)
      .disabled(browserWindow != true || !browser.canSwitchRecentTabs)
      Menu("Select Tab by Number") {
        ForEach(1...9, id: \.self) { number in
          Button(number == 9 ? "Last Tab" : "Tab \(number)") {
            guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
              let id = numberedTabs?[number] else { return }
            browser.selectNumberedTab(id)
          }
          .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
          .disabled(numberedTabs?[number] == nil)
        }
      }
      .disabled(browserWindow != true || numberedTabs == nil)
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
        .disabled(browser.session.selectedID.flatMap(browser.session.tab)?.isLocalDocument == true)
      Button("Reload Page From Origin", action: browser.reloadFromOrigin)
        .keyboardShortcut("r", modifiers: [.command, .option])
        .disabled(browserWindow != true || !browser.canReloadFromOrigin)
      Button("Stop Loading", action: browser.stop)
        .keyboardShortcut(".", modifiers: .command)
      Divider()
      Button(browser.selectedPage?.reader.view == nil ? "Show Reader" : "Hide Reader", action: browser.toggleReader)
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(!browser.canToggleReader)
      Button("Zoom In") { browser.zoomTarget?.increasePageZoom() }
        .keyboardShortcut("=", modifiers: .command)
        .disabled(browser.zoomTarget == nil)
      Button("Zoom Out") { browser.zoomTarget?.decreasePageZoom() }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(browser.zoomTarget == nil)
      Button("Actual Size") { browser.zoomTarget?.resetPageZoom() }
        .keyboardShortcut("0", modifiers: .command)
        .disabled(browser.zoomTarget == nil)
      Button("Revoke Camera and Microphone Access", action: browser.revokePagePermissions)
        .disabled(browser.selectedPage == nil || browser.status.committedURL == nil)
    }
  }
}
