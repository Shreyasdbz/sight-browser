// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum LocalFileDisplay {
  /// Keeps formatting characters and literal escape sequences distinguishable in trusted chrome.
  static func literal(_ value: String) -> String {
    value.unicodeScalars.map { scalar in
      switch scalar.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator: return scalar.escaped(asASCII: true)
      default: return scalar == "\\" ? "\\\\" : String(scalar)
      }
    }.joined()
  }
}

@MainActor
enum MarkdownFileApproval {
  static func approveImage(_ url: URL, in window: NSWindow?) async -> Bool {
    await confirm(url, in: window, title: "Allow this local image?",
                  message: "Sight will read this file to display it in the document.", action: "Allow Image")
  }

  static func approveDocument(_ url: URL, in window: NSWindow?) async -> Bool {
    await confirm(url, in: window, title: "Open this local document?",
                  message: "Sight will read this Markdown file and open it in a new tab.", action: "Open Document")
  }

  private static func confirm(_ url: URL, in window: NSWindow?, title: String, message: String, action: String) async -> Bool {
    guard url.isFileURL, let window, window.attachedSheet == nil, window.isKeyWindow else { return false }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message + "\n\n" + LocalFileDisplay.literal(url.path(percentEncoded: false))
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: action)
    return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
  }
}

/// Native browser chrome and live WebKit mounts for the visible tabs.
struct BrowserView: View {
  @Bindable var browser: BrowserController
  @Environment(\.openWindow) private var openWindow
  @Environment(\.controlActiveState) private var windowActivity
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var showAddressOverlay = false
  @State private var overlayFocusRequest = 0
  @State private var transferredAddressSelection: NSRange?
  @State private var railRevealed = false
  @State private var keyboardRail = false
  @State private var showWorkspace = false
  @FocusState private var addressFocused: Bool
  @State private var suggestingAddresses = false
  @State private var highlightedAddress: LocalAddressMatch?
  @State private var completedAddressRequest: BrowserController.AddressRequest?
  @State private var completedAddressMatches: [LocalAddressMatch] = []
  @FocusState private var findFocused: Bool
  @State private var findEditingView: WKWebView?
  @State private var showFind = false
  @State private var findText = ""
  @State private var findMatchCase = false
  @State private var findFeedback: String?
  @State private var findTask: Task<Void, Never>?
  @State private var findSteps: [Bool] = []
  @State private var showExtensions = false
  @State private var naming: NameAction?
  @State private var name = ""
  @State private var showNamePrompt = false
  @State private var dragAnchor = RowDragAnchor.Handle()
  private var dragWindow: UUID { browser.windowID ?? BrowserWindows.original }
  @State private var draggedRow: SidebarRowPayload?
  @State private var expandedGroups: Set<UUID> = []
  @State private var pendingImport: BrowserSession?
  @State private var showImportConfirmation = false
  @State private var workspaceError: String?

  private struct SidebarSelection: Equatable {
    let tabID: UUID?
    let groupPath: [UUID]
  }

  private enum NameAction {
    case newProfile
    case renameProfile(UUID)
    case newSpace
    case renameSpace(UUID)
    case newGroup(UUID?)
    case renameGroup(UUID)
    case renameTab(UUID, profile: UUID?)

    var title: String {
      switch self {
      case .renameTab: "Rename Tab"
      case .renameProfile: "Rename Profile"
      case .newProfile: "New Profile"
      case .newSpace: "New Space"
      case .renameSpace: "Rename Space"
      case .newGroup: "New Pinned Group"
      case .renameGroup: "Rename Pinned Group"
      }
    }

    var confirmation: String {
      switch self {
      case .newProfile: "Create Profile"
      case .newSpace: "Create Space"
      case .newGroup: "Create Group"
      case .renameProfile, .renameSpace, .renameGroup, .renameTab: "Rename"
      }
    }
  }

  private var zenMode: Bool { browser.appearance.zenMode }

  private var usesOverlayWindowControls: Bool { browser.appearance.layout == .vertical }

  private var usesIntegratedTitlebar: Bool {
    usesOverlayWindowControls && !zenMode
  }

  private let railInset: CGFloat = 10

  private var layoutContent: some View {
    let numberedTabs = browser.ready && browser.palette == nil && browser.libraryPanel == nil
      ? DisplayedTabs(space: browser.session.selectedSpace, layout: browser.appearance.layout, expanded: expandedGroups)
      : nil
    return WorkspaceSplitView(
      hasRail: browser.appearance.layout != .horizontal,
      autoHide: browser.appearance.autoHidesRail, frostedRail: usesOverlayWindowControls,
      revealed: $railRevealed,
      keepsRailOpen: keyboardRail || draggedRow != nil || browser.showsDownloads || showExtensions || browser.extensions?.needsPopupAnchor == true,
      revealWithKeyboard: revealRail
    ) {
      sidebar
    } content: {
      browserContent
        .background { if usesIntegratedTitlebar { Rectangle().fill(.background) } }
        .clipShape(.rect(cornerRadius: usesIntegratedTitlebar ? 12 : 0))
        .padding([.top, .bottom, .trailing], usesIntegratedTitlebar ? 5 : 0)
        .padding(.top, zenMode ? BrowserWindowControls.height : 0)
        .background {
          if usesOverlayWindowControls { Color(nsColor: .windowBackgroundColor) }
        }
        .overlay(alignment: .top) {
          if zenMode {
            Color.clear
              .frame(height: BrowserWindowControls.height)
              .contentShape(Rectangle())
              .gesture(WindowDragGesture())
              .allowsWindowActivationEvents()
              .accessibilityHidden(true)
          }
        }
    }
    .background(RowDragAnchor(handle: dragAnchor).accessibilityHidden(true))
    .focusedSceneValue(\.numberedSightTabs, numberedTabs)
    .focusedSceneValue(\.revealSightRail,
      browser.appearance.layout != .horizontal && browser.appearance.autoHidesRail
        && browser.ready && !showAddressOverlay && browser.palette == nil ? revealRail : nil)
    .accessibilityHidden(showAddressOverlay || browser.palette != nil)
    .disabled(showAddressOverlay || browser.palette != nil)
    .navigationTitle(browser.isPrivateSelection ? "Sight — Private" : "Sight")
    .toolbarVisibility(usesOverlayWindowControls ? .hidden : .automatic, for: .windowToolbar)
    .overlay(alignment: .topLeading) {
      BrowserWindowControls(enabled: usesOverlayWindowControls)
        .frame(width: usesOverlayWindowControls ? BrowserWindowControls.width : 0,
               height: usesOverlayWindowControls ? BrowserWindowControls.height : 0)
        .accessibilityHidden(!usesOverlayWindowControls)
    }
    .ignoresSafeArea(.container, edges: usesOverlayWindowControls ? .top : [])
    .background {
      WindowKeyMonitor(onControlRelease: { browser.finishRecentTabSwitch() }) { event, window in
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if showFind, findFocused, flags == .shift, event.keyCode == 36 || event.keyCode == 76,
          let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText()
        {
          searchPage(backwards: true)
          return true
        }
        if event.keyCode == 48, flags == .control || flags == [.control, .shift] {
          return browser.stepRecentTab(backwards: flags.contains(.shift))
        }
        if browser.recentTabGesture != nil {
          browser.cancelRecentTabSwitch()
          if event.keyCode == 53 { return true }
        }
        if event.keyCode == 53, keyboardRail, railRevealed, !showAddressOverlay,
           browser.palette == nil, window.attachedSheet == nil {
          dismissRail()
          return true
        }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let number = DisplayedTabs.numberRow[Int(event.keyCode)], let id = numberedTabs?[number] {
          if !event.isARepeat { browser.selectNumberedTab(id) }
          return true
        }
        guard event.charactersIgnoringModifiers?.lowercased() == "k",
          event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
          browser.ready, browser.libraryPanel == nil, !browser.siteUsesPaletteKey
        else { return false }
        if !event.isARepeat { browser.togglePalette() }
        return true
      }.accessibilityHidden(true)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      browser.cancelRecentTabSwitch()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { _ in
      browser.cancelRecentTabSwitch()
    }
    .onDisappear {
      browser.cancelRecentTabSwitch()
      closeFind()
    }
    .overlay(alignment: .top) {
      if let palette = browser.palette {
        CommandPaletteView(palette: palette) {
          browser.dismissPalette(restoringFocus: true)
        }
        .id(ObjectIdentifier(palette))
      } else { addressOverlay }
    }
    .accessibilityHidden(browser.recentTabGesture != nil)
    .overlay {
      if let gesture = browser.recentTabGesture {
        RecentTabSwitcher(gesture: gesture) { browser.finishRecentTabSwitch(picking: $0) }
      }
    }
  }

  @ViewBuilder private var addressOverlay: some View {
    if showAddressOverlay && browser.appearance.layout == .vertical {
      ZStack(alignment: .top) {
        Color.black.opacity(0.12).onTapGesture { closeAddressOverlay() }.accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            OverlayAddressField(text: addressBinding, focusRequest: overlayFocusRequest,
                                initialSelection: transferredAddressSelection) {
              commitAddress(highlightedAddress)
            }
            .background { suggestionKeys }
            control(
              "Close Address", image: "xmark", id: "close-address-overlay",
              action: closeAddressOverlay)
              .keyboardShortcut(.cancelAction)
          }
          if showSearchAction || !addressMatches.isEmpty { addressMatchList }
          HStack {
            privateBadge
            originLabel
          }
        }
        .onExitCommand { closeAddressOverlay() }
        .padding(12).frame(maxWidth: 540)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .shadow(radius: 8).padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("address-overlay")
      }
    }
  }

  private var workspaceWindow: some View {
    layoutContent
      .overlay {
        if let windows = browser.windowRoster, let item = windows.draggedTab,
          windows.dragSource(item, droppingInto: browser) != nil, !showAddressOverlay && browser.palette == nil {
          WorkspaceDropSurface(item: item) { _ in
            guard let source = windows.dragSource(item, droppingInto: browser), case .tab(let tab) = item.row else { return false }
            moveWindowTab(tab, from: source, to: dragWindow, open: openWindow)
            return true
          }.accessibilityHidden(true)
        }
      }
      .defaultAppStorage(browser.profileDefaults)
      .onChange(of: windowActivity, initial: true) {
        if windowActivity == .key { browser.deviceStorage.lastKeyBrowser = browser }
      }
      .disabled(!browser.ready)
      .onChange(of: browser.ready) {
        if browser.ready && browser.selectedDisplayedView == nil && selectedDocumentIdentity == nil {
          focusAddress()
        }
      }
      .onChange(of: browser.palette != nil) {
        if browser.palette != nil {
          showAddressOverlay = false
          addressFocused = false
          closeFind()
          dismissAddressSuggestions()
        }
      }
      .onChange(of: browser.focusRequest) { focusAddress() }
      .onChange(of: browser.appearance.layout) {
        railRevealed = false
        showWorkspace = false
        let wasEditing = showAddressOverlay || addressFocused
        if wasEditing && browser.appearance.layout == .vertical {
          let editor = NSApp.keyWindow?.firstResponder as? NSTextView
          transferredAddressSelection = editor?.isFieldEditor == true && editor?.string == browser.addressText
            ? editor?.selectedRange() : NSRange(location: browser.addressText.utf16.count, length: 0)
        }
        addressFocused = false
        showAddressOverlay = wasEditing && browser.appearance.layout == .vertical
        if wasEditing && !showAddressOverlay {
          Task { @MainActor in
            await Task.yield()
            addressFocused = true
          }
        }
        dismissAddressSuggestions()
      }
      .onChange(of: browser.showsDownloads) {
        if browser.showsDownloads && browser.appearance.layout == .vertical && browser.appearance.autoHidesRail {
          railRevealed = true
        }
      }
      .onChange(of: browser.appearance.autoHidesRail) { railRevealed = false }
      .onChange(of: railRevealed) { if !railRevealed { keyboardRail = false } }
  }

  private var focusedWindow: some View {
    let request = addressRequest
    return workspaceWindow
      .task(id: request) {
        guard let request else {
          completedAddressRequest = nil
          completedAddressMatches = []
          return
        }
        let worker = Task.detached(priority: .userInitiated) { request.matches() }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        completedAddressMatches = matches
        completedAddressRequest = request
      }
      .onChange(of: browser.addressSubmission) {
        showAddressOverlay = false
        addressFocused = false
        railRevealed = false
      }
      .onChange(of: showAddressOverlay) {
        browser.addressIsFocused = addressFocused || showAddressOverlay
      }
      .onChange(of: browser.findRequest) {
        if showAddressOverlay { closeAddressOverlay() }
        if !showFind, let view = browser.selectedDisplayedView as? WKWebView,
          let responder = view.window?.firstResponder as? NSView, responder.isDescendant(of: view) {
          findEditingView = view
          view.rememberFindEditor()
        }
        showFind = true
        findFocused = true
      }
      .onChange(of: browser.selectedDisplayedView) { closeFind() }
      .onChange(of: browser.findDocumentRevision) { closeFind() }
      .onChange(of: browser.session.selectedID) {
        showWorkspace = false
        railRevealed = false
        if browser.selectedDisplayedView != nil && showAddressOverlay {
          showAddressOverlay = false
          addressFocused = false
        }
        closeFind()
        dismissAddressSuggestions()
      }
      .onChange(of: addressFocused) {
        browser.addressIsFocused = addressFocused || showAddressOverlay
        if !browser.addressIsFocused { dismissAddressSuggestions() }
      }
  }

  var body: some View {
    focusedWindow
      .alert("Open File", isPresented: Binding(
        get: { browser.documentOpenError != nil },
        set: { if !$0 { browser.documentOpenError = nil } }
      )) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(browser.documentOpenError ?? "")
      }
      .sheet(item: Binding(get: { browser.memoryCleanup }, set: { panel in
        if panel == nil { browser.closeMemoryCleanup() }
      })) { cleanup in
        MemoryCleanupView(cleanup: cleanup, dismiss: browser.closeMemoryCleanup)
      }
      .sheet(item: Binding(get: { browser.diskCleanup }, set: { panel in
        if panel == nil { browser.closeDiskCleanup() }
      })) { cleanup in
        DiskCleanupView(cleanup: cleanup, dismiss: browser.closeDiskCleanup)
      }
      .sheet(item: $browser.libraryPanel) { panel in
        libraryView(panel)
      }
      .sheet(isPresented: $showExtensions) {
        if let extensions = browser.extensions, !browser.isPrivateSelection {
          ExtensionManagementView(browser: browser, extensions: extensions)
        }
      }
      .onChange(of: browser.profile.id) {
        showExtensions = false
        showAddressOverlay = false
        railRevealed = false
        dismissAddressSuggestions()
      }
      .onChange(of: browser.isPrivateSelection) {
        if browser.isPrivateSelection {
          showExtensions = false
          browser.libraryPanel = nil
        }
      }
      .alert(naming?.title ?? "Name", isPresented: $showNamePrompt) {
        TextField("Name", text: $name)
        Button("Cancel", role: .cancel) {}
        Button(naming?.confirmation ?? "Save Name", action: saveName)
          .disabled(!canSaveName)
          .keyboardShortcut(.defaultAction)
      } message: {
        if case .renameTab = naming { Text("Clear the name to use the page title.") }
      }
      .alert("Replace this workspace?", isPresented: $showImportConfirmation) {
        Button("Cancel", role: .cancel) { pendingImport = nil }
        Button("Replace", role: .destructive) { confirmImport() }
      } message: {
        Text(
          "The imported Spaces and tabs will replace the current workspace. Export first to keep a separate copy."
        )
      }
      .alert(
        "Workspace File",
        isPresented: Binding(
          get: { workspaceError != nil }, set: { if !$0 { workspaceError = nil } }
        )
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(workspaceError ?? "")
      }
  }

  private var browserContent: some View {
    VStack(spacing: 0) {
      if browser.appearance.layout == .horizontal { horizontalTabs }
      if browser.appearance.layout != .vertical {
        navigationBar
        if showSearchAction || !addressMatches.isEmpty { addressMatchList }
        if browser.appearance.showsBookmarks && !browser.isPrivateSelection {
          WorkspaceBookmarks(browser: browser, inRail: false)
        }
      }
      if showFind { findBar }
      if let warning = browser.sessionWarning {
        Text(warning).padding(6).accessibilityIdentifier("session-warning")
      }
      if let message = browser.floatingVideoMessage {
        Text(verbatim: message).padding(6).accessibilityIdentifier("floating-video-unavailable")
      }
      if !zenMode { Divider() }
      if let split = browser.session.activeSplit {
        splitContent(split)
      } else if let id = browser.session.selectedID {
        pageContent(for: id).modifier(paneDrop(onto: id))
      } else {
        pageContent(for: nil)
      }
    }
  }

  private func splitContent(_ split: BrowserSplit) -> some View {
    let selected = browser.session.selectedID
    let label: String
    if let selected, let index = split.tabs.firstIndex(of: selected) {
      label = "Split View, \(splitPageIdentity(selected).title), pane \(index + 1) of \(split.tabs.count)"
    } else {
      label = "Split View"
    }
    return TabSplitView(split: split, selected: selected, accessibilityLabel: label,
      resize: browser.resizeSplitDivider(after:to:)) { id, index in
      splitPane(id, index: index, count: split.tabs.count)
    }
  }

  private func splitPageIdentity(_ id: UUID) -> (title: String, origin: String?) {
    let tab = browser.session.tab(id)
    let origin = tab?.isLocalDocument == true ? "Local file" : browser.status(for: id).committedURL.flatMap(WebOrigin.init)?.displayName
    return (tab?.displayTitle ?? origin ?? "New Tab", origin)
  }

  private func splitPane(_ id: UUID, index: Int, count: Int) -> some View {
    let (title, origin) = splitPageIdentity(id)
    let selected = browser.session.selectedID == id
    let pair = count == 2
    let label = pair ? (index == 0 ? "Focus Left Pane" : "Focus Right Pane") : "Focus Pane \(index + 1) of \(count)"
    let identifier = pair ? (index == 0 ? "focus-left-pane" : "focus-right-pane") : "focus-pane-\(index + 1)"
    return VStack(spacing: 0) {
      Button {
        browser.focusSplitPaneFromMenu(id)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: selected ? "circle.inset.filled" : "circle")
            .foregroundStyle(selected ? Color.accentColor : .secondary)
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: title).font(.caption.weight(.medium)).lineLimit(1)
            if let origin, origin != title {
              Text(verbatim: origin).font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            }
          }
        }
        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .background(selected ? Color.accentColor.opacity(0.1) : Color.clear)
      .help(label)
      .accessibilityLabel(label)
      .accessibilityValue([title, origin].compactMap { $0 }.joined(separator: ", "))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityIdentifier(identifier)
      Divider()
      pageContent(for: id, activate: { browser.focusSplitPane(id) })
    }
    .clipped()
    .modifier(paneDrop(onto: id))
  }

  private func paneDrop(onto id: UUID) -> PaneDrop {
    PaneDrop(dragged: draggedRow, accepts: { item in
      guard item.window == dragWindow, item.profile == browser.profile.id,
        item.space == browser.session.selectedSpace.id, case .tab(let source) = item.row
      else { return false }
      return browser.canPlaceSplitTab(source, beside: id)
    }, place: { item, before in
      guard case .tab(let source) = item.row else { return false }
      return browser.placeSplitTab(source, beside: id, before: before)
    })
  }

  @ViewBuilder
  private func pageContent(for id: UUID?, activate: (() -> Void)? = nil) -> some View {
    let status = id.map { browser.status(for: $0) } ?? browser.status
    VStack(spacing: 0) {
      if let error = status.error {
        Text(verbatim: error).padding(6).accessibilityIdentifier("page-error")
      }
      if let id, browser.floatingVideoTabID == id {
        ContentUnavailableView {
          Label("Video is floating", systemImage: "pip")
        } actions: {
          Button("Return Video to Tab") { browser.endFloatingVideo(returnToSource: true) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { activate?() })
      } else if let id, let displayed = browser.displayedView(for: id) {
        if browser.document(for: id) is LocalWebArchiveDocument {
          HStack(spacing: 5) {
            Image(systemName: "archivebox").accessibilityHidden(true)
            Text("Offline archive · Only saved content is available.")
              .accessibilityIdentifier("offline-archive")
          }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.bar)
          Divider()
        }
        if browser.page(for: id)?.reader.unavailable == true {
          Text("Reader is unavailable for this page.").font(.callout)
            .accessibilityIdentifier("reader-unavailable")
        }
        PageHost(page: displayed, activate: activate, acceptsPage: {
          guard browser.displayedView(for: id) === displayed, browser.floatingVideoTabID != id else { return false }
          if activate != nil { return browser.session.activeSplit?.contains(id) == true }
          return browser.session.selectedID == id && browser.session.activeSplit == nil
        }, onMount: browser.focusPaneWhenAttached)
          .id(status.attachmentRevision)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let id, browser.session.tab(id)?.isLocalDocument == true {
        ProgressView("Opening local document")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if status.extensionPageUnavailable {
        ContentUnavailableView(
          "Extension Page Unavailable", systemImage: "puzzlepiece.extension",
          description: Text(
            "Its address is saved. You can reopen the page when the extension loads in this profile."
          )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { activate?() }
      } else {
        ContentUnavailableView(
          browser.ready ? "New Tab" : "Opening Sight", systemImage: "globe",
          description: Text(browser.ready ? "Enter an address or search to begin." : "")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { activate?() }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var findBar: some View {
    HStack {
      TextField("Find in Page", text: $findText)
        .focused($findFocused)
        .accessibilityIdentifier("find-in-page")
        .accessibilityHint("Return finds the next match. Shift-Return finds the previous match.")
        .onSubmit { searchPage(backwards: false) }
        .onChange(of: findText) {
          resetFindSearch()
          searchPage(backwards: false, afterEdit: true)
        }
      Toggle("Match case", isOn: $findMatchCase)
        .toggleStyle(.checkbox)
        .fixedSize()
        .keyboardShortcut("c", modifiers: [.command, .option])
        .help("Match uppercase and lowercase letters exactly (⌥⌘C)")
        .accessibilityIdentifier("find-match-case")
        .onChange(of: findMatchCase) {
          resetFindSearch()
          searchPage(backwards: false)
        }
      control("Previous Match", image: "chevron.up", id: "find-previous") {
        searchPage(backwards: true)
      }
      .keyboardShortcut("g", modifiers: [.command, .shift])
      control("Next Match", image: "chevron.down", id: "find-next") {
        searchPage(backwards: false)
      }
      .keyboardShortcut("g", modifiers: .command)
      control("Close Find", image: "xmark", id: "close-find", action: dismissFind)
      if let findFeedback { Text(findFeedback).accessibilityIdentifier("find-result") }
    }
    .padding(6)
    .onExitCommand(perform: dismissFind)
  }

  private func searchPage(backwards: Bool, afterEdit: Bool = false) {
    guard showFind, !findText.isEmpty else { return }
    findSteps.append(backwards)
    guard findTask == nil else { return }
    let text = findText
    let matchCase = findMatchCase
    let document = browser.findDocumentRevision
    weak var view = browser.selectedDisplayedView
    findTask = Task {
      // Keep keyboard steps behind the initial lookup, even during the typing pause.
      if afterEdit { try? await Task.sleep(for: .milliseconds(100)) }
      while !Task.isCancelled, document == browser.findDocumentRevision,
        view === browser.selectedDisplayedView, findText == text, findMatchCase == matchCase, !findSteps.isEmpty {
        let stepBackwards = findSteps.removeFirst()
        let found = await browser.find(text, backwards: stepBackwards, matchCase: matchCase)
        if !Task.isCancelled, findText == text, findMatchCase == matchCase { findFeedback = found?.label }
      }
      if !Task.isCancelled { findTask = nil }
    }
  }

  private func resetFindSearch() {
    findTask?.cancel()
    findTask = nil
    findSteps.removeAll()
    browser.clearPageFind()
    findFeedback = nil
  }

  private func dismissFind() {
    closeFind(returnFocusToPage: true)
  }

  private func closeFind(returnFocusToPage: Bool = false) {
    guard showFind else { return }
    resetFindSearch()
    showFind = false
    findText = ""
    findMatchCase = false
    let page = browser.selectedDisplayedView
    if returnFocusToPage, let page { page.window?.makeFirstResponder(page) }
    findEditingView?.finishFindEditing(restore: returnFocusToPage && findEditingView === page)
    findEditingView = nil
  }

  private func libraryView(_ panel: BrowserController.LibraryPanel) -> some View {
    let entries = switch panel {
    case .history: browser.library.history
    case .bookmarks: browser.library.bookmarks
    case .readingList: browser.library.readingList
    }
    return VStack(alignment: .leading) {
      Text(panel.rawValue).font(.headline)
      if panel == .bookmarks { BookmarkImportControls(browser: browser).id(browser.profile.id) }
      if let warning = browser.libraryWarning { Text(warning) }
      if entries.isEmpty { Text("No \(panel.rawValue.lowercased()) entries.") }
      List(entries) { page in
        HStack {
          Button {
            browser.openLibraryPage(page)
          } label: {
            VStack(alignment: .leading) {
              Text(page.title ?? page.url.host ?? "Page")
              if let path = page.folderPath { Text(verbatim: path.joined(separator: " › ")).font(.caption) }
              Text(page.url.absoluteString).font(.caption).foregroundStyle(.secondary)
            }
          }
          .buttonStyle(.plain)
          Spacer()
          Button("Remove") { browser.removeLibraryPage(page, from: panel) }
            .accessibilityLabel("Remove \(page.title ?? page.url.absoluteString)")
            .disabled(panel == .bookmarks && browser.savingBookmarkImport)
        }
      }
      Button("Done") { browser.libraryPanel = nil }
        .keyboardShortcut(.cancelAction)
    }
    .padding()
    .frame(minWidth: 450, minHeight: 300)
  }

  private var sidebar: some View {
    let space = browser.session.selectedSpace
    return VStack(alignment: .leading, spacing: 10) {
      if browser.appearance.autoHidesRail && railRevealed {
        RailDismissButton(takesFocus: keyboardRail, action: dismissRail)
          .fixedSize()
      }
      if browser.appearance.layout == .vertical {
        railNavigation
        verticalTabList(in: space)
        verticalFooter(in: space)
      } else {
        profileSwitcher
        HStack {
          spaceSwitcher(space)
          control("New Space", image: "plus.circle", id: "new-space") { prompt(.newSpace) }
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text("Pinned").font(.caption).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
              Spacer()
              control("New Pinned Group", image: "folder.badge.plus", id: "new-pinned-group") {
                prompt(.newGroup(nil))
              }
            }
            pinnedTabs(in: nil, space: space)
            ForEach(space.groups.filter { $0.parentID == nil }) { group in
              groupRow(group, in: space)
            }
            Divider()
            HStack {
              Text("Tabs").font(.caption).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
              Spacer()
              control("New Tab", image: "plus", id: "new-tab", action: browser.openTab)
            }
            ForEach(space.tabs.filter { $0.section == .unpinned }) { tab in
              tabButton(tab, in: space)
            }
          }
        }
        HStack {
          Menu {
            Button("Export Workspace…", action: exportWorkspace)
            Button("Import Workspace…", action: chooseWorkspace)
          } label: {
            Label("Workspace", systemImage: "ellipsis.circle")
          }
          .accessibilityIdentifier("workspace-files")
          Spacer()
          if let selected = space.tabs.first(where: { $0.id == space.selectedID }) {
            actionsMenu("Selected Tab Actions", id: "selected-tab-actions") {
              tabActions(selected, in: space)
            }
          }
        }
      }
    }
    .padding([.horizontal, .bottom], railInset)
    .padding(.top, usesIntegratedTitlebar ? 4 : railInset)
    .padding(.top, zenMode ? 24 : 0)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background {
      if !usesOverlayWindowControls { Rectangle().fill(.regularMaterial) }
    }
    .onExitCommand { if railRevealed { dismissRail() } }
    .disabled(!browser.ready)
    .onChange(
      of: SidebarSelection(tabID: space.selectedID, groupPath: selectedGroupPath(in: space)),
      initial: true
    ) { _, selection in
      expandedGroups.formUnion(selection.groupPath)
    }
  }

  private var profileSwitcher: some View {
    Menu {
      ForEach(browser.profiles) { profile in
        Button {
          Task { await browser.selectProfile(profile.id) }
        } label: {
          if profile.id == browser.profile.id {
            Label(profile.name, systemImage: "checkmark")
          } else {
            Text(profile.name)
          }
        }
      }
      Divider()
      Button("New Profile…") { prompt(.newProfile) }
      if let id = browser.profile.id {
        Button("Rename Profile…") { prompt(.renameProfile(id), currentName: browser.profile.name) }
      }
      if browser.profiles.count > 1 {
        Button("Move Profile Earlier") { moveProfile(earlier: true) }
          .disabled(browser.profiles.first?.id == browser.profile.id)
        Button("Move Profile Later") { moveProfile(earlier: false) }
          .disabled(browser.profiles.last?.id == browser.profile.id)
      }
    } label: {
      Label(browser.profile.name, systemImage: "person.crop.circle").lineLimit(1)
    }
    .accessibilityLabel("Profiles: \(browser.profile.name)")
    .accessibilityIdentifier("profile-switcher")
  }

  private func spaceSwitcher(_ space: BrowserSpace) -> some View {
    Menu {
      ForEach(browser.session.spaces) { entry in
        Button {
          browser.selectSpace(entry.id)
        } label: {
          if entry.id == space.id {
            Label(entry.name, systemImage: "checkmark")
          } else {
            Text(entry.name)
          }
        }
      }
      Divider()
      Button("Rename Space") { prompt(.renameSpace(space.id), currentName: space.name) }
      Button("Move Space Earlier") { browser.moveSpace(space.id, by: -1) }
      Button("Move Space Later") { browser.moveSpace(space.id, by: 1) }
    } label: {
      Label(space.name, systemImage: "square.stack").lineLimit(1)
    }
    .accessibilityLabel("Spaces: \(space.name)")
    .accessibilityIdentifier("space-switcher")
  }

  private func verticalTabList(in space: BrowserSpace) -> some View {
    let visibleSelection = expandedGroups.isSuperset(of: selectedGroupPath(in: space)) ? space.selectedID : nil
    return ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          let rootPins = space.tabs.filter { $0.section == .pinned(groupID: nil) }
          if !rootPins.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48, maximum: 96), spacing: 4)], spacing: 4) {
              ForEach(rootPins) { tab in tabButton(tab, in: space, asTile: true) }
            }
            .padding(.bottom, 4)
          }
          ForEach(space.tabs.filter { $0.section == .unpinned }) { tab in tabButton(tab, in: space) }
          ForEach(space.groups.filter { $0.parentID == nil }) { group in
            groupRow(group, in: space)
              .padding(7)
              .background(
                .tint.opacity(expandedGroups.contains(group.id) ? 0.10 : 0.04),
                in: .rect(cornerRadius: 9)
              )
          }
          if browser.appearance.showsBookmarks && !browser.isPrivateSelection {
            WorkspaceBookmarks(browser: browser, inRail: true)
              .padding(.top, 6)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(2)
      }
      // A nested pin is available to scroll to only after its ancestors open.
      .onChange(of: visibleSelection, initial: true) { _, id in
        if let id { proxy.scrollTo(id) }
      }
    }
    .frame(maxHeight: .infinity)
  }

  private func verticalFooter(in space: BrowserSpace) -> some View {
    VStack(spacing: 6) {
      ScrollView(.horizontal) {
        HStack(spacing: 6) { pageTools }.buttonStyle(.borderless)
      }.scrollIndicators(.hidden)
      Divider()
      HStack(spacing: 5) {
        spaceSwitcher(space)
          .menuStyle(.borderlessButton)
        Spacer(minLength: 0)
        control("Open Bookmarks", image: "bookmark", id: "open-bookmarks") {
          browser.showLibrary(.bookmarks)
        }
        .disabled(browser.isPrivateSelection)
        SettingsLink { Image(systemName: "gearshape").frame(width: 23, height: 23).contentShape(Rectangle()) }
          .help("Settings").accessibilityLabel("Settings")
        Menu {
          profileSwitcher
          Button("New Space…") { prompt(.newSpace) }
          Button("New Pinned Group…") { prompt(.newGroup(nil)) }
          if let selected = space.tabs.first(where: { $0.id == space.selectedID }) {
            Menu("Selected Tab Actions") { tabActions(selected, in: space) }
          }
          Divider()
          Button("Export Workspace…", action: exportWorkspace)
          Button("Import Workspace…", action: chooseWorkspace)
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Workspace Actions").accessibilityIdentifier("workspace-files")
      }
      .buttonStyle(.borderless)
    }
  }

  private func selectedGroupPath(in space: BrowserSpace) -> [UUID] {
    let selected = space.tabs.first { $0.id == space.selectedID }
    var path: [UUID] = []
    var groupID = selected?.pin?.groupID
    while let id = groupID {
      path.append(id)
      groupID = space.groups.first { $0.id == id }?.parentID
    }
    return path
  }

  private func pinnedTabs(in groupID: UUID?, space: BrowserSpace) -> some View {
    ForEach(space.tabs.filter { $0.section == .pinned(groupID: groupID) }) { tab in
      tabButton(tab, in: space)
    }
  }

  private func groupRow(_ group: PinnedGroup, in space: BrowserSpace, depth: Int = 0) -> AnyView {
    let isExpanded = Binding(
      get: { expandedGroups.contains(group.id) },
      set: { expanded, transaction in
        var change = transaction
        if usesOverlayWindowControls {
          change.disablesAnimations = change.disablesAnimations || reduceMotion
          change.animation = change.disablesAnimations ? nil : .easeOut(duration: 0.16)
        }
        withTransaction(change) {
          if expanded { expandedGroups.insert(group.id) } else { expandedGroups.remove(group.id) }
        }
      }
    )
    return AnyView(
      DisclosureGroup(isExpanded: isExpanded) {
        VStack(alignment: .leading, spacing: 6) {
          pinnedTabs(in: group.id, space: space)
          ForEach(space.groups.filter { $0.parentID == group.id }) { child in
            groupRow(child, in: space, depth: depth + 1)
          }
        }
        .padding(.leading, depth < 4 ? 14 : 0)
      } label: {
        Label(group.name, systemImage: "folder")
          .lineLimit(1)
          .padding(.trailing, 30)
          .accessibilityIdentifier("pinned-group-\(group.id)")
          .modifier(rowDrag(.group(group.id), siblings: .groups(group.parentID), in: space))
          .contextMenu { groupActions(group, in: space) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .topTrailing) {
        actionsMenu("\(group.name) Group Actions", id: "pinned-group-actions-\(group.id)") {
          groupActions(group, in: space)
        }
      }
    )
  }

  @ViewBuilder
  private func groupActions(_ group: PinnedGroup, in space: BrowserSpace) -> some View {
    Button("Rename Group") { prompt(.renameGroup(group.id), currentName: group.name) }
    Button("New Subgroup") { prompt(.newGroup(group.id)) }
    Button("Move Group Up") { browser.moveGroup(group.id, by: -1) }
    Button("Move Group Down") { browser.moveGroup(group.id, by: 1) }
    Menu("Move Group Under") {
      Button("Pinned Root") { browser.reparentGroup(group.id, under: nil) }
      ForEach(space.groups.filter { $0.id != group.id }) { parent in
        Button(parent.name) { browser.reparentGroup(group.id, under: parent.id) }
      }
    }
  }

  private func tabButton(_ tab: BrowserTab, in space: BrowserSpace, asTile: Bool = false) -> some View {
    let title =
      tab.displayTitle.flatMap { $0.isEmpty ? nil : $0 }
      ?? tab.pin?.home.host ?? tab.url?.host ?? "New Tab"
    let pinTitle = tab.customName ?? tab.pin.map(PinTile.label) ?? title
    let index = space.tabs.firstIndex { $0.id == tab.id } ?? 0
    let selected = browser.session.selectedID == tab.id
    let neutralSelection = usesOverlayWindowControls
    let rowShape = RoundedRectangle(cornerRadius: neutralSelection ? 7 : 5)
    let selection = neutralSelection
      ? Color.white.opacity(colorScheme == .dark ? 0.15 : 0.55)
      : Color.accentColor.opacity(0.22)
    let select = Button {
      browser.selectTab(tab.id, focusPane: true)
      if browser.selectedDisplayedView != nil { addressFocused = false }
    } label: {
      if asTile, let home = tab.pin?.home {
        PinTile(browser: browser, tab: tab, home: home, selected: selected)
          .id(PinTile.Identity(profile: browser.profile.id, tab: tab.id, home: home))
      } else {
        Label(title, systemImage: tab.isPrivate ? "eye.slash" : tab.isLocalDocument ? "doc.text" : (tab.pin == nil ? "globe" : "pin"))
          .lineLimit(1).padding(.horizontal, 8).padding(.vertical, 5)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(selected ? selection : Color.clear, in: rowShape)
          .overlay {
            if selected && neutralSelection && (contrast == .increased || reduceTransparency) {
              rowShape.strokeBorder(.primary, lineWidth: 1).allowsHitTesting(false)
            }
          }
      }
    }
    .buttonStyle(.plain)
    .help(asTile ? pinTitle : title)
    .accessibilityLabel(tab.isPrivate ? "Private tab: \(title)" : (asTile ? pinTitle : title))
    .accessibilityIdentifier("tab-\(index)")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .modifier(rowDrag(.tab(tab.id), siblings: tab.pin.map { .pins($0.groupID) } ?? .tabs, in: space))
    .contextMenu { tabActions(tab, in: space) }

    return HStack(spacing: 2) {
      select
      if let audio = browser.audioControl(for: tab.id), let muted = audio.outputMuted, !asTile || muted {
        let action = muted ? "Unmute Tab" : "Mute Tab"
        Button { audio.setOutputMuted(!muted) } label: {
          Image(systemName: muted ? "speaker.slash.fill" : "speaker")
            .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focusable(interactions: .edit)
        .onKeyPress(.space) {
          audio.setOutputMuted(!muted)
          return .handled
        }
        .help(action)
        .accessibilityLabel("\(action): \(title)")
        .accessibilityValue(muted ? "Muted" : "Unmuted")
        .accessibilityIdentifier("tab-audio-\(index)")
      }
    }
    .id(tab.id)
  }

  private func rowDrag(
    _ row: WorkspaceRow, siblings: SidebarRowPayload.Siblings, in space: BrowserSpace
  ) -> SidebarRowDrag {
    let payload = SidebarRowPayload(
      window: dragWindow, profile: browser.profile.id, space: space.id, siblings: siblings, row: row)
    return SidebarRowDrag(payload: payload, dragged: $draggedRow, anchor: dragAnchor, started: {
      browser.windowRoster?.beginDragging(payload, from: browser)
    }, finished: { frame in
      guard let windows = browser.windowRoster else { return }
      defer { windows.endDragging(payload) }
      if let frame, let source = windows.dragSource(payload), case .tab(let id) = row {
        moveWindowTab(id, from: source, to: nil, frame: frame, open: openWindow)
      }
    }) { source in
      browser.reorder(source, onto: row, profileID: payload.profile, spaceID: payload.space)
    }
  }

  @ViewBuilder
  private func tabActions(_ tab: BrowserTab, in space: BrowserSpace) -> some View {
    if let audio = browser.audioControl(for: tab.id), let muted = audio.outputMuted {
      Button(muted ? "Unmute Tab" : "Mute Tab") { audio.setOutputMuted(!muted) }
    }
    Button("Rename Tab…") {
      prompt(.renameTab(tab.id, profile: browser.profile.id), currentName: tab.customName ?? "")
    }
    .disabled(!browser.ready)
    Button("Duplicate Tab") { browser.duplicateTab(tab.id) }
      .disabled(!browser.ready || !tab.canDuplicate)
    WindowTabActions(browser: browser, tab: tab)
    Button("Put Tab to Sleep…") { browser.openMemoryCleanup(forTab: tab.id) }
      .disabled(!browser.canReviewForSleep(tab))
    if browser.canSplit(with: tab.id) {
      Button("Split With Selected Tab") { browser.splitWithTab(tab.id) }
    }
    Button(tab.pin == nil ? "Pin Tab" : "Unpin Tab") { browser.togglePin(tab.id) }
      .disabled(tab.pin == nil && (tab.url == nil || tab.isPrivate))
    if tab.pin != nil {
      Button("Go to Pin Home") {
        addressFocused = false
        browser.goToPinHome(tab.id)
      }
      Menu("Move Pin to Group") {
        Button("Pinned Root") { browser.groupTab(tab.id, in: nil) }
        ForEach(space.groups) { group in
          Button(group.name) { browser.groupTab(tab.id, in: group.id) }
        }
      }
    }
    if browser.session.spaces.count > 1 {
      Menu("Move Tab to Space") {
        ForEach(browser.session.spaces.filter { $0.id != space.id }) { target in
          Button(target.name) { browser.moveTab(tab.id, toSpace: target.id) }
        }
      }
    }
    Button("Close Tab") { browser.closeTab(tab.id) }
    RelatedTabCloseButtons(browser: browser, reference: tab.id, spaceID: space.id,
                           profileID: browser.profile.id, expanded: expandedGroups)
  }

  private func actionsMenu<Content: View>(
    _ label: String, id: String, @ViewBuilder content: () -> Content
  ) -> some View {
    Menu(content: content) {
      Label(label, systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(label)
    .accessibilityLabel(label)
    .accessibilityIdentifier(id)
  }

  private func prompt(_ action: NameAction, currentName: String = "") {
    naming = action
    name = currentName
    showNamePrompt = true
  }

  private func moveProfile(earlier: Bool) {
    do { try browser.moveCurrentProfile(earlier: earlier) }
    catch { workspaceError = "Sight could not save the profile order." }
  }

  private var canSaveName: Bool {
    switch naming {
    case .newProfile: browser.availableProfileName(name) != nil
    case .renameProfile(let id): browser.availableProfileName(name, renaming: id) != nil
    default: true
    }
  }

  private func saveName() {
    switch naming {
    case .newProfile:
      let profileName = name
      Task { await browser.createProfile(profileName) }
    case .renameProfile(let id):
      do { try browser.renameProfile(id, to: name) }
      catch { workspaceError = "Sight could not save the profile name." }
    case .newSpace: browser.createSpace(name)
    case .renameSpace(let id): browser.renameSpace(id, to: name)
    case .newGroup(let parent):
      browser.createGroup(name, parentID: parent)
      if let parent { expandedGroups.insert(parent) }
    case .renameTab(let id, let profile):
      if browser.profile.id == profile { browser.renameTab(id, to: name) }
    case .renameGroup(let id): browser.renameGroup(id, to: name)
    case nil: break
    }
  }

  private func exportWorkspace() {
    let panel = NSSavePanel()
    panel.title = "Export Workspace"
    panel.message = "This file contains browsing metadata, including saved page addresses."
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = "Sight Workspace.json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try WorkspaceArchive.encode(browser.session).write(to: url, options: .atomic)
    } catch {
      workspaceError = "Sight could not export the workspace."
    }
  }

  private func chooseWorkspace() {
    let panel = NSOpenPanel()
    panel.title = "Import Workspace"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      pendingImport = try WorkspaceArchive.decode(Data(contentsOf: url))
      showImportConfirmation = true
    } catch {
      workspaceError = "Sight could not read this workspace. The current workspace has not changed."
    }
  }

  private func confirmImport() {
    guard let imported = pendingImport else { return }
    pendingImport = nil
    Task { @MainActor in
      let replaced = await browser.importWorkspace(imported)
      if !replaced {
        workspaceError =
          "Sight could not import the workspace. The current workspace has not changed."
      }
    }
  }

  private var addressRequest: BrowserController.AddressRequest? {
    guard addressFocused || showAddressOverlay, suggestingAddresses else { return nil }
    return browser.addressRequest
  }

  private var addressMatches: [LocalAddressMatch] {
    guard let request = completedAddressRequest, request == addressRequest else { return [] }
    return completedAddressMatches
  }

  private var showSearchAction: Bool {
    guard (addressFocused || showAddressOverlay) && suggestingAddresses else { return false }
    if case .search = browser.addressIntent(for: browser.addressText) { return true }
    return false
  }

  private var addressMatchList: some View {
    VStack(alignment: .leading, spacing: 1) {
      if showSearchAction {
        Button { commitAddress(nil) } label: {
          Label("Search with " + browser.sitePreferences.searchEngine.rawValue, systemImage: "magnifyingglass")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("address-search-action")
      }
      ForEach(addressMatches) { match in
        let detail = suggestionDetail(match)
        Button { commitAddress(match) } label: {
          HStack(spacing: 8) {
            Image(systemName: detail.icon).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
              Text(match.title ?? match.url.host ?? match.url.absoluteString).lineLimit(1)
              Text(match.url.absoluteString).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(detail.label).font(.caption).lineLimit(1).foregroundStyle(.secondary)
          }
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background(highlightedAddress == match ? Color.accentColor.opacity(0.2) : .clear)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(suggestionAnnouncement(match))
        .accessibilityAddTraits(highlightedAddress == match ? .isSelected : [])
        .accessibilityIdentifier("address-suggestion")
      }
    }
    .padding(.horizontal, 6).padding(.bottom, 4)
  }

  private func suggestionDetail(_ match: LocalAddressMatch) -> (label: String, icon: String) {
    switch match.source {
    case .tab(_, let window, let space):
      return (window == nil ? "Switch to tab · " + space : "Switch window · " + space, "rectangle.on.rectangle")
    case .bookmark: return ("Bookmark", "bookmark")
    case .history: return ("History", "clock")
    }
  }

  private func suggestionAnnouncement(_ match: LocalAddressMatch) -> String {
    [suggestionDetail(match).label, match.title, match.url.absoluteString].compactMap { $0 }.joined(separator: ", ")
  }

  private func stepAddressSuggestion(_ direction: Int) {
    let matches = addressMatches
    guard !matches.isEmpty else { return }
    if let index = matches.firstIndex(where: { $0 == highlightedAddress }) {
      highlightedAddress = matches[min(max(index + direction, 0), matches.count - 1)]
    } else {
      highlightedAddress = direction > 0 ? matches.first : matches.last
    }
    if NSWorkspace.shared.isVoiceOverEnabled, let match = highlightedAddress, let window = NSApp.keyWindow {
      NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
        .announcement: suggestionAnnouncement(match),
        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
    }
  }

  private func dismissAddressSuggestions() {
    suggestingAddresses = false
    highlightedAddress = nil
  }

  private func commitAddress(_ match: LocalAddressMatch?) {
    if let match {
      guard let request = completedAddressRequest, addressMatches.contains(match) else { return }
      browser.submitAddressSuggestion(match, from: request)
    } else {
      _ = browser.submitAddress()
    }
    dismissAddressSuggestions()
  }

  private func revealRail() {
    keyboardRail = true
    railRevealed = true
  }

  private func dismissRail() {
    railRevealed = false
    keyboardRail = false
    if let page = browser.selectedDisplayedView {
      page.window?.makeFirstResponder(page)
    }
  }

  private func focusAddress() {
    if browser.appearance.layout == .vertical {
      addressFocused = false
      transferredAddressSelection = nil
      overlayFocusRequest += 1
      showAddressOverlay = true
    } else {
      addressFocused = true
    }
  }

  private func closeAddressOverlay() {
    showAddressOverlay = false
    addressFocused = false
    dismissAddressSuggestions()
    browser.addressText = browser.status.committedURL?.absoluteString ?? ""
    if let page = browser.selectedDisplayedView {
      page.window?.makeFirstResponder(page)
    }
  }

  private var horizontalTabs: some View {
    let space = browser.session.selectedSpace
    return HStack(spacing: 4) {
      control("Workspace", image: "sidebar.left", id: "open-workspace") { showWorkspace.toggle() }
        .popover(isPresented: $showWorkspace) { sidebar.frame(width: 250, height: 440) }
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 2) {
            ForEach(space.tabs) { tab in
              tabButton(tab, in: space).frame(maxWidth: 180)
            }
          }
        }
        .scrollIndicators(.hidden)
        .onChange(of: space.selectedID, initial: true) { _, id in
          if let id { proxy.scrollTo(id) }
        }
      }
      control("New Tab", image: "plus", id: "new-tab", action: browser.openTab)
    }
    .padding(.horizontal, 6).padding(.vertical, 4)
    .accessibilityElement(children: .contain).accessibilityIdentifier("horizontal-tabs")
  }

  private var railNavigation: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 0) {
        if usesIntegratedTitlebar {
          // The window buttons pass through clicks in the surrounding space.
          Color.clear
            .frame(minWidth: BrowserWindowControls.width - railInset, maxWidth: .infinity)
            .frame(height: 23)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
            .accessibilityHidden(true)
        }
        navigationButtons
        control("Home", image: "house", id: "go-home", action: browser.goHome)
        if !usesIntegratedTitlebar { Spacer(minLength: 0) }
      }
      .buttonStyle(.plain)
      HStack(spacing: 6) {
        Button(action: focusAddress) {
          HStack(spacing: 6) {
            Image(systemName: selectedDocumentIdentity != nil ? "doc" : "magnifyingglass")
              .foregroundStyle(.secondary)
            Text(verbatim: selectedDocumentIdentity ?? browser.status.committedURL?.host ?? "Address or search")
              .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 31)
          .background(.primary.opacity(0.065), in: .rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("compact-address")
        control("New Tab", image: "plus", id: "new-tab", action: browser.openTab)
          .buttonStyle(.borderless)
      }
      HStack(spacing: 4) { privateBadge; originLabel }
    }
  }

  @ViewBuilder private var privateBadge: some View {
    if browser.isPrivateSelection {
      Label("Private", systemImage: "eye.slash")
        .font(.caption)
        .accessibilityIdentifier("private-browsing")
    }
  }

  @ViewBuilder private var navigationButtons: some View {
    control("Back", image: "chevron.left", id: "go-back", action: browser.goBack)
      .disabled(browser.selectedNavigationPage?.canGoBack != true)
    control("Forward", image: "chevron.right", id: "go-forward", action: browser.goForward)
      .disabled(browser.selectedNavigationPage?.canGoForward != true)
    if browser.status.isLoading {
      control("Stop Loading", image: "xmark", id: "stop-loading", action: browser.stop)
    } else {
      control("Reload", image: "arrow.clockwise", id: "reload", action: browser.reload)
        .disabled(selectedDocumentIdentity != nil)
    }
  }

  @ViewBuilder private var pageTools: some View {
    control(
      browser.selectedPage?.reader.view == nil ? "Show Reader" : "Hide Reader",
      image: browser.selectedPage?.reader.view == nil ? "doc.plaintext" : "doc.plaintext.fill",
      id: "toggle-reader", action: browser.toggleReader
    )
    .disabled(!browser.canToggleReader)
    control("Close Tab", image: "xmark.square", id: "close-tab", action: browser.closeSelected)
      .disabled(!browser.ready)
    control("Downloads", image: "arrow.down.circle", id: "downloads") { browser.showsDownloads.toggle() }
      .popover(isPresented: $browser.showsDownloads) { downloadList }
    if let extensions = browser.extensions, !browser.isPrivateSelection {
      ForEach(extensions.items.filter { $0.enabled && extensions.hasAction($0.id) }.prefix(3)) {
        item in
        ExtensionActionButton(item: item, extensions: extensions, compact: true)
          .frame(width: 27, height: 24)
      }
      control("Manage Extensions", image: "puzzlepiece.extension", id: "manage-extensions") {
        showExtensions = true
      }
    }
  }

  private var originLabel: some View {
    Text(verbatim: selectedDocumentIdentity ?? browser.origin)
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .truncationMode(.middle)
      .accessibilityLabel(selectedDocumentIdentity ?? "Committed origin: \(browser.origin)")
      .accessibilityIdentifier("committed-origin")
  }

  private var selectedDocumentIdentity: String? {
    guard let id = browser.session.selectedID, let tab = browser.session.tab(id), tab.isLocalDocument else { return nil }
    return "Local file · " + (tab.title ?? "Document")
  }

  private var addressBinding: Binding<String> {
    Binding(
      get: { browser.addressText },
      set: {
        browser.addressText = $0
        highlightedAddress = nil
        suggestingAddresses = true
      })
  }

  private var addressField: some View {
    TextField("Address or search", text: addressBinding)
      .focused($addressFocused)
      .accessibilityIdentifier("address")
      .disabled(!browser.ready)
      .background { suggestionKeys }
      .onSubmit { commitAddress(highlightedAddress) }
  }

  @ViewBuilder private var suggestionKeys: some View {
    if showAddressOverlay || showSearchAction || !addressMatches.isEmpty {
      AddressSuggestionKeys { key in
        switch key {
        case .next:
          guard !addressMatches.isEmpty else { return false }
          stepAddressSuggestion(1)
        case .previous:
          guard !addressMatches.isEmpty else { return false }
          stepAddressSuggestion(-1)
        case .dismiss:
          if showAddressOverlay { closeAddressOverlay() } else { dismissAddressSuggestions() }
        case .accept:
          guard let highlightedAddress else { return false }
          commitAddress(highlightedAddress)
        }
        return true
      }
      .accessibilityHidden(true)
    }
  }

  private var navigationBar: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        privateBadge
        navigationButtons
        addressField
        pageTools
      }
      originLabel
    }
    .padding(6)
  }

  private var downloadList: some View {
    let items = browser.downloads.items.filter { $0.isPrivate == browser.isPrivateSelection }
    return VStack(alignment: .leading, spacing: 8) {
      Text("Downloads").font(.headline)
      if items.isEmpty { Text("No downloads in this session.") }
      ForEach(items.prefix(12)) { item in
        VStack(alignment: .leading) {
          Text(item.name).lineLimit(1)
          HStack {
            if item.state == .transferring {
              TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                ProgressView(value: browser.downloads.progress(for: item.id))
                  .accessibilityLabel(item.state.rawValue)
              }
            } else {
              Text(item.state.rawValue).foregroundStyle(.secondary)
            }
            if item.state == .transferring || item.state == .choosing {
              Button("Cancel") { browser.downloads.cancel(item.id) }
                .accessibilityLabel("Cancel \(item.name)")
            }
          }
        }
      }
    }
    .padding()
    .frame(width: 300)
  }

  private func control(
    _ label: String, image: String, id: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: image)
        .frame(minWidth: browser.appearance.layout == .vertical ? 23 : nil,
               minHeight: browser.appearance.layout == .vertical ? 23 : nil)
        .contentShape(Rectangle())
    }
      .help(label)
      .accessibilityLabel(label)
      .accessibilityIdentifier(id)
  }
}

private struct ExtensionManagementView: View {
  let browser: BrowserController
  let extensions: ExtensionManager
  @Environment(\.dismiss) private var dismiss
  @State private var listing = ""
  @State private var task: Task<Void, Never>?
  @State private var removing: ExtensionManager.Item?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Extensions — \(browser.profile.name)").font(.headline)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if let error = extensions.error { Text(error).foregroundStyle(.red) }
      if let status = extensions.updateStatus { Text(status) }
      if extensions.busy || extensions.isCheckingUpdate { ProgressView().controlSize(.small) }
      if let review = extensions.review {
        reviewView(review)
      } else {
        if extensions.host.hasPendingReview && !extensions.isCheckingUpdate {
          Text("An extension review or update check is open in another window.")
        }
        HStack {
          TextField("Chrome Web Store listing URL", text: $listing)
          Button("Fetch for Review") {
            task = Task { await extensions.prepareStoreInstall(listing) }
          }
          .disabled(listing.isEmpty)
        }
        .disabled(extensions.busy || extensions.host.hasPendingReview)
        Text(
          "Fetching sends the extension ID to Google. The extension will not run until approved."
        )
        .foregroundStyle(.secondary)
        #if DEBUG
          Button("Load Unpacked Folder…") {
            task = Task { await extensions.prepareDeveloperInstall() }
          }
          .disabled(extensions.busy || extensions.host.hasPendingReview)
        #endif
        List(extensions.items) { item in installed(item) }
          .disabled(extensions.busy)
      }
    }
    .padding()
    .frame(width: 620, height: 480)
    .onDisappear {
      task?.cancel()
      extensions.discardReview()
    }
    .alert(
      "Remove Extension?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) { Task { await extensions.remove(item.id) } }
    } message: { item in
      Text(verbatim: item.name)
    }
  }

  private func reviewView(_ review: ExtensionManager.Review) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(
        review.replacingVersion == nil ? "Review Extension Permissions" : "Review Extension Update"
      )
      .font(.headline)
      Text(verbatim: "\(review.item.name) — \(review.item.packageVersion ?? "Unknown version")")
      if let current = review.replacingVersion, let offered = review.offeredVersion {
        Text(verbatim: "\(current) → \(offered)")
      }
      if review.item.developer {
        Text("Unsigned, unpacked developer code. Load only code you control. Session only.")
      } else {
        Text(verbatim: "Verified ID: \(review.item.id)")
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if review.reenrolling {
            Text("This installation has no verified key pin. Reinstalling resets its site grants.")
          }
          if review.replacingVersion != nil {
            Text("New or changed permission declarations").font(.subheadline.bold())
            Text(
              verbatim: review.additions.isEmpty ? "None" : review.additions.joined(separator: "\n")
            )
          }
          Text("Capabilities approved by installing").font(.subheadline.bold())
          Text(
            verbatim: review.item.permissions.isEmpty
              ? "None" : review.item.permissions.joined(separator: ", "))
          Text("Requested site access (not granted at install)").font(.subheadline.bold())
          Text(verbatim: review.hosts.isEmpty ? "None" : review.hosts.joined(separator: "\n"))
          Text(
            "Extensions can contact their own services. Optional capability requests are denied.")
          if review.item.permissions.contains("tabs") {
            Text("Tabs permission can expose regular tab URLs and titles across sites.")
          }
          if review.item.permissions.contains("declarativeNetRequest") {
            Text("Declarative rules can block requests beyond the sites you grant.")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Button("Cancel Review", role: .cancel, action: extensions.discardReview)
        Button(approvalTitle(review)) {
          Task { await extensions.approve() }
        }
      }
    }
  }

  private func approvalTitle(_ review: ExtensionManager.Review) -> String {
    if review.reenrolling { return "Approve and Reinstall" }
    if review.replacingVersion != nil { return "Approve Update" }
    return review.item.developer ? "Load Extension" : "Approve and Install"
  }

  private func installed(_ item: ExtensionManager.Item) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: "\(item.name) — \(item.packageVersion ?? "Unknown version")")
      if item.developer { Text("Unpacked · session only").foregroundStyle(.secondary) }
      HStack {
        Button(item.enabled ? "Disable" : "Enable") {
          Task { await extensions.setEnabled(!item.enabled, for: item.id) }
        }
        Button("Remove", role: .destructive) { removing = item }
        if !item.developer && item.enabled {
          Button(item.keyHash == nil ? "Review Reinstall…" : "Check for Update") {
            task = Task { await extensions.checkForUpdate(item.id) }
          }
          .disabled(extensions.host.hasPendingReview)
          if let previous = item.previous {
            Button(previous.packageVersion.map { "Roll Back to \($0)" } ?? "Roll Back") {
              Task { await extensions.rollBack(item.id) }
            }
            .disabled(extensions.host.hasPendingReview)
          }
        }
        if item.enabled && extensions.hasAction(item.id) {
          ExtensionActionButton(item: item, extensions: extensions, compact: false)
            .fixedSize()
        }
      }
      let current = browser.status.committedURL
      let allowed = extensions.siteIsAllowed(item, on: current)
      if allowed || extensions.canAllow(item.id, on: current) {
        Button(allowed ? "Revoke Access to This Site" : "Allow Access to This Site") {
          extensions.setSite(!allowed, for: item.id, url: current)
        }
        .disabled(!allowed && browser.status.isLoading)
        Text(
          "Applies to all paths and ports on this scheme and hostname. Reload to clear existing page changes."
        )
        .font(.caption)
      }
      if !item.sites.isEmpty {
        DisclosureGroup("Granted Sites") {
          ForEach(item.sites.sorted(), id: \.self) { site in
            HStack {
              Text(verbatim: site)
              Spacer()
              Button("Revoke") { extensions.setSite(false, for: item.id, url: URL(string: site)) }
                .accessibilityLabel("Revoke access to \(site)")
            }
          }
        }
      }
    }
  }
}

private struct ExtensionActionButton: NSViewRepresentable {
  let item: ExtensionManager.Item
  let extensions: ExtensionManager
  let compact: Bool

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSButton {
    NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.press(_:)))
  }

  func updateNSView(_ button: NSButton, context: Context) {
    context.coordinator.invoke = { extensions.runAction(item.id, anchoredAt: $0) }
    button.title = compact ? "" : "Open Action"
    button.image =
      compact
      ? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil) : nil
    button.toolTip = item.name
    button.setAccessibilityLabel("Open \(item.name) extension action")
  }

  @MainActor
  final class Coordinator: NSObject {
    var invoke: ((NSButton) -> Void)?

    @objc func press(_ button: NSButton) { invoke?(button) }
  }
}

/// The row menu and the keyboard-accessible File menu use the same window targets.
struct WindowTabActions: View {
  let browser: BrowserController
  let tab: BrowserTab
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    if tab.canMoveToAnotherWindow, let windows = browser.windowRoster, browser.acceptsWindowTransfer {
      Button("Move to New Window") { moveWindowTab(tab.id, from: browser, to: nil, open: openWindow) }
      let destinations = windows.destinations(from: browser)
      if !destinations.isEmpty {
        Menu("Move to Window") {
          ForEach(destinations) { target in
            Button(target.label) { moveWindowTab(tab.id, from: browser, to: target.id, open: openWindow) }
          }
        }
      }
    }
  }
}

@MainActor
private func moveWindowTab(
  _ tab: UUID, from source: BrowserController, to destination: UUID?, frame: NSRect? = nil, open: OpenWindowAction
) {
  guard let windows = source.windowRoster else { return }
  Task {
    if let id = await windows.moveTab(tab, from: source, to: destination) {
      if let frame { windows.controller(for: id)?.initialDragFrame = frame }
      open(id: "sight-browser", value: id)
    } else if !windows.quitting, source.session.tab(tab) != nil {
      source.reportWindowWarning("The tab could not be moved to that window.")
    }
  }
}

private struct PageHost: NSViewRepresentable {
  let page: NSView
  let activate: (() -> Void)?
  let acceptsPage: () -> Bool
  let onMount: (NSView) -> Void

  func makeNSView(context: Context) -> Container { Container() }

  func updateNSView(_ container: Container, context: Context) {
    container.activate = activate
    container.onMount = onMount
    // A retiring SwiftUI stage must not take a page back from its replacement.
    guard acceptsPage(), page.superview !== container, page.window?.identifier?.rawValue != "floating-video" else { return }
    for sibling in container.subviews { sibling.removeFromSuperview() }
    page.removeFromSuperview()
    page.frame = container.bounds
    page.autoresizingMask = [.width, .height]
    container.addSubview(page)
    if container.window != nil { onMount(page) }
  }

  final class Container: NSView {
    var onMount: ((NSView) -> Void)?
    var activate: (() -> Void)? { didSet { updateMonitor() } }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateMonitor()
      if window != nil, let page = subviews.first { onMount?(page) }
    }

    private func updateMonitor() {
      guard activate != nil, window != nil else {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        return
      }
      guard monitor == nil else { return }
      // Observe the original WebKit click before navigation or a permission callback
      // can consult selection. Leave event delivery and first responder to AppKit.
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) {
        [weak self] event in
        guard let self, let window, window === event.window, window.attachedSheet == nil else { return event }
        if event.type == .keyDown {
          guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return event }
          if event.keyCode != 48 {
            // Accessibility can focus a WebKit field without a mouse event.
            // A text edit belongs to its owning pane; browser shortcuts keep their selected target.
            if event.specialKey == nil || event.keyCode == 51 || event.keyCode == 117,
              let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
              activate?()
            }
            return event
          }
          guard !event.modifierFlags.contains(.option) else { return event }
          let previous = window.firstResponder
          DispatchQueue.main.async { [weak self, weak window, weak previous] in
            guard let self, let window, self.window === window,
              let responder = window.firstResponder as? NSView, responder !== previous,
              responder.isDescendant(of: self) else { return }
            self.activate?()
          }
        } else if let content = window.contentView, let parent = content.superview,
          let hit = content.hitTest(parent.convert(event.locationInWindow, from: nil)), hit.isDescendant(of: self) {
          activate?()
        }
        return event
      }
    }
  }
}
