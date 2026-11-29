// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Merge history for browser-wide appearance and the order of known profile identities.
/// Each preference has an independent logical revision. Order never authorizes importing
/// a profile or deleting its local data.
public struct WorkspaceIndexJournal: Equatable, Sendable {
  private struct Field<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let value: Value
    let counter: UInt64
    let writer: UUID

    func newest(_ other: Self) throws -> Self {
      if counter != other.counter { return counter > other.counter ? self : other }
      if writer != other.writer {
        return writer.uuidString > other.writer.uuidString ? self : other
      }
      if value == other.value { return self }
      // A provider conflict copy can fork the same writer at the same revision.
      return try SharedFolderFile.encode(value).lexicographicallyPrecedes(
        SharedFolderFile.encode(other.value)) ? other : self
    }
  }

  private struct File: Codable, Equatable, Sendable {
    var version = 1
    var layout: Field<SharedWorkspaceIndex.Layout>
    var bookmarks: Field<Bool>
    var expanded: Field<Bool>
    var autoHide: Field<Bool>
    var order: Field<[UUID?]>
    var members: [UUID]
  }

  private var file: File

  /// Seeds an empty workspace from the first device's existing portable values.
  public init(_ initial: SharedWorkspaceIndex, writer: UUID) {
    let style = initial.appearance
    file = File(
      layout: Field(value: style.layout, counter: 1, writer: writer),
      bookmarks: Field(value: style.showsBookmarks, counter: 1, writer: writer),
      expanded: Field(value: style.expandsBookmarks, counter: 1, writer: writer),
      autoHide: Field(value: style.autoHidesRail, counter: 1, writer: writer),
      order: Field(value: initial.profileOrder, counter: 1, writer: writer),
      members: Self.sortedMembers(initial.profileOrder.compactMap { $0 }))
  }

  private init(file: File) { self.file = file }

  private static func sortedMembers(_ ids: [UUID]) -> [UUID] {
    Set(ids).sorted { $0.uuidString < $1.uuidString }
  }

  private var latest: UInt64 {
    max(
      file.layout.counter, file.bookmarks.counter, file.expanded.counter, file.autoHide.counter,
      file.order.counter)
  }

  /// Projects the winning order followed by concurrent additions, with deterministic ties.
  public func resolved() throws -> SharedWorkspaceIndex {
    let ordered = Set(file.order.value)
    return try SharedWorkspaceIndex(
      profileOrder: file.order.value + file.members.filter { !ordered.contains($0) },
      appearance: .init(
        layout: file.layout.value, showsBookmarks: file.bookmarks.value,
        expandsBookmarks: file.expanded.value, autoHidesRail: file.autoHide.value))
  }

  /// Retains existing local identities on first joining a populated folder. The established
  /// workspace supplies the preferences and relative order of profiles that are already shared.
  public mutating func includeLocalProfiles(_ local: SharedWorkspaceIndex, writer: UUID) throws {
    let current = try resolved()
    let known = Set(current.profileOrder)
    let additions = local.profileOrder.filter { !known.contains($0) }
    guard !additions.isEmpty else { return }
    let combined = try SharedWorkspaceIndex(
      profileOrder: current.profileOrder + additions, appearance: current.appearance)
    try record(combined, since: current, writer: writer)
  }

  /// Records changes from the device's last observed values, including edits made offline.
  /// A profile first discovered through its journal keeps its position in the shared order.
  public mutating func record(
    _ edited: SharedWorkspaceIndex, since previous: SharedWorkspaceIndex, writer: UUID
  ) throws {
    let before = try resolved()
    guard previous != edited else { return }
    guard latest < UInt64.max - 1 else { throw SessionStoreError.corruptSnapshot }
    let next = latest + 1
    func change<T>(_ field: inout Field<T>, _ old: T, _ new: T) {
      if new != old && new != field.value {
        field = Field(value: new, counter: next, writer: writer)
      }
    }
    change(&file.layout, previous.appearance.layout, edited.appearance.layout)
    change(&file.bookmarks, previous.appearance.showsBookmarks, edited.appearance.showsBookmarks)
    change(&file.expanded, previous.appearance.expandsBookmarks, edited.appearance.expandsBookmarks)
    change(&file.autoHide, previous.appearance.autoHidesRail, edited.appearance.autoHidesRail)

    let previousIDs = Set(previous.profileOrder)
    let editedIDs = Set(edited.profileOrder)
    let known = Set(before.profileOrder)
    let additions = edited.profileOrder.filter { !known.contains($0) }
    let reordered =
      previous.profileOrder.filter(editedIDs.contains)
      != edited.profileOrder.filter(previousIDs.contains)
    if reordered || !additions.isEmpty {
      // Keep places reserved for profiles whose files haven't arrived yet.
      var visible = edited.profileOrder.filter(known.contains).makeIterator()
      let order =
        reordered
        ? before.profileOrder.map { editedIDs.contains($0) ? (visible.next() ?? $0) : $0 }
        : before.profileOrder
      // A local insertion can precede an existing profile. Use its next visible neighbor
      // as an anchor while retaining the shared order of other unchanged profiles.
      var insertBefore: [UUID?: [UUID?]] = [:]
      var pending: [UUID?] = []
      for id in edited.profileOrder {
        if !known.contains(id) {
          pending.append(id)
        } else if !pending.isEmpty {
          insertBefore[id] = pending
          pending = []
        }
      }
      let combined = order.flatMap { (insertBefore[$0] ?? []) + [$0] } + pending
      if combined != before.profileOrder {
        file.order = Field(value: combined, counter: next, writer: writer)
        file.members = Self.sortedMembers(combined.compactMap { $0 })
      }
    }
  }

  /// Merges a peer or conflict copy without depending on its arrival order.
  public mutating func merge(_ peer: Self) throws {
    file = try File(
      layout: file.layout.newest(peer.file.layout),
      bookmarks: file.bookmarks.newest(peer.file.bookmarks),
      expanded: file.expanded.newest(peer.file.expanded),
      autoHide: file.autoHide.newest(peer.file.autoHide),
      order: file.order.newest(peer.file.order),
      members: Self.sortedMembers(file.members + peer.file.members))
  }

  /// Encodes only portable settings, order and writer revisions.
  public func encode() throws -> Data { try SharedFolderFile.encode(file) }

  /// Rejects future versions, invalid ordering, missing members and unusable revision counters.
  public static func decode(_ data: Data) throws -> Self {
    let file = try SharedFolderFile.decode(File.self, from: data)
    let journal = Self(file: file)
    guard file.members == sortedMembers(file.members),
      Set(file.members).isSuperset(of: file.order.value.compactMap { $0 }),
      journal.latest < UInt64.max
    else { throw SessionStoreError.corruptSnapshot }
    _ = try journal.resolved()
    return journal
  }
}
