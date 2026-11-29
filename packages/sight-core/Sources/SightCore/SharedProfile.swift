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
    spaces = session.spaces.map { space in
      let pins = space.tabs.compactMap { tab -> Pin? in
        guard tab.isRestorable, let pin = tab.pin else { return nil }
        return Pin(id: tab.id, home: pin.home, savedTitle: pin.savedTitle, groupID: pin.groupID)
      }
      return Space(id: space.id, name: space.name, groups: space.groups, pins: pins)
    }
    bookmarks = library.bookmarks
    readingList = library.readingList
  }

  private struct Header: Decodable { let version: Int }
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
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(
      File(
        version: 1, id: id, name: name, spaces: spaces, bookmarks: bookmarks,
        readingList: readingList))
  }

  /// Reads and validates a shared document before the platform host uses any record.
  public static func decode(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    guard let header = try? decoder.decode(Header.self, from: data) else {
      throw SessionStoreError.corruptSnapshot
    }
    guard header.version == 1 else { throw SessionStoreError.unsupportedVersion(header.version) }
    guard let file = try? decoder.decode(File.self, from: data) else {
      throw SessionStoreError.corruptSnapshot
    }
    let profile = Self(file: file)
    try profile.validate()
    return profile
  }

  private init(file: File) {
    id = file.id
    name = file.name
    spaces = file.spaces
    bookmarks = file.bookmarks
    readingList = file.readingList
  }

  private func validate() throws {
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
          pin.groupID.map(groups.contains) ?? true
        else { throw SessionStoreError.corruptSnapshot }
      }
    }
  }
}
