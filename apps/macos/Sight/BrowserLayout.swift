// SPDX-License-Identifier: MPL-2.0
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
      Picker("Browser layout", selection: $appearance.layout) {
        ForEach(BrowserLayout.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("layout-picker")
      Toggle("Show bookmarks", isOn: $appearance.showsBookmarks)
      Toggle(appearance.layout == .vertical ? "Zen mode (automatically hide the rail)" : "Automatically hide the tab rail", isOn: $appearance.autoHidesRail)
        .disabled(appearance.layout == .horizontal)
      Section("Command Palette") {
        if let origin = browser.paletteOrigin {
          Toggle("Let " + origin + " use ⌘K", isOn: Binding(
            get: { browser.paletteExceptions.contains(origin) },
            set: { browser.paletteShortcuts.setDisabled($0, origin: origin, isPrivate: browser.isPrivateSelection) }
          ))
        }
        ForEach(browser.paletteExceptions.sorted(), id: \.self) { origin in
          HStack {
            Text(verbatim: origin).lineLimit(1)
            Spacer()
            Button("Remove") {
              browser.paletteShortcuts.setDisabled(false, origin: origin, isPrivate: browser.isPrivateSelection)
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
