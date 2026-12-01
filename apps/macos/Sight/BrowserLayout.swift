// SPDX-License-Identifier: MPL-2.0
import Carbon.HIToolbox
import SightCore
import SwiftUI

/// Initial content area for new browser windows and ordinary desktop test fixtures.
enum BrowserWindowSize {
  static let standard = CGSize(width: 1280, height: 840)
}

typealias BrowserLayout = SharedWorkspaceIndex.Layout

extension BrowserLayout {
  var title: String {
    switch self {
    case .horizontal: "Horizontal"
    case .mixed: "Vertical Tabs"
    case .vertical: "Full Vertical"
    }
  }
}

/// Tab positions in the active Space's horizontal strip or visible rail rows.
struct DisplayedTabs: Equatable {
  let order: [UUID]
  let expanded: Set<UUID>

  init(space: BrowserSpace, layout: BrowserLayout, expanded: Set<UUID>) {
    self.expanded = expanded
    if layout == .horizontal {
      order = space.tabs.map(\.id)
      return
    }
    var root: [UUID] = []
    var ordinary: [UUID] = []
    var pinned: [UUID: [UUID]] = [:]
    for tab in space.tabs {
      switch tab.section {
      case .unpinned: ordinary.append(tab.id)
      case .pinned(nil): root.append(tab.id)
      case .pinned(let group?): pinned[group, default: []].append(tab.id)
      }
    }
    let children = Dictionary(grouping: space.groups, by: \.parentID)
    var pending = Array(children[nil, default: []].reversed())
    var grouped: [UUID] = []
    while let group = pending.popLast() {
      guard expanded.contains(group.id) else { continue }
      grouped += pinned[group.id, default: []]
      pending.append(contentsOf: children[group.id, default: []].reversed())
    }
    order = layout == .vertical ? root + ordinary + grouped : root + grouped + ordinary
  }

  subscript(number: Int) -> UUID? {
    if number == 9 { return order.last }
    guard (1...8).contains(number), order.count >= number else { return nil }
    return order[number - 1]
  }

  /// Number-row positions also work on input sources that type symbols without Shift.
  static let numberRow = [
    kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4, kVK_ANSI_5: 5,
    kVK_ANSI_6: 6, kVK_ANSI_7: 7, kVK_ANSI_8: 8, kVK_ANSI_9: 9,
  ]
}

/// Tab close actions use the same displayed order as numbered keyboard navigation.
enum RelatedTabClose: CaseIterable {
  case others, following

  func title(in layout: BrowserLayout) -> String {
    switch self {
    case .others: "Close Other Tabs"
    case .following: layout == .horizontal ? "Close Tabs to the Right" : "Close Tabs Below"
    }
  }
}

struct RelatedTabCloseButtons: View {
  let browser: BrowserController
  let reference: UUID?
  let spaceID: UUID
  let profileID: UUID?
  let expanded: Set<UUID>

  var body: some View {
    if let id = reference ?? browser.session.selectedID {
      ForEach(RelatedTabClose.allCases, id: \.self) { scope in
        Button(scope.title(in: browser.appearance.layout)) {
          guard browser.session.selectedSpaceID == spaceID, browser.profile.id == profileID,
            reference != nil || browser.session.selectedID == id else { return }
          browser.closeRelated(scope, to: id, expanded: expanded)
        }
        .disabled(browser.closeTargets(scope, relativeTo: id, expanded: expanded).isEmpty)
      }
    }
  }
}

/// App-wide chrome preferences. Workspace exports and private tab state are independent.
@MainActor
@Observable
final class BrowserAppearance {
  private let defaults: UserDefaults
  var didChange: (() -> Void)?
  var settings: SharedWorkspaceIndex.Appearance {
    didSet {
      guard oldValue != settings else { return }
      defaults.set(settings.layout.rawValue, forKey: "browser-layout")
      defaults.set(settings.showsBookmarks, forKey: "shows-bookmark-bar")
      defaults.set(settings.autoHidesRail, forKey: "auto-hide-tab-rail")
      defaults.set(settings.expandsBookmarks, forKey: "expand-rail-bookmarks")
      didChange?()
    }
  }

  var zenMode: Bool { settings.layout == .vertical && settings.autoHidesRail }

  var layout: BrowserLayout {
    get { settings.layout }
    set { settings.layout = newValue }
  }
  var showsBookmarks: Bool {
    get { settings.showsBookmarks }
    set { settings.showsBookmarks = newValue }
  }
  var autoHidesRail: Bool {
    get { settings.autoHidesRail }
    set { settings.autoHidesRail = newValue }
  }
  var expandsBookmarks: Bool {
    get { settings.expandsBookmarks }
    set { settings.expandsBookmarks = newValue }
  }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    settings = .init(
      layout: defaults.string(forKey: "browser-layout").flatMap(BrowserLayout.init) ?? .mixed,
      showsBookmarks: defaults.object(forKey: "shows-bookmark-bar") as? Bool ?? true,
      expandsBookmarks: defaults.object(forKey: "expand-rail-bookmarks") as? Bool ?? true,
      autoHidesRail: defaults.bool(forKey: "auto-hide-tab-rail")
    )
  }
}

struct BrowserAppearanceSettings: View {
  @Bindable var appearance: BrowserAppearance
  let browser: BrowserController

  var body: some View {
    Form {
      Picker("Search engine for " + browser.profile.name, selection: Binding(
        get: { browser.sitePreferences.searchEngine }, set: browser.setSearchEngine
      )) {
        ForEach(SearchEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .accessibilityIdentifier("search-engine")
      Picker("Browser layout", selection: $appearance.layout) {
        ForEach(BrowserLayout.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("layout-picker")
      Toggle("Show bookmarks", isOn: $appearance.showsBookmarks)
      Toggle(appearance.layout == .vertical ? "Zen mode (automatically hide the rail)" : "Automatically hide the tab rail", isOn: $appearance.autoHidesRail)
        .disabled(appearance.layout == .horizontal)
      Section("Command Palette") {
        let profile = browser.profile.id
        let isPrivate = browser.isPrivateSelection
        if let origin = browser.paletteOrigin {
          Toggle("Let " + origin + " use ⌘K", isOn: Binding(
            get: { browser.paletteExceptions.contains(origin) },
            set: { disabled in
              guard browser.profile.id == profile, browser.isPrivateSelection == isPrivate,
                browser.paletteOrigin == origin else { return }
              browser.setPaletteException(disabled, origin: origin)
            }
          ))
          .accessibilityIdentifier("palette-site-exception")
        }
        ForEach(browser.paletteExceptions.sorted(), id: \.self) { origin in
          HStack {
            Text(verbatim: origin).lineLimit(1)
            Spacer()
            Button("Remove") {
              guard browser.profile.id == profile, browser.isPrivateSelection == isPrivate else { return }
              browser.setPaletteException(false, origin: origin)
            }.accessibilityLabel("Remove shortcut exception for " + origin)
          }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 380)
  }
}

/// Presents the first shelf of saved bookmarks and provides access to the full library.
struct WorkspaceBookmarks: View {
  let browser: BrowserController
  let inRail: Bool
  private let shelfLimit = 40

  var body: some View {
    if inRail {
      DisclosureGroup(
        "Bookmarks",
        isExpanded: Binding(
          get: { browser.appearance.expandsBookmarks },
          set: { browser.appearance.expandsBookmarks = $0 }
        )
      ) { links }
      .accessibilityIdentifier("rail-bookmarks")
    } else {
      HStack(spacing: 6) {
        Button {
          browser.showLibrary(.bookmarks)
        } label: {
          Image(systemName: "book")
        }
        .accessibilityLabel("Open Bookmarks").help("Open Bookmarks")
        .accessibilityIdentifier("open-bookmarks")
        ScrollView(.horizontal) {
          HStack(spacing: 10) { links }
        }
        .scrollIndicators(.hidden)
      }
      .padding(.horizontal, 8).padding(.bottom, 4)
      .accessibilityElement(children: .contain).accessibilityIdentifier("bookmark-bar")
    }
  }

  @ViewBuilder private var links: some View {
    ForEach(browser.library.bookmarks.prefix(shelfLimit)) { entry in
      Button(entry.title ?? entry.url.host ?? entry.url.absoluteString) {
        browser.openLibraryPage(entry)
      }
      .buttonStyle(.plain).lineLimit(1).help(entry.url.absoluteString)
      .accessibilityIdentifier("bookmark-link")
    }
    if browser.library.bookmarks.count > shelfLimit {
      Button("All Bookmarks…") { browser.showLibrary(.bookmarks) }
        .accessibilityIdentifier("bookmark-overflow")
    }
  }
}
