// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The user-owned content of one regular profile. Live tab instances belong to the device session.
public struct SharedProfile: Equatable, Sendable {
  /// Persistent membership and order within a Space, independent of which tab is active.
  public struct Space: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let groups: [PinnedGroup]
    public let pins: [Pin]
  }

  /// Opening a shared pin starts at its saved destination on the receiving device.
  public struct Pin: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let home: URL
    public let savedTitle: String?
    public let groupID: UUID?
    /// Explicit pin label, shared independently of the page open on each device.
    public internal(set) var customName: String? = nil
  }

  /// A nil identity denotes Sight’s built-in Default profile on every device.
  public let id: UUID?
  public let name: String
  public let spaces: [Space]
  public let bookmarks: [BrowsingLibrary.Page]
  public let readingList: [BrowsingLibrary.Page]

  /// Projects only explicitly saved records. A pin's current URL and title are never consulted.
  public init(id: UUID?, name: String, session: BrowserSession, library: BrowsingLibrary) {
    self.id = id
    self.name = name
    spaces = session.sharedSpaces
    bookmarks = library.bookmarks
    readingList = library.readingList
  }

  /// Adopts a conflict-resolved profile on its owning device. Session and library change together.
  /// Local navigation, private tabs, history and bookmark import ownership stay device-local.
  public func apply(
    to profileID: UUID?, session: inout BrowserSession, library: inout BrowsingLibrary
  ) throws {
    try validate()
    guard id == profileID else { throw SessionStoreError.corruptSnapshot }
    session.applySharedSpaces(spaces)
    library.applySharedPages(bookmarks: bookmarks, readingList: readingList)
  }

  private struct File: Codable {
    let version: Int
    let id: UUID?
    let name: String
    let spaces: [Space]
    let bookmarks: [BrowsingLibrary.Page]
    let readingList: [BrowsingLibrary.Page]
  }

  /// Writes a versioned, deterministic JSON document for a folder provider.
  public func encode() throws -> Data {
    try validate()
    return try SharedFolderFile.encode(
      File(
        version: 1, id: id, name: name, spaces: spaces, bookmarks: bookmarks,
        readingList: readingList))
  }

  /// Reads and validates a shared document before the platform host uses any record.
  public static func decode(_ data: Data) throws -> Self {
    let file = try SharedFolderFile.decode(File.self, from: data)
    return try Self(
      id: file.id, name: file.name, spaces: file.spaces,
      bookmarks: file.bookmarks, readingList: file.readingList)
  }

  init(
    id: UUID?, name: String, spaces: [Space], bookmarks: [BrowsingLibrary.Page],
    readingList: [BrowsingLibrary.Page]
  ) throws {
    self.id = id
    self.name = name
    self.spaces = spaces
    self.bookmarks = bookmarks
    self.readingList = readingList
    try validate()
  }

  func validate() throws {
    guard BrowserSession.cleanName(name) == name, !spaces.isEmpty,
      Set(spaces.map(\.id)).count == spaces.count, BrowsingLibrary.valid(bookmarks),
      BrowsingLibrary.valid(readingList)
    else { throw SessionStoreError.corruptSnapshot }

    var pinIDs: Set<UUID> = []
    var groupIDs: Set<UUID> = []
    for space in spaces {
      guard BrowserSession.cleanName(space.name) == space.name else {
        throw SessionStoreError.corruptSnapshot
      }
      let groups = try PinnedGroup.validate(space.groups)
      guard groupIDs.isDisjoint(with: groups) else { throw SessionStoreError.corruptSnapshot }
      groupIDs.formUnion(groups)
      for pin in space.pins {
        guard pinIDs.insert(pin.id).inserted, AddressIntent.allowsNavigation(to: pin.home),
          pin.customName == pin.customName.flatMap(BrowserSession.cleanName),
          pin.groupID.map(groups.contains) ?? true
        else { throw SessionStoreError.corruptSnapshot }
      }
    }
  }
}

/// The ordered Spaces, groups and saved pins shared by windows of a regular profile.
public struct SpaceCatalog: Equatable, Sendable {
  private let spaces: [SharedProfile.Space]

  /// Captures saved definitions independently of tab navigation and window selection.
  public init(_ session: BrowserSession) {
    spaces = session.sharedSpaces
  }

  /// Reconciles saved definitions while retaining this window's local tab instances.
  public func apply(to session: inout BrowserSession) {
    session.applySharedSpaces(spaces)
  }
}

extension BrowserSession {
  var sharedSpaces: [SharedProfile.Space] {
    spaces.map { space in
      let pins = space.tabs.compactMap { tab -> SharedProfile.Pin? in
        guard tab.isRestorable, let pin = tab.pin else { return nil }
        return SharedProfile.Pin(
          id: pin.sharedID ?? tab.id, home: pin.home, savedTitle: pin.savedTitle,
          groupID: pin.groupID, customName: tab.customName)
      }
      return SharedProfile.Space(id: space.id, name: space.name, groups: space.groups, pins: pins)
    }
  }

  /// Builds the receiving device's view of the resolved catalog before committing any changes.
  func projecting(_ incoming: [SharedProfile.Space], closedIDs: [UUID]) -> (
    spaces: [BrowserSpace], active: UUID
  ) {
    let tabs = spaces.flatMap(\.tabs)
    let oldPins = Dictionary(
      uniqueKeysWithValues: tabs.compactMap { tab in
        tab.pin.map { ($0.sharedID ?? tab.id, tab) }
      })
    let reserved = Set(tabs.map(\.id) + closedIDs)
    var result = incoming.map { shared in
      BrowserSpace(
        id: shared.id, name: shared.name,
        tabs: shared.pins.map { pin in
          // A shared file can name an ID already used by a private, ordinary or recently closed tab.
          var tab =
            oldPins[pin.id]
            ?? BrowserTab(
              id: reserved.contains(pin.id) ? UUID() : pin.id, isPrivate: false, isUnopenedPin: true
            )
          if tab.isUnopenedPin {
            tab.url = pin.home
            tab.title = pin.savedTitle
          }
          tab.customName = pin.customName
          tab.pin = BrowserPin(
            sharedID: tab.id == pin.id ? nil : pin.id, home: pin.home, savedTitle: pin.savedTitle,
            groupID: pin.groupID)
          return tab
        }, groups: shared.groups)
    }
    let pinIDs = Set(result.flatMap(\.tabs).map(\.id))
    let destinations = Dictionary(uniqueKeysWithValues: result.indices.map { (result[$0].id, $0) })
    // Replace pin slots in their shared order while keeping unrelated local tab positions.
    for space in spaces {
      guard let destination = destinations[space.id] else { continue }
      var orderedPins = result[destination].tabs.makeIterator()
      result[destination].tabs = space.tabs.compactMap { tab in
        if pinIDs.contains(tab.id) || tab.isUnopenedPin { return orderedPins.next() }
        var local = tab
        local.pin = nil
        return local
      }
      result[destination].tabs.append(contentsOf: orderedPins)
    }
    for space in spaces where destinations[space.id] == nil {
      for var tab in space.tabs where !pinIDs.contains(tab.id) && !tab.isUnopenedPin {
        tab.pin = nil
        result[0].tabs.append(tab)
      }
    }
    let tabLocations = Dictionary(
      uniqueKeysWithValues: result.indices.flatMap { index in
        result[index].tabs.map { ($0.id, index) }
      })
    for space in spaces {
      for split in space.splits {
        // Keep the panes that still live together, including the original widths.
        let bySpace = Dictionary(grouping: split.tabs.indices, by: { tabLocations[split.tabs[$0]] })
        for (destination, indices) in bySpace {
          guard let destination, indices.count >= 2 else { continue }
          result[destination].splits.append(
            indices.count == split.tabs.count
              ? split
              : BrowserSplit(
                tabs: indices.map { split.tabs[$0] }, sizes: indices.map { split.sizes[$0] }))
        }
      }
      if let id = space.selectedID, let destination = tabLocations[id],
        space.id == result[destination].id
      {
        result[destination].selectedID = id
      }
    }
    let currentID = selectedID
    var activeSpace = selectedSpaceID
    if let currentID, let destination = tabLocations[currentID] {
      result[destination].selectedID = currentID
      activeSpace = result[destination].id
    } else if destinations[selectedSpaceID] == nil {
      activeSpace = result[0].id
    }
    for index in result.indices where result[index].selectedID == nil {
      result[index].selectedID = result[index].tabs.first { !$0.isUnopenedPin }?.id
    }
    return (result, activeSpace)
  }
}
