// SPDX-License-Identifier: MPL-2.0
import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// Saved content and sibling order have independent revisions. A move between Spaces is one
/// pin/group membership change and can never duplicate the item across two parents.
enum ProfileRecord {
  enum Key: Codable, Hashable, Sendable {
    case name
    case space(UUID)
    case group(UUID)
    case pin(UUID)
    case bookmark(String)
    case reading(String)
    case spaces
    case groups(UUID)
    case pins(UUID)
    case bookmarks
    case readingList

    var sortKey: String {
      switch self {
      case .name: "name"
      case .space(let id): "space/" + id.uuidString
      case .group(let id): "group/" + id.uuidString
      case .pin(let id): "pin/" + id.uuidString
      case .bookmark(let id): "bookmark/" + id
      case .reading(let id): "reading/" + id
      case .spaces: "order/spaces"
      case .groups(let id): "order/groups/" + id.uuidString
      case .pins(let id): "order/pins/" + id.uuidString
      case .bookmarks: "order/bookmarks"
      case .readingList: "order/reading"
      }
    }

    /// A joining legacy device keeps its own relative order for genuinely new items.
    func appendingNewMembers(from local: Value, to existing: Value, added: Set<Key>) -> Value? {
      func appended<ID: Hashable>(_ prior: [ID], _ incoming: [ID], _ key: (ID) -> Key) -> [ID]? {
        let known = Set(prior)
        let tail = incoming.filter { !known.contains($0) && added.contains(key($0)) }
        return tail.isEmpty ? nil : prior + tail
      }
      switch (self, existing, local) {
      case (.spaces, .ids(let prior), .ids(let incoming)):
        return appended(prior, incoming, Key.space).map(Value.ids)
      case (.groups, .ids(let prior), .ids(let incoming)):
        return appended(prior, incoming, Key.group).map(Value.ids)
      case (.pins, .ids(let prior), .ids(let incoming)):
        return appended(prior, incoming, Key.pin).map(Value.ids)
      case (.bookmarks, .pageIDs(let prior), .pageIDs(let incoming)):
        return appended(prior, incoming, Key.bookmark).map(Value.pageIDs)
      case (.readingList, .pageIDs(let prior), .pageIDs(let incoming)):
        return appended(prior, incoming, Key.reading).map(Value.pageIDs)
      default: return nil
      }
    }

    func accepts(_ value: Value?) -> Bool {
      switch self {
      case .bookmark(let id), .reading(let id):
        guard ProfileRecord.isPageID(id) else { return false }
      default: break
      }
      guard let value else { return self != .name }
      switch (self, value) {
      case (.name, .name(let name)), (.space, .name(let name)):
        return BrowserSession.cleanName(name) == name
      case (.group(let id), .group(_, let group)):
        return group.id == id && BrowserSession.cleanName(group.name) == group.name
          && group.parentID != id
      case (.pin(let id), .pin(_, let pin)):
        return pin.id == id && AddressIntent.allowsNavigation(to: pin.home)
          && pin.customName == pin.customName.flatMap(BrowserSession.cleanName)
      case (.bookmark(let id), .page(let page)), (.reading(let id), .page(let page)):
        return AddressIntent.allowsNavigation(to: page.url) && ProfileRecord.pageID(page.url) == id
      case (.spaces, .ids(let ids)), (.groups, .ids(let ids)), (.pins, .ids(let ids)):
        return Set(ids).count == ids.count
      case (.bookmarks, .pageIDs(let ids)), (.readingList, .pageIDs(let ids)):
        return Set(ids).count == ids.count && ids.allSatisfy(ProfileRecord.isPageID)
      default: return false
      }
    }
  }

  enum Value: Codable, Equatable, Sendable {
    case name(String)
    case group(space: UUID, PinnedGroup)
    case pin(space: UUID, SharedProfile.Pin)
    case page(BrowsingLibrary.Page)
    case ids([UUID])
    case pageIDs([String])
  }

  // Keep bookmark addresses out of tombstones and list-order records after deletion.
  private static func pageID(_ url: URL) -> String {
    Data(SHA256.hash(data: Data(url.absoluteString.utf8))).base64EncodedString()
  }

  private static func isPageID(_ id: String) -> Bool {
    guard id.utf8.count == 44, let bytes = Data(base64Encoded: id) else { return false }
    return bytes.count == 32 && bytes.base64EncodedString() == id
  }

  static func values(of profile: SharedProfile) -> [Key: Value] {
    var records: [Key: Value] = [
      .name: .name(profile.name), .spaces: .ids(profile.spaces.map(\.id)),
    ]
    for space in profile.spaces {
      records[.space(space.id)] = .name(space.name)
      records[.pins(space.id)] = .ids(space.pins.map(\.id))
      records[.groups(space.id)] = .ids(space.groups.map(\.id))
      for group in space.groups { records[.group(group.id)] = .group(space: space.id, group) }
      for pin in space.pins { records[.pin(pin.id)] = .pin(space: space.id, pin) }
    }
    func addPages(_ pages: [BrowsingLibrary.Page], key: (String) -> Key, order: Key) {
      records[order] = .pageIDs(
        pages.map { page in
          let id = pageID(page.url)
          records[key(id)] = .page(page)
          return id
        })
    }
    addPages(profile.bookmarks, key: Key.bookmark, order: .bookmarks)
    addPages(profile.readingList, key: Key.reading, order: .readingList)
    return records
  }

  static func profile(id: UUID?, values: [Key: Value]) throws -> SharedProfile {
    guard case .name(let name) = values[.name] else { throw SessionStoreError.corruptSnapshot }
    var spaces: [UUID: String] = [:]
    var groups: [UUID: [UUID: PinnedGroup]] = [:]
    var pins: [UUID: [UUID: SharedProfile.Pin]] = [:]
    var bookmarks: [String: BrowsingLibrary.Page] = [:]
    var reading: [String: BrowsingLibrary.Page] = [:]
    for (key, value) in values {
      if case .space(let space) = key, case .name(let name) = value { spaces[space] = name }
    }
    // Two Macs can each delete the other's last Space. Keep the browser usable in that case.
    if spaces.isEmpty {
      let fallback = BrowserSession().selectedSpace
      spaces[fallback.id] = fallback.name
    }
    func order(_ key: Key) -> [UUID] {
      if case .ids(let ids) = values[key] { return ids }
      return []
    }
    let ids = ordered(keys: spaces.keys, preferred: order(.spaces))
    let fallback = ids[0]
    for (key, value) in values {
      switch (key, value) {
      case (.group(let id), .group(let space, let group)):
        groups[spaces[space] == nil ? fallback : space, default: [:]][id] = group
      case (.pin(let id), .pin(let space, let pin)):
        pins[spaces[space] == nil ? fallback : space, default: [:]][id] = pin
      case (.bookmark(let id), .page(let page)): bookmarks[id] = page
      case (.reading(let id), .page(let page)): reading[id] = page
      default: break
      }
    }
    let sharedSpaces = ids.map { space in
      let folders = repaired(groups[space] ?? [:])
      let saved = pins[space] ?? [:]
      let orderedPins = ordered(keys: saved.keys, preferred: order(.pins(space))).map { id in
        let pin = saved[id]!
        return SharedProfile.Pin(
          id: id, home: pin.home, savedTitle: pin.savedTitle,
          groupID: pin.groupID.flatMap { folders[$0]?.id }, customName: pin.customName)
      }
      return SharedProfile.Space(
        id: space, name: spaces[space]!,
        groups: ordered(keys: folders.keys, preferred: order(.groups(space))).map { folders[$0]! },
        pins: orderedPins)
    }
    func pages(_ saved: [String: BrowsingLibrary.Page], order: Key) -> [BrowsingLibrary.Page] {
      let preferred: [String]
      if case .pageIDs(let ids) = values[order] { preferred = ids } else { preferred = [] }
      return ordered(keys: saved.keys, preferred: preferred).map { saved[$0]! }
    }
    return try SharedProfile(
      id: id, name: name, spaces: sharedSpaces,
      bookmarks: pages(bookmarks, order: .bookmarks),
      readingList: pages(reading, order: .readingList))
  }

  private static func ordered<ID: Comparable & Hashable>(
    keys: some Collection<ID>, preferred: [ID]
  ) -> [ID] {
    var remaining = Set(keys)
    return preferred.filter { remaining.remove($0) != nil } + remaining.sorted()
  }

  // Concurrent valid parent moves can form a cycle. Root its smallest ID on every device.
  private static func repaired(_ source: [UUID: PinnedGroup]) -> [UUID: PinnedGroup] {
    var groups = source
    var finished: Set<UUID> = []
    for start in source.keys where !finished.contains(start) {
      var path: [UUID] = []
      var positions: [UUID: Int] = [:]
      var cursor: UUID? = start
      while let id = cursor, !finished.contains(id) {
        if let index = positions[id], let root = path[index...].min() {
          groups[root]?.parentID = nil
          break
        }
        positions[id] = path.count
        path.append(id)
        cursor = groups[id]?.parentID
        if let parent = cursor, groups[parent] == nil {
          groups[id]?.parentID = nil
          break
        }
      }
      finished.formUnion(path)
    }
    return groups
  }
}
