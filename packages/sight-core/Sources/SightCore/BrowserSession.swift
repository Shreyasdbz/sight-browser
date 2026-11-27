// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The portable metadata for a tab; no renderer or site data is stored here.
public struct BrowserTab: Equatable, Identifiable, Sendable {
  public let id: UUID
  public internal(set) var url: URL?
  public internal(set) var title: String?
  public let isPrivate: Bool
}

/// Ordered tabs, one selection, and bounded in-memory close history for a window.
public struct BrowserSession: Equatable, Sendable {
  private struct ClosedTab: Equatable, Sendable {
    let tab: BrowserTab
    let originalIndex: Int
  }

  static let closeLimit = 20
  public private(set) var tabs: [BrowserTab] = []
  public private(set) var selectedID: UUID?
  private var closed: [ClosedTab] = []

  /// Creates an empty session with no selected tab.
  public init() {}

  /// Whether a recently closed tab can be reopened.
  public var canReopen: Bool { !closed.isEmpty }

  /// Opens a tab after the current tabs and selects it.
  @discardableResult
  public mutating func open(url: URL? = nil, isPrivate: Bool = false) -> UUID {
    let tab = BrowserTab(id: UUID(), url: url, title: nil, isPrivate: isPrivate)
    tabs.append(tab)
    selectedID = tab.id
    return tab.id
  }

  /// Selects an existing tab; unknown identities are ignored.
  public mutating func select(_ id: UUID) {
    guard tabs.contains(where: { $0.id == id }) else { return }
    selectedID = id
  }

  /// Updates metadata after a committed navigation; unknown identities are ignored.
  public mutating func update(_ id: UUID, url: URL?, title: String?) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    tabs[index].url = url
    tabs[index].title = title
  }

  /// Moves a tab to its final zero-based index, clamped to the available positions.
  public mutating func move(_ id: UUID, to index: Int) {
    guard let source = tabs.firstIndex(where: { $0.id == id }) else { return }
    let tab = tabs.remove(at: source)
    tabs.insert(tab, at: min(max(index, 0), tabs.count))
  }

  /// Closes a tab and, if needed, selects its right neighbor or the preceding tab.
  public mutating func close(_ id: UUID) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    closed.append(ClosedTab(tab: tabs.remove(at: index), originalIndex: index))
    if closed.count > Self.closeLimit { closed.removeFirst() }
    if id == selectedID {
      selectedID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
    }
  }

  /// Reopens the last closed tab at its former index (or the end) and selects it.
  @discardableResult
  public mutating func reopenLast() -> UUID? {
    guard let item = closed.popLast() else { return nil }
    tabs.insert(item.tab, at: min(item.originalIndex, tabs.count))
    selectedID = item.tab.id
    return item.tab.id
  }
}

extension BrowserSession {
  struct Snapshot: Codable {
    struct Tab: Codable {
      let id: UUID
      let url: URL?
      let title: String?

      init(_ tab: BrowserTab) {
        id = tab.id
        url = tab.url
        title = tab.title
      }

      var browserTab: BrowserTab { BrowserTab(id: id, url: url, title: title, isPrivate: false) }
    }

    struct RecentlyClosed: Codable {
      let tab: Tab
      let originalIndex: Int
    }

    let tabs: [Tab]
    let selectedID: UUID?
    let closed: [RecentlyClosed]

    init(_ session: BrowserSession) {
      tabs = session.tabs.filter { !$0.isPrivate }.map(Tab.init)
      selectedID = tabs.first { $0.id == session.selectedID }?.id ?? tabs.first?.id
      closed = session.closed.filter { !$0.tab.isPrivate }.map {
        RecentlyClosed(tab: Tab($0.tab), originalIndex: $0.originalIndex)
      }
    }

    func restore() throws -> BrowserSession {
      let ids = tabs.map(\.id) + closed.map(\.tab.id)
      let selectionIsValid = selectedID.map { id in tabs.contains { $0.id == id } } ?? tabs.isEmpty
      guard Set(ids).count == ids.count, selectionIsValid,
        closed.count <= BrowserSession.closeLimit,
        closed.allSatisfy({ $0.originalIndex >= 0 })
      else {
        throw SessionStoreError.corruptSnapshot
      }
      var session = BrowserSession()
      session.tabs = tabs.map(\.browserTab)
      session.selectedID = selectedID
      session.closed = closed.map {
        ClosedTab(tab: $0.tab.browserTab, originalIndex: $0.originalIndex)
      }
      return session
    }
  }
}
