// SPDX-License-Identifier: MPL-2.0
import SightCore
import SwiftUI

/// Both engines evaluate the same bounded main-frame reader in an isolated world.
enum PalettePageText {
  static let reader = """
    (() => {
      if (!["text/html", "application/xhtml+xml"].includes(document.contentType) || !document.body || document.designMode.toLowerCase() === 'on') return '';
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
      return text.trim().slice(0, 8192);
    })()
    """
}

@MainActor @Observable
final class CommandPalette {
  enum Action: String, CaseIterable {
    case bookmark = "Add Bookmark"
    case save = "Add to Reading List"
    case readingList = "Open Reading List"
    case websiteData = "Manage Website Data"
    case tabMemory = "Manage Tab Memory"
    case sharePage = "Share Page…"
    case floatVideo = "Float Video"
    case returnVideo = "Return Video to Tab"
    case reloadFromOrigin = "Reload Page From Origin"
    case duplicateTab = "Duplicate Tab"

    func matches(_ term: String) -> Bool {
      if term.isEmpty || rawValue.localizedCaseInsensitiveContains(term) { return true }
      if self == .reloadFromOrigin { return "Hard Reload".localizedCaseInsensitiveContains(term) }
      if self == .floatVideo { return "Picture in Picture".localizedCaseInsensitiveContains(term) || term.lowercased() == "pip" }
      guard self == .sharePage else { return false }
      return ["Add to Notes", "Add to Reminders"].contains { $0.localizedCaseInsensitiveContains(term) }
    }

    @MainActor func isAvailable(in browser: BrowserController) -> Bool {
      switch self {
      case .bookmark: browser.canSavePalettePage && !browser.savingBookmarkImport
      case .save: browser.canSavePalettePage
      case .tabMemory: true
      case .sharePage: browser.shareablePageURL != nil
      case .floatVideo: browser.canFloatVideo
      case .returnVideo: browser.floatingVideoTabID != nil
      case .reloadFromOrigin: browser.canReloadFromOrigin
      case .duplicateTab: browser.canDuplicateSelectedTab
      case .readingList, .websiteData: !browser.isPrivateSelection
      }
    }
  }

  enum Choice: Hashable {
    case match(PaletteSearch.Destination)
    case action(Action)
    case address(String)
    case calculation(String)
  }

  struct Row: Identifiable {
    let id: Choice
    let title: String
    let detail: String
    let symbol: String
  }

  private weak var browser: BrowserController?
  private let sourceTab: UUID?
  private let sourceURL: URL?
  private let profile: UUID?
  private let isPrivate: Bool
  private var otherWindows: [PaletteSearch.Window] = []
  private var index: PaletteSearch?
  private var indexing: Task<Void, Never>?
  private var filtering: Task<Void, Never>?
  private var preferredChoice: Choice?
  private var activateWhenReady = false
  var query = "" {
    didSet {
      if oldValue != query {
        preferredChoice = nil
        activateWhenReady = false
        search()
      }
    }
  }
  private(set) var rows: [Row] = []
  private(set) var selection = 0
  private(set) var searching = true
  fileprivate var isExplicitCalculation: Bool { term.hasPrefix("=") }
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  var emptyMessage: LocalizedStringKey {
    if searching { return "Searching…" }
    return isExplicitCalculation ? "Enter a valid calculation" : "No matches"
  }

  init(browser: BrowserController) {
    self.browser = browser
    sourceTab = browser.session.selectedID
    sourceURL = browser.status.committedURL
    profile = browser.profile.id
    isPrivate = browser.isPrivateSelection
  }

  /// Observe open-window membership, mode and searchable contents only while this palette is active.
  func observeOtherWindows() {
    guard !isPrivate, let browser, let roster = browser.windowRoster else { return }
    otherWindows = withObservationTracking {
      roster.paletteWindows(from: browser)
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, let browser = self.browser, browser.palette === self else { return }
        self.observeOtherWindows()
        browser.refreshPalette()
      }
    }
  }

  func rebuild(session: BrowserSession, library: BrowsingLibrary, text: [UUID: String]) {
    indexing?.cancel()
    filtering?.cancel()
    if rows.indices.contains(selection) { preferredChoice = rows[selection].id }
    index = nil
    search()
    let mode = isPrivate
    let windows = otherWindows
    indexing = Task { [weak self] in
      let worker = Task.detached(priority: .userInitiated) {
        PaletteSearch(session: session, library: library, isPrivate: mode, text: text, otherWindows: windows)
      }
      let built = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled, let self else { return }
      index = built
      if searching { search() }
    }
  }

  func stop() {
    indexing?.cancel()
    filtering?.cancel()
    activateWhenReady = false
  }

  private func search() {
    filtering?.cancel()
    let term = self.term
    let calculation = PaletteCalculation.result(for: term).map {
      Row(id: .calculation($0), title: $0, detail: "Copy Result", symbol: "equal")
    }
    let calculationRows = calculation.map { [$0] } ?? []
    if isExplicitCalculation {
      finishSearch(with: calculationRows)
      return
    }
    searching = true
    selection = 0
    // Keep a calculation available while the index works. When refreshing a selected
    // search result, wait for its identity before handling a queued Return.
    rows = preferredChoice == nil || preferredChoice == calculation?.id ? calculationRows : []
    guard let index else { return }
    filtering = Task { [weak self] in
      let worker = Task.detached(priority: .userInitiated) { index.matches(term) }
      let matches = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled, let self, let browser, browser.palette === self else { return }
      var visible = matches.map { match in
        let kind: String
        let symbol: String
        switch match.id {
        case .tab where match.isUnopenedPin:
          kind = "Saved Pin · " + match.location
          symbol = "pin"
        case .tab, .windowTab:
          kind = "Tab · " + match.location
          symbol = "rectangle.on.rectangle"
        case .bookmark:
          kind = "Bookmark"
          symbol = "bookmark"
        }
        let detail = match.url?.host.map { kind + " · " + $0 } ?? kind
        return Row(id: .match(match.id), title: match.title, detail: detail, symbol: symbol)
      }
      let actions = Action.allCases.filter {
        $0.isAvailable(in: browser) && $0.matches(term)
      }.map { action in
        Row(id: .action(action), title: action.rawValue,
            detail: action == .sharePage ? "Choose a macOS sharing destination" : "Action",
            symbol: action == .sharePage ? "square.and.arrow.up" : "bolt")
      }
      visible.append(contentsOf: actions)
      if !term.isEmpty {
        let intent = browser.addressIntent(for: term)
        if let row = addressRow(for: term, intent: intent, engine: browser.sitePreferences.searchEngine) {
          if case .navigate = intent {
            visible.insert(row, at: 0)
          } else {
            visible.append(row)
          }
        }
      }
      finishSearch(with: calculationRows + visible)
    }
  }

  private func addressRow(for term: String, intent: AddressIntent, engine: SearchEngine) -> Row? {
    switch intent {
    case .navigate:
      Row(id: .address(term), title: term, detail: "Go to address", symbol: "arrow.right")
    case .search:
      Row(id: .address(term), title: term, detail: "Search with " + engine.rawValue, symbol: "magnifyingglass")
    case .blocked:
      nil
    }
  }

  private func finishSearch(with visible: [Row]) {
    let restored = preferredChoice.flatMap { choice in visible.firstIndex { $0.id == choice } }
    let canActivate = preferredChoice == nil || restored != nil
    selection = restored ?? 0
    preferredChoice = nil
    rows = visible
    searching = false
    if activateWhenReady {
      activateWhenReady = false
      if canActivate { accept() }
    }
  }

  func move(_ step: Int) {
    guard !rows.isEmpty else { return }
    selection = max(0, min(selection + step, rows.count - 1))
    if NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow {
      let row = rows[selection]
      NSAccessibility.post(
        element: window, notification: .announcementRequested,
        userInfo: [
          .announcement: row.title + ", " + row.detail,
          .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
  }

  func accept() {
    if rows.indices.contains(selection) {
      activate(rows[selection].id)
    } else if searching {
      activateWhenReady = true
    }
  }

  func activate(_ choice: Choice) {
    guard let browser, browser.ready, browser.palette === self, profile == browser.profile.id,
      sourceTab == browser.session.selectedID, sourceURL == browser.status.committedURL,
      isPrivate == browser.isPrivateSelection, rows.contains(where: { $0.id == choice })
    else { return }
    browser.dismissPalette(restoringFocus: browser.selectedDisplayedView != nil)
    switch choice {
    case .match(.windowTab(let window, let tab)):
      browser.windowRoster?.activateTab(tab, in: window, from: browser)
    case .match(.tab(let id)):
      guard browser.session.tab(id)?.isPrivate == isPrivate else { return }
      browser.selectTab(id, focusPane: true)
    case .match(.bookmark(let url)):
      guard !isPrivate, let page = browser.library.bookmarks.first(where: { $0.url == url }) else {
        return
      }
      browser.openLibraryPage(page)
    case .address(let value):
      browser.addressText = value
      browser.submitAddress()
    case .calculation(let value):
      let board = BrowserController.clipboard
      board.prepareForNewContents(with: isPrivate ? .currentHostOnly : [])
      board.setString(value, forType: .string)
    case .action(.bookmark): browser.bookmarkSelected()
    case .action(.save): browser.saveSelectedForReading()
    case .action(.readingList): browser.showLibrary(.readingList)
    case .action(.websiteData): browser.openDiskCleanup()
    case .action(.tabMemory): browser.openMemoryCleanup()
    case .action(.sharePage): browser.shareSelectedPage()
    case .action(.floatVideo): browser.requestFloatingVideo()
    case .action(.returnVideo): browser.endFloatingVideo(returnToSource: true)
    case .action(.reloadFromOrigin): browser.reloadFromOrigin()
    case .action(.duplicateTab): browser.duplicateTab(sourceTab)
    }
  }
}

struct CommandPaletteView: View {
  @Bindable var palette: CommandPalette
  let dismiss: () -> Void

  var body: some View {
    ZStack(alignment: .top) {
      Color.black.opacity(0.12).onTapGesture(perform: dismiss).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Image(systemName: "magnifyingglass").accessibilityHidden(true)
          OverlayAddressField(
            text: $palette.query, focusRequest: 0, initialSelection: nil,
            label: "Search tabs, bookmarks and actions", identifier: "palette-query"
          ) {
            palette.accept()
          }
          .background {
            AddressSuggestionKeys { key in
              switch key {
              case .next: palette.move(1)
              case .previous: palette.move(-1)
              case .accept: palette.accept()
              case .dismiss: dismiss()
              }
              return true
            }.accessibilityHidden(true)
          }
          Button(action: dismiss) { Image(systemName: "xmark") }
            .keyboardShortcut(.cancelAction).accessibilityLabel("Close Command Palette")
        }
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: 2) {
              ForEach(Array(palette.rows.enumerated()), id: \.element.id) { index, row in
                let isSelected = index == palette.selection
                Button {
                  palette.activate(row.id)
                } label: {
                  HStack {
                    Image(systemName: row.symbol).frame(width: 20)
                    Text(verbatim: row.title).lineLimit(1)
                    Spacer()
                    Text(verbatim: row.detail).lineLimit(1).font(.caption).foregroundStyle(
                      isSelected ? .primary : .secondary)
                  }
                  .padding(5).contentShape(Rectangle())
                  .background(
                    isSelected ? Color.accentColor.opacity(0.2) : .clear,
                    in: .rect(cornerRadius: 5))
                }
                .buttonStyle(.plain).accessibilityAddTraits(
                  isSelected ? .isSelected : []
                )
                .accessibilityIdentifier("palette-result").id(row.id)
              }
              if palette.rows.isEmpty {
                Text(palette.emptyMessage).font(.callout)
                  .foregroundStyle(palette.isExplicitCalculation ? .primary : .secondary)
              }
            }
          }
          .frame(maxHeight: min(300, CGFloat(max(1, palette.rows.count)) * 32))
          .onChange(of: palette.selection) {
            if palette.rows.indices.contains(palette.selection) {
              proxy.scrollTo(palette.rows[palette.selection].id)
            }
          }
        }
      }
      .padding(12).frame(maxWidth: 560).background(.regularMaterial, in: .rect(cornerRadius: 10))
      .shadow(radius: 8).padding().accessibilityElement(children: .contain).accessibilityIdentifier(
        "command-palette")
    }
  }
}
