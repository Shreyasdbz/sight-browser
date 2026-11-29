// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The portable metadata for a tab; no renderer or site data is stored here.
public struct BrowserTab: Equatable, Identifiable, Sendable {
  /// Identifies the row list a tab belongs to within its Space.
  public enum Section: Equatable, Sendable {
    case unpinned
    case pinned(groupID: UUID?)
  }

  public let id: UUID
  public internal(set) var url: URL?
  public internal(set) var title: String?
  /// A user-chosen label that survives page navigation.
  public internal(set) var customName: String?
  /// The tab label before the interface applies its URL or empty-tab fallback.
  public var displayTitle: String? { customName ?? title }
  public let isPrivate: Bool
  /// The file and its display name belong only to this running session.
  public internal(set) var isLocalDocument = false

  /// Whether a tab may enter a regular session snapshot or recently closed list.
  public var isRestorable: Bool { !isPrivate && !isLocalDocument }
  /// Whether the tab has a web destination that can be opened in a fresh tab.
  public var canDuplicate: Bool {
    !isLocalDocument && url.map(AddressIntent.allowsNavigation(to:)) == true
  }
  /// An open regular web tab can be selected from another window's command palette.
  public var isSearchableFromAnotherWindow: Bool { canDuplicate && !isPrivate && !isUnopenedPin }
  /// An ordinary web tab or blank tab may move between windows of the same regular profile.
  public var canMoveToAnotherWindow: Bool {
    isRestorable && pin == nil && (url.map(AddressIntent.allowsNavigation(to:)) ?? true)
  }
  public internal(set) var pin: BrowserPin?
  /// True until this device first opens a pin received from another device.
  public internal(set) var isUnopenedPin = false

  /// A folder's pins are ordered separately from root pins and unpinned tabs.
  public var section: Section {
    if let pin { return .pinned(groupID: pin.groupID) }
    return .unpinned
  }
}

/// A durable destination, independent of the tab's current page.
public struct BrowserPin: Equatable, Sendable {
  /// Present when this device uses a different local tab ID for the shared pin.
  var sharedID: UUID? = nil
  public internal(set) var home: URL
  /// The title captured when pinned. Older pins can use the home destination as their label.
  public internal(set) var savedTitle: String?
  public internal(set) var groupID: UUID?
}

/// An ordered folder for pins and child folders in the same Space.
public struct PinnedGroup: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public internal(set) var name: String
  public internal(set) var parentID: UUID?
}

extension PinnedGroup {
  static func validate(_ groups: [Self]) throws -> Set<UUID> {
    let groupIDs = Set(groups.map(\.id))
    guard groupIDs.count == groups.count else { throw SessionStoreError.corruptSnapshot }
    var parents: [UUID: UUID] = [:]
    for group in groups {
      guard BrowserSession.cleanName(group.name) == group.name else {
        throw SessionStoreError.corruptSnapshot
      }
      if let parent = group.parentID {
        guard groupIDs.contains(parent) else { throw SessionStoreError.corruptSnapshot }
        parents[group.id] = parent
      }
    }
    var validated: Set<UUID> = []
    for group in groups {
      var path: Set<UUID> = []
      var cursor: UUID? = group.id
      while let id = cursor, !validated.contains(id) {
        guard path.insert(id).inserted else { throw SessionStoreError.corruptSnapshot }
        cursor = parents[id]
      }
      validated.formUnion(path)
    }
    return groupIDs
  }
}

/// Local organization; Spaces do not isolate browsing data or site permissions.
public struct BrowserSpace: Equatable, Identifiable, Sendable {
  public let id: UUID
  public internal(set) var name: String
  public internal(set) var tabs: [BrowserTab] = []
  public internal(set) var groups: [PinnedGroup] = []
  /// Independent groups of two to four tabs in this Space. A tab belongs to at most one split.
  public internal(set) var splits: [BrowserSplit] = []
  public internal(set) var selectedID: UUID?
}

/// A sidebar row identified independently of its displayed position.
public enum WorkspaceRow: Codable, Equatable, Sendable {
  case tab(UUID)
  case group(UUID)
}

/// Ordered Spaces with independent tab selection and bounded close history.
public struct BrowserSession: Equatable, Sendable {
  private struct ClosedTab: Equatable, Sendable {
    let tab: BrowserTab
    let originalIndex: Int
    let spaceID: UUID
  }

  static let closeLimit = 20
  private static let defaultSpace = BrowserSpace(
    id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)), name: "Personal")
  public private(set) var spaces = [BrowserSession.defaultSpace]
  public private(set) var selectedSpaceID = BrowserSession.defaultSpace.id
  private var closed: [ClosedTab] = []

  /// Creates an empty default Space with no selected tab.
  public init() {}

  private var active: Int { spaces.firstIndex { $0.id == selectedSpaceID }! }

  /// The Space visible in the window.
  public var selectedSpace: BrowserSpace { spaces[active] }

  /// Tabs in the selected Space, in their stored order.
  public var tabs: [BrowserTab] { selectedSpace.tabs }

  /// The selected tab in the selected Space, if any.
  public var selectedID: UUID? { selectedSpace.selectedID }

  /// The visible split, if any. Its selected member has focus.
  public var activeSplit: BrowserSplit? {
    guard let selectedID else { return nil }
    return selectedSpace.splits.first { $0.contains(selectedID) }
  }

  /// Eligible companions for the selection, in the Space's tab order. Enumerating takes linear time.
  public var splitCandidates: [BrowserTab] {
    let space = selectedSpace
    guard let selected = space.tabs.first(where: { $0.id == space.selectedID }) else { return [] }
    var occupied: Set<UUID> = [selected.id]
    for split in space.splits {
      if split.contains(selected.id), split.tabs.count == BrowserSplit.maximumCount { return [] }
      occupied.formUnion(split.tabs)
    }
    return space.tabs.filter { $0.isPrivate == selected.isPrivate && !occupied.contains($0.id) }
  }

  /// Returns whether the selection and candidate can form an independent new pair.
  public func canPairSelected(with id: UUID) -> Bool {
    activeSplit == nil && splitCandidates.contains { $0.id == id }
  }

  /// Pairs the selected tab on the left with an unpaired same-mode tab on the right.
  /// Returns true on success and keeps focus on the selected tab.
  @discardableResult
  public mutating func pairSelected(with id: UUID) -> Bool {
    guard let selectedID, canPairSelected(with: id) else { return false }
    let space = active
    activatePin(id, in: space)
    spaces[space].splits.append(BrowserSplit(left: selectedID, right: id))
    return true
  }

  private var activeSplitIndex: Int? {
    guard let selectedID else { return nil }
    return selectedSpace.splits.firstIndex { $0.contains(selectedID) }
  }

  /// Inserts a free same-mode tab beside a member of the visible split and gives every pane
  /// an equal width. Returns false if either tab is ineligible or four panes are already present.
  @discardableResult
  public mutating func addSplitTab(_ id: UUID, beside anchor: UUID, before: Bool = false) -> Bool {
    let space = active
    guard let split = activeSplitIndex,
      let position = spaces[space].splits[split].tabs.firstIndex(of: anchor),
      splitCandidates.contains(where: { $0.id == id })
    else { return false }
    activatePin(id, in: space)
    spaces[space].splits[split].insert(id, at: before ? position : position + 1)
    return true
  }

  /// Moves a pane and its width to a final zero-based position in the visible split.
  /// Does not reorder workspace tabs or change focus. Returns false for invalid or unchanged moves.
  @discardableResult
  public mutating func moveSplitTab(_ id: UUID, to index: Int) -> Bool {
    let space = active
    guard let split = activeSplitIndex else { return false }
    return spaces[space].splits[split].move(id, to: index)
  }

  /// Returns a pane to an ordinary tab. The remaining panes keep their relative widths within
  /// bounds. Removing the selected pane focuses the next pane, or the preceding pane at the end.
  @discardableResult
  public mutating func removeSplitTab(_ id: UUID) -> Bool {
    let space = active
    guard let split = activeSplitIndex, spaces[space].splits[split].contains(id),
      let partner = detachSplitMember(id, in: space)
    else { return false }
    if selectedID == id { spaces[space].selectedID = partner }
    return true
  }

  /// Separates all members of the visible split while retaining the tabs, their order and focus.
  @discardableResult
  public mutating func separateSelectedSplit() -> Bool {
    let space = active
    guard let split = activeSplitIndex else { return false }
    spaces[space].splits.remove(at: split)
    return true
  }

  /// Sets a visible pair's left width fraction. Returns false for larger groups, invalid input,
  /// an unchanged width or a single-pane selection.
  @discardableResult
  public mutating func resizeSelectedSplit(to fraction: Double) -> Bool {
    guard let split = activeSplit, split.tabs.count == 2 else { return false }
    return resizeSplitDivider(after: split.left, to: fraction)
  }

  /// Sets the left neighbor's share of the whole visible split and adjusts only its right neighbor.
  /// Clamps both to the minimum pane width. Returns false for an invalid divider or unchanged width.
  @discardableResult
  public mutating func resizeSplitDivider(after leftID: UUID, to fraction: Double) -> Bool {
    let space = active
    guard let split = activeSplitIndex else { return false }
    return spaces[space].splits[split].resize(after: leftID, to: fraction)
  }

  /// Whether a recently closed tab can be reopened.
  public var canReopen: Bool { !closed.isEmpty }

  /// Returns a tab even when its Space is not currently selected.
  public func tab(_ id: UUID) -> BrowserTab? {
    guard let location = locate(id) else { return nil }
    return spaces[location.space].tabs[location.tab]
  }

  /// Appends a named Space without selecting it; blank names are ignored.
  @discardableResult
  public mutating func createSpace(_ name: String) -> UUID? {
    guard let name = Self.cleanName(name) else { return nil }
    let space = BrowserSpace(id: UUID(), name: name)
    spaces.append(space)
    return space.id
  }

  /// Selects a Space without changing its selected tab.
  public mutating func selectSpace(_ id: UUID) {
    if spaces.contains(where: { $0.id == id }) { selectedSpaceID = id }
  }

  /// Renames an existing Space; blank names are ignored.
  public mutating func renameSpace(_ id: UUID, to name: String) {
    guard let name = Self.cleanName(name), let index = spaces.firstIndex(where: { $0.id == id })
    else { return }
    spaces[index].name = name
  }

  /// Moves a Space to its final zero-based position, clamped to the list.
  public mutating func moveSpace(_ id: UUID, to index: Int) {
    guard let source = spaces.firstIndex(where: { $0.id == id }) else { return }
    let space = spaces.remove(at: source)
    spaces.insert(space, at: Self.insertionIndex(index, count: spaces.count))
  }

  /// Opens a tab after the current tabs and selects it.
  @discardableResult
  public mutating func open(url: URL? = nil, isPrivate: Bool = false) -> UUID {
    appendAndSelect(BrowserTab(id: UUID(), url: url, title: nil, isPrivate: isPrivate))
  }

  /// Selects a new, unpinned copy of a web destination in the source Space and privacy mode.
  /// A copy of a pinned tab starts the ordinary tab list.
  @discardableResult
  public mutating func duplicateTab(_ id: UUID) -> BrowserTab? {
    guard let position = locate(id) else { return nil }
    let source = spaces[position.space].tabs[position.tab]
    guard source.canDuplicate else { return nil }
    let copy = BrowserTab(
      id: UUID(), url: source.url, title: source.title, isPrivate: source.isPrivate)
    let index =
      source.pin == nil
      ? position.tab + 1
      : spaces[position.space].tabs.firstIndex { $0.pin == nil }
        ?? spaces[position.space].tabs.count
    spaces[position.space].tabs.insert(copy, at: index)
    selectedSpaceID = spaces[position.space].id
    spaces[position.space].selectedID = copy.id
    return copy
  }

  /// Opens a transient document tab. The platform host owns the file access grant.
  public mutating func openLocalDocument(
    named name: String, isPrivate: Bool, reusingEmptyTab: Bool = false
  ) -> UUID {
    if reusingEmptyTab, let id = selectedID, let position = locate(id), let tab = tab(id),
      tab.url == nil, tab.title == nil, tab.customName == nil, tab.pin == nil, !tab.isLocalDocument,
      tab.isPrivate == isPrivate
    {
      spaces[position.space].tabs[position.tab].title = name
      spaces[position.space].tabs[position.tab].isLocalDocument = true
      return id
    }
    return appendAndSelect(
      BrowserTab(id: UUID(), url: nil, title: name, isPrivate: isPrivate, isLocalDocument: true))
  }

  /// Releases a document's transient metadata before a user navigates its tab to the web.
  public mutating func leaveLocalDocument(_ id: UUID) {
    guard let location = locate(id), spaces[location.space].tabs[location.tab].isLocalDocument
    else { return }
    spaces[location.space].tabs[location.tab].customName = nil
    spaces[location.space].tabs[location.tab].isLocalDocument = false
    spaces[location.space].tabs[location.tab].title = nil
  }

  private mutating func appendAndSelect(_ tab: BrowserTab) -> UUID {
    let index = active
    spaces[index].tabs.append(tab)
    spaces[index].selectedID = tab.id
    return tab.id
  }

  /// Selects an existing tab; unknown identities are ignored.
  public mutating func select(_ id: UUID) {
    guard let location = locate(id) else { return }
    spaces[location.space].tabs[location.tab].isUnopenedPin = false
    selectedSpaceID = spaces[location.space].id
    spaces[location.space].selectedID = id
  }

  /// Updates metadata after a committed navigation; unknown identities are ignored.
  public mutating func update(_ id: UUID, url: URL?, title: String?) {
    guard let location = locate(id) else { return }
    spaces[location.space].tabs[location.tab].isUnopenedPin = false
    spaces[location.space].tabs[location.tab].url = url
    spaces[location.space].tabs[location.tab].title = title
  }

  /// Moves a tab to its final zero-based index, clamped to the available positions.
  public mutating func move(_ id: UUID, to index: Int) {
    guard let location = locate(id) else { return }
    let tab = spaces[location.space].tabs.remove(at: location.tab)
    let destination = Self.insertionIndex(index, count: spaces[location.space].tabs.count)
    spaces[location.space].tabs.insert(tab, at: destination)
  }

  /// Swaps a tab with its previous or next row in the same section.
  /// Returns false at the edge of the section or for an unknown tab.
  @discardableResult
  public mutating func moveWithinSection(_ id: UUID, towardStart: Bool) -> Bool {
    guard let location = locate(id) else { return false }
    let tabs = spaces[location.space].tabs
    let section = tabs[location.tab].section
    let neighbor =
      towardStart
      ? tabs[..<location.tab].lastIndex { $0.section == section }
      : tabs[(location.tab + 1)...].firstIndex { $0.section == section }
    guard let neighbor else { return false }
    spaces[location.space].tabs.swapAt(location.tab, neighbor)
    return true
  }

  /// Moves a row to a visible sibling’s position in the selected Space. Other
  /// sections retain their slots. Invalid or identical rows leave the session unchanged.
  @discardableResult
  public mutating func reorder(_ source: WorkspaceRow, onto target: WorkspaceRow) -> Bool {
    let index = active
    switch (source, target) {
    case (.tab(let from), .tab(let to)):
      return spaces[index].tabs.moveSibling(from, onto: to, section: \.section)
    case (.group(let from), .group(let to)):
      return spaces[index].groups.moveSibling(from, onto: to, section: \.parentID)
    default:
      return false
    }
  }

  /// Moves a tab to another Space without changing its identity or pin home.
  /// A group link is cleared because groups belong to their original Space.
  public mutating func moveTab(_ id: UUID, toSpace spaceID: UUID) {
    guard let source = locate(id), let destination = spaces.firstIndex(where: { $0.id == spaceID }),
      source.space != destination
    else { return }
    var tab = removeTab(from: source)
    tab.pin?.groupID = nil
    spaces[destination].tabs.append(tab)
    if spaces[destination].selectedID == nil, !tab.isUnopenedPin {
      spaces[destination].selectedID = id
    }
  }

  /// Transfers ownership without adding a recently closed tab. The new-window command may pass
  /// the ID of its initial blank row; existing windows always retain their other tabs.
  mutating func moveTab(
    _ id: UUID, toWindow destination: inout BrowserSession, replacingBlank blank: UUID?
  ) -> Bool {
    guard let source = locate(id), source.space == active,
      spaces[active].tabs[source.tab].canMoveToAnotherWindow,
      destination.tab(id) == nil, !destination.closed.contains(where: { $0.tab.id == id })
    else { return false }
    if let blank {
      guard let row = destination.locate(blank), row.space == destination.active,
        destination.selectedID == blank, let tab = destination.tab(blank),
        tab.canMoveToAnotherWindow,
        tab.url == nil, destination.tabs.filter({ $0.pin == nil }).count == 1
      else { return false }
      _ = destination.removeTab(from: row)
    }
    let moved = removeTab(from: source)
    if tabs.isEmpty { open() }
    let target = destination.active
    let index =
      destination.tabs.firstIndex { $0.id == destination.selectedID }.map { $0 + 1 }
      ?? destination.tabs.count
    destination.spaces[target].tabs.insert(moved, at: index)
    destination.spaces[target].selectedID = id
    return true
  }

  /// Sets the label independently of the page title. A blank name restores the page label.
  public mutating func renameTab(_ id: UUID, to name: String) {
    guard let location = locate(id) else { return }
    spaces[location.space].tabs[location.tab].customName = Self.cleanName(name)
  }

  /// Pins a public tab at its current web URL without changing its identity.
  /// Re-pinning an already pinned tab never rewrites its home.
  public mutating func pinTab(_ id: UUID) {
    guard let location = locate(id) else { return }
    let tab = spaces[location.space].tabs[location.tab]
    guard tab.isRestorable, tab.pin == nil, let url = tab.url,
      AddressIntent.allowsNavigation(to: url)
    else { return }
    let occupied = spaces.contains { space in
      space.tabs.contains { $0.pin?.sharedID == id }
    }
    spaces[location.space].tabs[location.tab].pin = BrowserPin(
      sharedID: occupied ? UUID() : nil, home: url, savedTitle: tab.title, groupID: nil)
  }

  /// Removes pin and group membership while retaining the tab and current page.
  public mutating func unpinTab(_ id: UUID) {
    guard let location = locate(id) else { return }
    spaces[location.space].tabs[location.tab].isUnopenedPin = false
    spaces[location.space].tabs[location.tab].pin = nil
  }

  /// Moves a pinned tab into a group in its Space, or to the pinned root.
  public mutating func groupTab(_ id: UUID, in groupID: UUID?) {
    guard let location = locate(id), hasGroup(groupID, in: location.space) else { return }
    spaces[location.space].tabs[location.tab].pin?.groupID = groupID
  }

  /// Appends a named group to the selected Space under a valid parent or at its root.
  @discardableResult
  public mutating func createGroup(_ name: String, parentID: UUID? = nil) -> UUID? {
    let space = active
    guard let name = Self.cleanName(name), hasGroup(parentID, in: space) else { return nil }
    let group = PinnedGroup(id: UUID(), name: name, parentID: parentID)
    spaces[space].groups.append(group)
    return group.id
  }

  /// Renames a group in the selected Space; blank names are ignored.
  public mutating func renameGroup(_ id: UUID, to name: String) {
    let space = active
    guard let name = Self.cleanName(name),
      let index = spaces[space].groups.firstIndex(where: { $0.id == id })
    else { return }
    spaces[space].groups[index].name = name
  }

  /// Moves a group to another parent in its Space. Cycles and unknown parents are ignored.
  public mutating func reparentGroup(_ id: UUID, under parentID: UUID?) {
    let space = active
    let groups = spaces[space].groups
    guard let index = groups.firstIndex(where: { $0.id == id }), hasGroup(parentID, in: space)
    else { return }
    var ancestor = parentID
    while let current = ancestor {
      guard current != id else { return }
      ancestor = groups.first { $0.id == current }?.parentID
    }
    spaces[space].groups[index].parentID = parentID
  }

  /// Moves a group by a relative number of positions among its siblings.
  public mutating func moveGroup(_ id: UUID, by offset: Int) {
    let space = active
    guard let source = spaces[space].groups.firstIndex(where: { $0.id == id }) else { return }
    let parent = spaces[space].groups[source].parentID
    let siblings = spaces[space].groups.indices.filter {
      spaces[space].groups[$0].parentID == parent
    }
    guard let position = siblings.firstIndex(of: source) else { return }
    let (desired, overflow) = position.addingReportingOverflow(offset)
    let destination = siblings[
      overflow ? siblings.count - 1 : Self.insertionIndex(desired, count: siblings.count - 1)]
    let group = spaces[space].groups.remove(at: source)
    spaces[space].groups.insert(group, at: destination)
  }

  /// Closes an ordinary tab, or resets a pinned tab to its home without removing it.
  /// The selection moves to the closest remaining tab if one exists.
  /// Private tabs are never available through undo.
  public mutating func close(_ id: UUID) {
    guard let location = locate(id) else { return }
    if let home = spaces[location.space].tabs[location.tab].pin?.home {
      let partner = detachSplitMember(id, in: location.space)
      spaces[location.space].tabs[location.tab].url = home
      spaces[location.space].tabs[location.tab].title = nil
      if spaces[location.space].selectedID == id, let partner {
        spaces[location.space].selectedID = partner
      } else if spaces[location.space].selectedID == id, spaces[location.space].tabs.count > 1 {
        let next =
          location.tab + 1 < spaces[location.space].tabs.count ? location.tab + 1 : location.tab - 1
        let nextID = spaces[location.space].tabs[next].id
        activatePin(nextID, in: location.space)
        spaces[location.space].selectedID = nextID
      }
      return
    }
    let tab = removeTab(from: location)
    guard tab.isRestorable else { return }
    closed.append(
      ClosedTab(tab: tab, originalIndex: location.tab, spaceID: spaces[location.space].id))
    if closed.count > Self.closeLimit { closed.removeFirst() }
  }

  /// Reopens the last closed tab in its original Space and selects it.
  @discardableResult
  public mutating func reopenLast() -> UUID? {
    guard let item = closed.popLast() else { return nil }
    selectSpace(item.spaceID)
    let space = active
    spaces[space].tabs.insert(item.tab, at: min(item.originalIndex, spaces[space].tabs.count))
    spaces[space].selectedID = item.tab.id
    return item.tab.id
  }

  /// Clears URLs and titles for an uninstalled extension's profile-bound host.
  @discardableResult
  public mutating func discardUninstalledExtensionPages(host: String) -> Bool {
    let host = host.lowercased()
    return discardExtensionPages { _, url in url.host?.lowercased() == host }
  }

  /// Clears unavailable extension URLs and titles from open and recently closed tabs.
  /// The caller checks availability against the current profile's enabled extensions.
  @discardableResult
  public mutating func discardUnavailableExtensionPages(_ isAvailable: (URL) -> Bool) -> Bool {
    discardExtensionPages { tab, url in tab.isPrivate || !isAvailable(url) }
  }

  /// Preserves open tab slots but excludes profile-bound extension pages from interchange.
  public func portableWorkspace() -> BrowserSession {
    var workspace = self
    workspace.closed.removeAll { Self.isExtensionPage($0.tab.url) }
    workspace.discardExtensionPages { _, _ in true }
    return workspace
  }

  private static func isExtensionPage(_ url: URL?) -> Bool {
    url?.scheme?.lowercased() == "webkit-extension"
  }

  private mutating func discardExtensionPages(
    where shouldDiscard: (BrowserTab, URL) -> Bool
  ) -> Bool {
    func cleared(_ tab: BrowserTab) -> BrowserTab? {
      guard let url = tab.url, Self.isExtensionPage(url),
        shouldDiscard(tab, url)
      else { return nil }
      var tab = tab
      tab.url = nil
      tab.title = nil
      tab.customName = nil
      return tab
    }
    var changed = false
    for space in spaces.indices {
      for index in spaces[space].tabs.indices {
        if let tab = cleared(spaces[space].tabs[index]) {
          spaces[space].tabs[index] = tab
          changed = true
        }
      }
    }
    for index in closed.indices {
      let entry = closed[index]
      if let tab = cleared(entry.tab) {
        closed[index] = ClosedTab(
          tab: tab, originalIndex: entry.originalIndex, spaceID: entry.spaceID)
        changed = true
      }
    }
    return changed
  }

  private typealias Location = (space: Int, tab: Int)

  private func locate(_ id: UUID) -> Location? {
    for (space, entry) in spaces.enumerated() {
      if let tab = entry.tabs.firstIndex(where: { $0.id == id }) { return (space, tab) }
    }
    return nil
  }

  private mutating func removeTab(from location: Location) -> BrowserTab {
    let removed = spaces[location.space].tabs.remove(at: location.tab)
    let partner = detachSplitMember(removed.id, in: location.space)
    if spaces[location.space].selectedID == removed.id {
      let remaining = spaces[location.space].tabs
      spaces[location.space].selectedID =
        partner ?? (remaining.isEmpty ? nil : remaining[min(location.tab, remaining.count - 1)].id)
      if let selected = spaces[location.space].selectedID {
        activatePin(selected, in: location.space)
      }
    }
    return removed
  }

  private mutating func detachSplitMember(_ id: UUID, in space: Int) -> UUID? {
    guard let index = spaces[space].splits.firstIndex(where: { $0.contains(id) }),
      let position = spaces[space].splits[index].tabs.firstIndex(of: id)
    else { return nil }
    let members = spaces[space].splits[index].tabs
    let partner = members[position + 1 < members.count ? position + 1 : position - 1]
    if members.count == 2 {
      spaces[space].splits.remove(at: index)
    } else {
      spaces[space].splits[index].remove(at: position)
    }
    return partner
  }

  private mutating func activatePin(_ id: UUID, in space: Int) {
    if let index = spaces[space].tabs.firstIndex(where: { $0.id == id }) {
      spaces[space].tabs[index].isUnopenedPin = false
    }
  }

  private func hasGroup(_ id: UUID?, in space: Int) -> Bool {
    id.map { id in spaces[space].groups.contains { $0.id == id } } ?? true
  }

  static func cleanName(_ name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func insertionIndex(_ index: Int, count: Int) -> Int {
    min(max(index, 0), count)
  }
}

extension BrowserSession {
  /// Applies a resolved shared catalog without opening a renderer or replacing local navigation.
  /// A removed Space's local pages and close history move to the first surviving Space.
  mutating func applySharedSpaces(_ incoming: [SharedProfile.Space]) {
    let projected = projecting(incoming, closedIDs: closed.map(\.tab.id))
    let retained = Set(projected.spaces.map(\.id))
    closed = closed.map { item in
      retained.contains(item.spaceID)
        ? item
        : ClosedTab(
          tab: item.tab, originalIndex: item.originalIndex, spaceID: projected.spaces[0].id)
    }
    spaces = projected.spaces
    selectedSpaceID = projected.active
  }
}

extension BrowserSession {
  struct Snapshot: Codable {
    struct Tab: Codable {
      let sharedID: UUID?
      let unopened: Bool?
      let metadata: LegacySnapshot.Tab
      let home: URL?
      let savedTitle: String?
      let groupID: UUID?

      init(_ tab: BrowserTab) {
        sharedID = tab.pin?.sharedID
        unopened = tab.isUnopenedPin ? true : nil
        metadata = LegacySnapshot.Tab(tab)
        home = tab.pin?.home
        savedTitle = tab.pin?.savedTitle
        groupID = tab.pin?.groupID
      }

      func restore(groupIDs: Set<UUID>, allowExtensionPages: Bool) throws -> BrowserTab {
        var tab = try metadata.restore(allowExtensionPages: allowExtensionPages)
        if !allowExtensionPages, BrowserSession.isExtensionPage(home) { return tab }
        if unopened == true {
          guard let home, home == tab.url else { throw SessionStoreError.corruptSnapshot }
          tab.isUnopenedPin = true
        }
        if let home {
          guard AddressIntent.allowsNavigation(to: home),
            groupID.map(groupIDs.contains) ?? true
          else { throw SessionStoreError.corruptSnapshot }
          tab.pin = BrowserPin(
            sharedID: sharedID, home: home, savedTitle: savedTitle, groupID: groupID)
        } else if groupID != nil || savedTitle != nil || sharedID != nil {
          throw SessionStoreError.corruptSnapshot
        }
        return tab
      }
    }

    struct Split: Codable {
      // A pair keeps the original v3 representation even in a workspace with a larger group.
      let left: UUID?
      let right: UUID?
      let fraction: Double?
      let tabs: [UUID]?
      let sizes: [Double]?

      init(_ split: BrowserSplit) {
        let pair = split.tabs.count == 2
        left = pair ? split.left : nil
        right = pair ? split.right : nil
        fraction = pair ? split.fraction : nil
        tabs = pair ? nil : split.tabs
        sizes = pair ? nil : split.sizes
      }

      func restore(version: Int) throws -> BrowserSplit {
        if let left, let right, let fraction, fraction.isFinite, tabs == nil, sizes == nil,
          version >= 3
        {
          return BrowserSplit(left: left, right: right, fraction: fraction)
        }
        guard version >= 4, left == nil, right == nil, fraction == nil, let tabs, let sizes,
          (3...BrowserSplit.maximumCount).contains(tabs.count), sizes.count == tabs.count,
          sizes.allSatisfy(\.isFinite)
        else { throw SessionStoreError.corruptSnapshot }
        return BrowserSplit(tabs: tabs, sizes: sizes)
      }
    }

    struct Space: Codable {
      let id: UUID
      let name: String
      let tabs: [Tab]
      let groups: [PinnedGroup]
      let splits: [Split]?
      let selectedID: UUID?

      init(_ space: BrowserSpace) {
        id = space.id
        name = space.name
        tabs = space.tabs.filter(\.isRestorable).map(Tab.init)
        let regularIDs = Set(tabs.map(\.metadata.id))
        let regularSplits = space.splits.compactMap { split -> Split? in
          let kept = split.tabs.indices.filter { regularIDs.contains(split.tabs[$0]) }
          guard kept.count >= 2 else { return nil }
          if kept.count == split.tabs.count { return Split(split) }
          return Split(
            BrowserSplit(tabs: kept.map { split.tabs[$0] }, sizes: kept.map { split.sizes[$0] }))
        }
        splits = regularSplits.isEmpty ? nil : regularSplits
        groups = space.groups
        selectedID =
          tabs.first { $0.metadata.id == space.selectedID }?.metadata.id
          ?? tabs.first { $0.unopened != true }?.metadata.id
      }

      func restore(version: Int, allowExtensionPages: Bool) throws -> BrowserSpace {
        let groupIDs = try PinnedGroup.validate(groups)
        guard BrowserSession.cleanName(name) == name,
          selectedID.map({ id in tabs.contains { $0.metadata.id == id && $0.unopened != true } })
            ?? tabs.allSatisfy({ $0.unopened == true }),
          version >= 5 || tabs.allSatisfy({ $0.unopened == nil && $0.sharedID == nil })
        else { throw SessionStoreError.corruptSnapshot }
        let tabIDs = Set(tabs.filter { $0.unopened != true }.map(\.metadata.id))
        var occupied: Set<UUID> = []
        let restoredSplits = try (splits ?? []).map { record in
          let split = try record.restore(version: version)
          for id in split.tabs {
            guard tabIDs.contains(id), occupied.insert(id).inserted else {
              throw SessionStoreError.corruptSnapshot
            }
          }
          return split
        }
        return BrowserSpace(
          id: id, name: name,
          tabs: try tabs.map {
            try $0.restore(groupIDs: groupIDs, allowExtensionPages: allowExtensionPages)
          },
          groups: groups,
          splits: restoredSplits,
          selectedID: selectedID)
      }
    }

    struct RecentlyClosed: Codable {
      let tab: LegacySnapshot.Tab
      let originalIndex: Int
      let spaceID: UUID
    }

    let spaces: [Space]
    let selectedSpaceID: UUID
    let closed: [RecentlyClosed]

    init(_ session: BrowserSession) {
      spaces = session.spaces.map(Space.init)
      selectedSpaceID = session.selectedSpaceID
      closed = session.closed.filter { !$0.tab.isPrivate }.map {
        RecentlyClosed(
          tab: LegacySnapshot.Tab($0.tab), originalIndex: $0.originalIndex, spaceID: $0.spaceID)
      }
    }

    var version: Int {
      if spaces.contains(where: {
        $0.tabs.contains(where: { $0.unopened == true || $0.sharedID != nil })
      }) {
        return 5
      }
      if spaces.contains(where: { $0.splits?.contains(where: { $0.tabs != nil }) == true }) {
        return 4
      }
      return spaces.contains { $0.splits != nil } ? 3 : 2
    }

    func restore(version: Int, allowExtensionPages: Bool) throws -> BrowserSession {
      let spaceIDs = Set(spaces.map(\.id))
      let tabIDs = spaces.flatMap { $0.tabs.map(\.metadata.id) } + closed.map(\.tab.id)
      let groupIDs = spaces.flatMap { $0.groups.map(\.id) }
      let pinIDs = spaces.flatMap { space in
        space.tabs.compactMap { tab in tab.home == nil ? nil : tab.sharedID ?? tab.metadata.id }
      }
      guard spaceIDs.count == spaces.count, spaceIDs.contains(selectedSpaceID),
        Set(tabIDs).count == tabIDs.count, Set(pinIDs).count == pinIDs.count,
        Set(groupIDs).count == groupIDs.count,
        closed.count <= BrowserSession.closeLimit,
        closed.allSatisfy({ spaceIDs.contains($0.spaceID) && $0.originalIndex >= 0 })
      else { throw SessionStoreError.corruptSnapshot }
      var session = BrowserSession()
      session.spaces = try spaces.map {
        try $0.restore(version: version, allowExtensionPages: allowExtensionPages)
      }
      session.selectedSpaceID = selectedSpaceID
      session.closed = try closed.filter {
        allowExtensionPages || !BrowserSession.isExtensionPage($0.tab.url)
      }.map {
        ClosedTab(
          tab: try $0.tab.restore(allowExtensionPages: allowExtensionPages),
          originalIndex: $0.originalIndex, spaceID: $0.spaceID)
      }
      return session
    }
  }

  struct LegacySnapshot: Codable {
    struct Tab: Codable {
      let id: UUID
      let url: URL?
      let title: String?
      let customName: String?

      init(_ tab: BrowserTab) {
        id = tab.id
        url = tab.url
        title = tab.title
        customName = tab.customName
      }

      func restore(allowExtensionPages: Bool) throws -> BrowserTab {
        if !allowExtensionPages, BrowserSession.isExtensionPage(url) {
          return BrowserTab(id: id, url: nil, title: nil, isPrivate: false)
        }
        if let url, !AddressIntent.allowsNavigation(to: url),
          !(BrowserSession.isExtensionPage(url)
            && url.host?.isEmpty == false && url.user == nil && url.password == nil
            && url.port == nil)
        {
          throw SessionStoreError.corruptSnapshot
        }
        guard customName == customName.flatMap(BrowserSession.cleanName) else {
          throw SessionStoreError.corruptSnapshot
        }
        return BrowserTab(id: id, url: url, title: title, customName: customName, isPrivate: false)
      }
    }

    struct RecentlyClosed: Codable {
      let tab: Tab
      let originalIndex: Int
    }

    let tabs: [Tab]
    let selectedID: UUID?
    let closed: [RecentlyClosed]

    func restore(allowExtensionPages: Bool) throws -> BrowserSession {
      let ids = tabs.map(\.id) + closed.map(\.tab.id)
      let selectionIsValid = selectedID.map { id in tabs.contains { $0.id == id } } ?? tabs.isEmpty
      guard Set(ids).count == ids.count, selectionIsValid,
        closed.count <= BrowserSession.closeLimit,
        closed.allSatisfy({ $0.originalIndex >= 0 })
      else {
        throw SessionStoreError.corruptSnapshot
      }
      var session = BrowserSession()
      session.spaces[0].tabs = try tabs.map {
        try $0.restore(allowExtensionPages: allowExtensionPages)
      }
      session.spaces[0].selectedID = selectedID
      session.closed = try closed.filter {
        allowExtensionPages || !BrowserSession.isExtensionPage($0.tab.url)
      }.map {
        ClosedTab(
          tab: try $0.tab.restore(allowExtensionPages: allowExtensionPages),
          originalIndex: $0.originalIndex, spaceID: Self.defaultID)
      }
      return session
    }

    private static var defaultID: UUID { BrowserSession.defaultSpace.id }
  }
}

extension Array where Element: Identifiable {
  fileprivate mutating func moveSibling<Section: Equatable>(
    _ source: Element.ID, onto target: Element.ID, section: KeyPath<Element, Section>
  ) -> Bool {
    guard source != target, let from = firstIndex(where: { $0.id == source }),
      let to = firstIndex(where: { $0.id == target }),
      self[from][keyPath: section] == self[to][keyPath: section]
    else { return false }
    let membership = self[from][keyPath: section]
    let step = from < to ? 1 : -1
    var slot = from
    for index in stride(from: from + step, through: to, by: step)
    where self[index][keyPath: section] == membership {
      swapAt(slot, index)
      slot = index
    }
    return true
  }
}
