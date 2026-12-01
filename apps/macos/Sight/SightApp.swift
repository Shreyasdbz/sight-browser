// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import UniformTypeIdentifiers

#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF
#endif

@MainActor
private func traceWindow(_ phase: String) {
  guard ProcessInfo.processInfo.environment["SIGHT_TEST_SESSION_PATH"] != nil else { return }
  let windows = NSApp.windows
  let record = "pid=\(ProcessInfo.processInfo.processIdentifier) phase=\(phase) active=\(NSApp.isActive) windows=\(windows.count) visible=\(windows.filter(\.isVisible).count) key=\(NSApp.keyWindow != nil) main=\(NSApp.mainWindow != nil)\n"
  let url = URL(fileURLWithPath: "/tmp/sight-ci-window-\(ProcessInfo.processInfo.processIdentifier).txt")
  if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
  if let out = try? FileHandle(forWritingTo: url) {
    defer { try? out.close() }
    _ = try? out.seekToEnd()
    try? out.write(contentsOf: Data(record.utf8))
  }
}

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
  @Environment(\.openWindow) private var openWindow
  @Environment(\.scenePhase) private var scenePhase
  @State private var handledInitialActivation = false
  @State private var settingsPage = SettingsPage.general

  private var windowTitle: LocalizedStringKey {
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    "Sight — Chromium Development"
    #else
    "Sight"
    #endif
  }

  var body: some Scene {
    WindowGroup(windowTitle, id: "sight-browser", for: UUID.self) { $id in
      if let browser = delegate.windows.controller(for: id) {
        BrowserView(browser: browser)
          .frame(minWidth: 640, minHeight: 420)
          .focusedSceneValue(browser)
          .background(BrowserWindowObserver(onAttach: { window in
            traceWindow("attach")
            browser.browserWindow = window
            if let frame = browser.initialDragFrame {
              browser.initialDragFrame = nil
              window.setFrame(frame, display: true)
            }
          }, onClose: { delegate.closed(id) }))
          .task {
            await delegate.windows.start(id)
            for restored in delegate.restoreSiblings(of: id) {
              openWindow(id: "sight-browser", value: restored)
            }
          }
          .onOpenURL { browser.openDocumentOrLink($0) }
      }
    } defaultValue: {
      traceWindow("defaultValue")
      return delegate.windows.first
    }
    .defaultSize(BrowserWindowSize.standard)
    .restorationBehavior(.disabled)
    .onChange(of: scenePhase, initial: true) { _, phase in
      traceWindow("scene-\(String(describing: phase))")
      guard phase == .active, !handledInitialActivation else { return }
      handledInitialActivation = true
      guard !delegate.windows.quitting, !delegate.windows.lastWindowClosed,
        NSApp.windows.allSatisfy({ !$0.isVisible && !$0.isMiniaturized }) else { return }
      traceWindow("opening-scene")
      openWindow(id: "sight-browser", value: delegate.windows.first)
    }
    .commands {
      BrowserCommands(primaryBrowser: delegate.browser, settingsPage: $settingsPage) { focused in
        let source = focused ?? delegate.windows.device.lastKeyBrowser ?? delegate.browser
        Task {
          if let id = await delegate.windows.open(from: source), !delegate.windows.quitting {
            openWindow(id: "sight-browser", value: id)
          }
        }
      }
    }

    Settings {
      let browser = delegate.browser.deviceStorage.lastKeyBrowser ?? delegate.browser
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
        case .general: BrowserAppearanceSettings(appearance: browser.appearance, browser: browser)
        case .privacy: TrackerProtectionSettings(browser: browser)
        case .workspace: WorkspaceSettings(sync: delegate.workspace)
        }
      }
      .frame(width: 440, height: 340)
    }
  }
}

/// Attach a newly torn-off window at its release point and observe native closes.
private struct BrowserWindowObserver: NSViewRepresentable {
  let onAttach: (NSWindow) -> Void
  let onClose: () -> Void

  func makeNSView(context: Context) -> Observer { Observer() }
  func updateNSView(_ view: Observer, context: Context) {
    view.onAttach = onAttach
    view.onClose = onClose
  }

  final class Observer: NSView {
    var onClose: (() -> Void)?
    var onAttach: ((NSWindow) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
      if let window {
        DispatchQueue.main.async { [weak self, weak window] in
          if let self, let window, self.window === window { onAttach?(window) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(closing),
          name: NSWindow.willCloseNotification, object: window)
      }
    }
    @objc private func closing() { onClose?() }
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
          panel.message = "Merge this Mac’s saved profiles with the workspace in this folder."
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
          ? "Private tabs in this window share this setting. Closing its last private tab restores protection."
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
  let windows = BrowserWindows(
    device: DeviceProfileStorage(directory: BrowserController.defaultSessionDirectory()),
    enableExtensions: extensionsEnabled)
  private var restored = false
  var browser: BrowserController { windows.controller(for: windows.first)! }

  private static var extensionsEnabled: Bool {
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    false
    #else
    true
    #endif
  }

  func restoreSiblings(of id: UUID) -> [UUID] {
    guard !restored, id == windows.first else { return [] }
    restored = true
    startWorkspace()
    return windows.records.map(\.id).filter { $0 != id }
  }

  func closed(_ id: UUID) {
    traceWindow("close")
    windows.close(id)
    if !windows.quitting { workspace.follow(browser) }
  }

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

  func applicationDidFinishLaunching(_ notification: Notification) {
    traceWindow("finished")
    for delay in [1, 4] {
      DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { traceWindow("timer-\(delay)") }
    }
  }
  func applicationDidBecomeActive(_ notification: Notification) { traceWindow("active"); workspace.request(force: true) }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    windows.beginQuit()
    Task {
      workspace.stop()
      await workspace.flushLocalReceipt()
      await windows.prepareToQuit()
      #if DEBUG && SIGHT_CHROMIUM_STUDY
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
}

@MainActor
private struct BrowserCommands: Commands {
  let primaryBrowser: BrowserController
  @FocusedValue(BrowserController.self) private var focusedBrowser
  @Binding var settingsPage: SettingsPage
  let newWindow: (BrowserController?) -> Void
  @Environment(\.openSettings) private var openSettings
  @FocusedValue(\.revealSightRail) private var revealRail
  @FocusedValue(\.numberedSightTabs) private var numberedTabs
  @State private var requestingDefault = false
  @State private var defaultBrowserResult: String?

  // AppKit can miss the first shortcut after Settings closes if its menu item
  // disappeared. Keep the items mounted and disable the group outside browser windows.
  private func windowItems<Content: View>(
    @ViewBuilder _ content: (BrowserController) -> Content
  ) -> some View {
    content(focusedBrowser ?? primaryBrowser).disabled(focusedBrowser == nil)
  }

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

  private func chooseDocument(in browser: BrowserController) {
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

  private func exportPage(_ format: PageExportSource.Format, in browser: BrowserController) {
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

  @ViewBuilder private func splitCommands(in browser: BrowserController) -> some View {
    let candidates = browser.session.splitCandidates
    let group = browser.session.activeSplit
    Menu(group == nil ? "Split Tab With" : "Add Tab to Split") {
      ForEach(candidates) { tab in
        Button(tab.displayTitle ?? tab.url?.host ?? "New Tab") {
          if let selected = browser.session.selectedID {
            browser.placeSplitTab(tab.id, beside: selected, before: false)
          }
        }
      }
    }
    .disabled(!browser.ready || candidates.isEmpty)
    if let group {
      Button(group.tabs.count == 2 ? "Focus Left Pane" : "Focus Previous Pane") {
        if group.tabs.count == 2 { browser.focusSplitPaneFromMenu(group.left) }
        else { browser.focusNextSplitPane(-1) }
      }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
        .disabled(group.tabs.count > 2 && !browser.canMoveFocusedPane(by: -1))
      Button(group.tabs.count == 2 ? "Focus Right Pane" : "Focus Next Pane") {
        if group.tabs.count == 2 { browser.focusSplitPaneFromMenu(group.right) }
        else { browser.focusNextSplitPane(1) }
      }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
        .disabled(group.tabs.count > 2 && !browser.canMoveFocusedPane(by: 1))
      Button("Move Pane Left") { browser.moveFocusedPane(by: -1) }
        .keyboardShortcut(.leftArrow, modifiers: [.control, .command, .shift])
        .disabled(!browser.canMoveFocusedPane(by: -1))
      Button("Move Pane Right") { browser.moveFocusedPane(by: 1) }
        .keyboardShortcut(.rightArrow, modifiers: [.control, .command, .shift])
        .disabled(!browser.canMoveFocusedPane(by: 1))
      if group.tabs.count > 2 {
        Button("Remove Pane from Split", action: browser.removeFocusedPane)
      }
      Button("Separate Split Tabs", action: browser.separateSplit)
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
      Button("New Window") { newWindow(focusedBrowser) }
        .keyboardShortcut("n", modifiers: .command)
      windowItems { browser in
        Button("New Tab", action: browser.openTab)
          .keyboardShortcut("t", modifiers: .command)
          .disabled(!browser.ready)
        Button("New Private Tab", action: browser.openPrivateTab)
          .keyboardShortcut("n", modifiers: [.command, .shift])
          .disabled(!browser.ready)
        Button("New Regular Tab", action: browser.openRegularTab)
          .disabled(!browser.ready || !browser.isPrivateSelection)
        Button("Duplicate Tab") { browser.duplicateTab(browser.session.selectedID) }
          .disabled(!browser.canDuplicateSelectedTab)
        if let tab = browser.session.selectedID.flatMap(browser.session.tab) {
          WindowTabActions(browser: browser, tab: tab)
        }
        Divider()
        Button("Open File…") { chooseDocument(in: browser) }
          .keyboardShortcut("o", modifiers: .command)
          .disabled(!browser.ready)
      }
    }
    CommandGroup(replacing: .saveItem) {
      windowItems { browser in
        Button("Export as PDF…") { exportPage(.pdf, in: browser) }
          .disabled(browser.exportablePageURL == nil)
        Button("Save Page As…") { exportPage(.webArchive, in: browser) }
          .keyboardShortcut("s", modifiers: .command)
          .disabled(browser.exportablePageURL == nil)
        Divider()
        if let numberedTabs {
          RelatedTabCloseButtons(browser: browser, reference: nil, spaceID: browser.session.selectedSpaceID,
                                 profileID: browser.profile.id, expanded: numberedTabs.expanded)
        }
      }
      Button(focusedBrowser == nil ? "Close Window" : "Close Tab") {
        if let focusedBrowser { focusedBrowser.closeSelected() }
        else { NSApp.keyWindow?.performClose(nil) }
      }
      .keyboardShortcut("w", modifiers: .command)
      .disabled(focusedBrowser?.ready == false)
      if focusedBrowser != nil {
        Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
          .keyboardShortcut("w", modifiers: [.command, .shift])
      }
    }
    CommandGroup(replacing: .printItem) {
      windowItems { browser in
        Button("Share Page…", action: browser.shareSelectedPage)
          .disabled(browser.shareablePageURL == nil)
        Button("Print…") {
          guard let window = browser.selectedDisplayedView?.window,
            let operation = browser.printOperation()
          else { return }
          operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        }
        .keyboardShortcut("p", modifiers: .command)
        .disabled(!browser.canPrint)
      }
    }
    CommandGroup(after: .textEditing) {
      Button("Find in Page") { focusedBrowser?.requestFind() }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(focusedBrowser?.canFind != true)
    }
    CommandGroup(after: .toolbar) {
      windowItems { browser in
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
    }
    CommandMenu("Library") {
      windowItems { browser in
        Button("History") { browser.showLibrary(.history) }
          .keyboardShortcut("y", modifiers: .command)
        Button("Reading List") { browser.showLibrary(.readingList) }
        Button("Bookmarks") { browser.showLibrary(.bookmarks) }
          .keyboardShortcut("b", modifiers: [.command, .shift])
        Button("Add Bookmark", action: browser.bookmarkSelected)
          .keyboardShortcut("d", modifiers: .command)
          .disabled(browser.status.committedURL == nil || browser.isPrivateSelection || browser.savingBookmarkImport)
      }
    }
    CommandMenu("Browser") {
      windowItems { browser in
        Button("Downloads") { browser.showsDownloads.toggle() }
          .keyboardShortcut("l", modifiers: [.command, .option])
          .disabled(!browser.ready || NSApp.keyWindow?.attachedSheet != nil)
        if let focusedBrowser, let id = focusedBrowser.session.selectedID,
          let document = focusedBrowser.document(for: id) as? LocalMarkdownDocument
        {
          Button("Previous Document Heading") { document.moveHeading(forward: false) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .control])
          Button("Next Document Heading") { document.moveHeading(forward: true) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .control])
          Divider()
        }
        Button("Tracking Protection Settings…") {
          settingsPage = .privacy
          openSettings()
        }
        if let focusedBrowser { splitCommands(in: focusedBrowser) }
        if browser.floatingVideoTabID != nil {
          Button("Return Video to Tab") { browser.endFloatingVideo(returnToSource: true) }
        } else {
          Button("Float Video", action: browser.requestFloatingVideo)
            .disabled(!browser.canFloatVideo)
        }
        Button("Manage Tab Memory…") {
          guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
          browser.openMemoryCleanup()
        }
        .disabled(!browser.ready || browser.memoryCleanup != nil || browser.diskCleanup != nil || browser.libraryPanel != nil)
        Button("Manage Website Data…") {
          guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
          browser.openDiskCleanup()
        }
        .disabled(!browser.ready || browser.isPrivateSelection || browser.memoryCleanup != nil || browser.diskCleanup != nil || browser.libraryPanel != nil)
        Button("Command Palette…") {
          guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil else { return }
          browser.togglePalette()
        }
          .keyboardShortcut(browser.siteUsesPaletteKey ? nil : KeyboardShortcut("k", modifiers: .command))
          .disabled(!browser.ready || browser.libraryPanel != nil)
        Button("Copy Address") { browser.copyAddress(clean: false, to: BrowserController.clipboard) }
          .keyboardShortcut("c", modifiers: [.command, .shift])
          .disabled(browser.addressForCopy == nil)
        Button("Copy Clean Link") { browser.copyAddress(clean: true, to: BrowserController.clipboard) }
          .disabled(browser.addressForCopy == nil)
        Button("Paste and Go") { browser.pasteAndGo(from: BrowserController.clipboard) }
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
        .disabled(!browser.canSwitchRecentTabs)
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
        .disabled(numberedTabs == nil)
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
          .disabled(!browser.canReloadFromOrigin)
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
}
