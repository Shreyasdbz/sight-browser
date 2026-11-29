// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The compact, mergeable state of a single regular profile. Each device publishes its own file.
/// Keep the last applied journal on local disk, including when the shared folder is unavailable.
public struct ProfileJournal: Equatable, Sendable {
  /// The built-in Default profile has a nil identity.
  public let profileID: UUID?
  private var entries: [ProfileRecord.Key: Entry]

  private struct Entry: Codable, Equatable, Sendable {
    let counter: UInt64
    let writer: UUID
    let value: ProfileRecord.Value?  // nil is an explicit deletion

    func wins(over other: Self) throws -> Bool {
      if counter != other.counter { return counter > other.counter }
      if (value == nil) != (other.value == nil) { return value == nil }
      if writer != other.writer { return writer.uuidString > other.writer.uuidString }
      guard value != nil else { return false }
      // A restored device or provider conflict copy can fork one writer at the same revision.
      let mine = try SharedFolderFile.encode(value)
      return try SharedFolderFile.encode(other.value).lexicographicallyPrecedes(mine)
    }
  }

  private struct Row: Codable {
    let key: ProfileRecord.Key
    let entry: Entry
  }

  private struct File: Codable {
    let version: Int
    let profileID: UUID?
    let records: [Row]
  }

  /// Migrates an existing local profile. Already observed peer values and tombstones take
  /// precedence over matching legacy records. Unique local records are retained.
  public init(importing local: SharedProfile, writer: UUID, peers: [Self] = []) throws {
    try local.validate()
    profileID = local.id
    entries = [:]
    for peer in peers { try merge(peer) }
    let localValues = ProfileRecord.values(of: local)
    let additions = Set(localValues.keys).subtracting(entries.keys)
    for key in additions {
      entries[key] = Entry(counter: peers.isEmpty ? 1 : 0, writer: writer, value: localValues[key])
    }
    guard !peers.isEmpty else { return }
    let last = entries.values.map(\.counter).max() ?? 0
    for (key, value) in localValues where !additions.contains(key) {
      guard let existing = entries[key]?.value,
        let order = key.appendingNewMembers(from: value, to: existing, added: additions)
      else { continue }
      guard last < UInt64.max - 1 else { throw SessionStoreError.corruptSnapshot }
      entries[key] = Entry(counter: last + 1, writer: writer, value: order)
    }
  }

  /// Stamps changes against the last resolved local view. Fallback placement of orphans
  /// and cycle repairs do not become new edits when an unrelated bookmark changes.
  /// Pass the last observed device snapshot when an earlier receive might have been interrupted
  /// between the local session and library writes. An unobserved remote item is never a deletion.
  public mutating func record(
    _ edited: SharedProfile, since observed: SharedProfile? = nil,
    writer: UUID
  ) throws {
    guard profileID == edited.id, observed.map({ $0.id == profileID }) ?? true else {
      throw SessionStoreError.corruptSnapshot
    }
    try edited.validate()
    try observed?.validate()
    let before = ProfileRecord.values(of: try resolved())
    let previous = observed.map(ProfileRecord.values) ?? before
    let after = ProfileRecord.values(of: edited)
    var changes = Set(previous.keys).union(after.keys).filter {
      previous[$0] != after[$0] && before[$0] != after[$0]
    }
    // An all-deleted catalog displays a recovery Space. If the user adds another Space
    // while keeping it, its identity must survive the transition back to a nonempty catalog.
    if changes.contains(.spaces) {
      for space in edited.spaces where entries[.space(space.id)]?.value == nil {
        changes.insert(.space(space.id))
      }
    }
    guard !changes.isEmpty else { return }
    let last = entries.values.map(\.counter).max() ?? 0
    guard last < UInt64.max - 1 else { throw SessionStoreError.corruptSnapshot }
    for key in changes {
      entries[key] = Entry(counter: last + 1, writer: writer, value: after[key])
    }
  }

  /// Joins peer records atomically. Replaying a stale or duplicate file is safe.
  public mutating func merge(_ peer: Self) throws {
    guard profileID == peer.profileID else { throw SessionStoreError.corruptSnapshot }
    var result = entries
    for (key, incoming) in peer.entries {
      if let old = result[key], try !incoming.wins(over: old) { continue }
      result[key] = incoming
    }
    entries = result
  }

  /// Materializes only live records. Resolve after merging all available writer files.
  public func resolved() throws -> SharedProfile {
    try ProfileRecord.profile(id: profileID, values: entries.compactMapValues(\.value))
  }

  /// Produces a versioned journal in stable key order. Deleted payloads are omitted.
  public func encode() throws -> Data {
    let rows = entries.map { Row(key: $0.key, entry: $0.value) }
    return try SharedFolderFile.encode(
      File(
        version: 1, profileID: profileID,
        records: rows.sorted { $0.key.sortKey < $1.key.sortKey }))
  }

  /// Validates record types, identities, addresses and scope before a file enters the merge.
  public static func decode(_ bytes: Data, for profileID: UUID?) throws -> Self {
    let file = try SharedFolderFile.decode(File.self, from: bytes)
    guard file.profileID == profileID else { throw SessionStoreError.corruptSnapshot }
    var entries: [ProfileRecord.Key: Entry] = [:]
    for row in file.records {
      guard row.entry.counter < UInt64.max, row.key.accepts(row.entry.value),
        entries.updateValue(row.entry, forKey: row.key) == nil
      else { throw SessionStoreError.corruptSnapshot }
    }
    let journal = Self(profileID: profileID, entries: entries)
    _ = try journal.resolved()
    return journal
  }

  private init(profileID: UUID?, entries: [ProfileRecord.Key: Entry]) {
    self.profileID = profileID
    self.entries = entries
  }
}
