// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

private let first = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
private let second = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

@Test func workspaceSettingsAndConcurrentProfilesConvergeInEitherMergeOrder() throws {
  let base = try SharedWorkspaceIndex(profileOrder: [nil], appearance: .init())
  let initial = WorkspaceIndexJournal(base, writer: first)
  var left = initial
  var right = initial
  let a = try SharedWorkspaceIndex(
    profileOrder: [nil, first], appearance: .init(layout: .vertical, autoHidesRail: true))
  let b = try SharedWorkspaceIndex(
    profileOrder: [nil, second], appearance: .init(showsBookmarks: false, expandsBookmarks: false))
  try left.record(a, since: base, writer: first)
  try right.record(b, since: base, writer: second)
  var forward = left
  var reverse = right
  try forward.merge(right)
  try reverse.merge(left)
  try reverse.merge(initial)
  try reverse.merge(left)
  let expected = try SharedWorkspaceIndex(
    profileOrder: [nil, second, first],
    appearance: .init(
      layout: .vertical, showsBookmarks: false, expandsBookmarks: false, autoHidesRail: true))
  #expect(try forward.resolved() == expected)
  #expect(try forward.encode() == reverse.encode())
  #expect(try WorkspaceIndexJournal.decode(forward.encode()) == forward)

  // A stale device which has only discovered a subset cannot remove a missing profile.
  let partial = try SharedWorkspaceIndex(
    profileOrder: [nil, first], appearance: expected.appearance)
  let moved = try SharedWorkspaceIndex(profileOrder: [first, nil], appearance: expected.appearance)
  try forward.record(moved, since: partial, writer: first)
  #expect(try forward.resolved().profileOrder == [first, second, nil])
}

@Test func workspaceJoinKeepsPeerSettingsAndUnknownLocalProfilesInOrder() throws {
  let remote = try SharedWorkspaceIndex(
    profileOrder: [nil, second], appearance: .init(layout: .horizontal))
  let local = try SharedWorkspaceIndex(profileOrder: [nil, first], appearance: .init())
  var journal = WorkspaceIndexJournal(remote, writer: second)
  try journal.includeLocalProfiles(local, writer: first)
  #expect(try journal.resolved().profileOrder == [nil, second, first])
  #expect(try journal.resolved().appearance == remote.appearance)
  let unchanged = journal
  let discovered = try SharedWorkspaceIndex(
    profileOrder: [nil, first, second], appearance: local.appearance)
  try journal.record(discovered, since: local, writer: first)
  try journal.includeLocalProfiles(local, writer: first)
  try journal.record(local, since: local, writer: first)
  #expect(journal == unchanged)
}

@Test func insertionBeforeAnExistingProfileRetainsAnUnavailableNeighbor() throws {
  let missing = UUID()
  let full = try SharedWorkspaceIndex(profileOrder: [nil, missing, second], appearance: .init())
  let visible = try SharedWorkspaceIndex(profileOrder: [nil, second], appearance: .init())
  let changed = try SharedWorkspaceIndex(profileOrder: [nil, first, second], appearance: .init())
  var journal = WorkspaceIndexJournal(full, writer: second)
  try journal.record(changed, since: visible, writer: first)
  #expect(try journal.resolved().profileOrder == [nil, missing, first, second])
}

@Test func workspaceForkOfOneWriterHasAStableTieBreakAndRejectsInvalidData() throws {
  let base = try SharedWorkspaceIndex(profileOrder: [nil, first], appearance: .init())
  var a = WorkspaceIndexJournal(base, writer: first)
  var b = a
  try a.record(
    SharedWorkspaceIndex(profileOrder: base.profileOrder, appearance: .init(layout: .vertical)),
    since: base, writer: first)
  try b.record(
    SharedWorkspaceIndex(profileOrder: base.profileOrder, appearance: .init(layout: .horizontal)),
    since: base, writer: first)
  let original = a
  try a.merge(b)
  try b.merge(original)
  #expect(a == b)
  let data = try a.encode()
  let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  for replacement: [String: Any] in [
    ["version": 8], ["members": []],
    ["order": ["value": [NSNull(), NSNull()], "counter": 1, "writer": first.uuidString]],
    ["bookmarks": ["value": true, "counter": UInt64.max, "writer": first.uuidString]],
  ] {
    let corrupt = try JSONSerialization.data(
      withJSONObject: object.merging(replacement) { _, new in new })
    #expect(throws: Error.self) { try WorkspaceIndexJournal.decode(corrupt) }
  }
}
