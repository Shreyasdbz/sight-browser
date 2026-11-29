// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

private let writerA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let writerB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
private let home = URL(string: "https://pin.example/home")!
private let saved = URL(string: "https://bookmark.example/secret-path")!

private func profile(
  _ session: BrowserSession, _ library: BrowsingLibrary = BrowsingLibrary(),
  name: String = "Default"
) -> SharedProfile {
  SharedProfile(id: nil, name: name, session: session, library: library)
}

@Test func offlineProfileJournalsConvergeAcrossMovesDeletesAndStaleConflictCopies() throws {
  var first = BrowserSession()
  let pin = first.open(url: home)
  first.pinTab(pin)
  let left = first.createSpace("Left")!
  let right = first.createSpace("Right")!
  var firstLibrary = BrowsingLibrary()
  firstLibrary.bookmark(saved, title: "Deleted bookmark title", isPrivate: false)
  let initial = profile(first, firstLibrary)
  let base = try ProfileJournal(importing: initial, writer: writerA)
  var a = base
  var b = try ProfileJournal.decode(base.encode(), for: nil)
  var second = BrowserSession()
  var secondLibrary = BrowsingLibrary()
  try b.resolved().apply(to: nil, session: &second, library: &secondLibrary)
  let localA = first.open(url: URL(string: "https://local-a.example/"))
  let localB = second.open(url: URL(string: "https://local-b.example/"))
  second.open(url: URL(string: "https://private.example/"), isPrivate: true)
  let selectedB = second.selectedID
  first.moveTab(pin, toSpace: left)
  firstLibrary.removeBookmark(saved)
  firstLibrary.saveForReading(home, title: "From A", isPrivate: false)
  second.moveTab(pin, toSpace: right)
  secondLibrary.bookmark(saved, title: "Concurrent edit", isPrivate: false)
  secondLibrary.bookmark(home, title: "From B", isPrivate: false)
  try a.record(profile(first, firstLibrary), writer: writerA)
  try b.record(profile(second, secondLibrary), writer: writerB)
  let staleB = b
  try b.merge(a)
  try a.merge(staleB)
  try a.merge(base)
  try a.merge(staleB)
  #expect(try a.encode() == b.encode())
  let resolved = try a.resolved()
  #expect(resolved.spaces.flatMap(\.pins).map(\.id) == [pin])
  #expect(resolved.spaces.first(where: { $0.id == right })?.pins.first?.id == pin)
  #expect(resolved.bookmarks.map(\.url) == [home] && resolved.readingList.map(\.url) == [home])
  let bytes = try a.encode()
  let json = String(decoding: bytes, as: UTF8.self)
  for sentinel in [
    "local-a", "local-b", "private.example", "bookmark.example", "secret-path", "Concurrent edit",
    "Deleted bookmark title",
  ] {
    #expect(!json.contains(sentinel))
  }
  try resolved.apply(to: nil, session: &first, library: &firstLibrary)
  try resolved.apply(to: nil, session: &second, library: &secondLibrary)
  #expect(first.selectedID == localA && second.selectedID == selectedB)
  #expect(first.tab(localB) == nil && second.tab(localA) == nil)
  try b.record(profile(second, secondLibrary), writer: writerB)
  #expect(try b.encode() == bytes)
  var newcomer = try ProfileJournal(importing: initial, writer: UUID(), peers: [a, staleB])
  #expect(try newcomer.resolved() == resolved)
  secondLibrary.bookmark(saved, title: "Intentionally restored", isPrivate: false)
  try b.record(profile(second, secondLibrary), writer: writerB)
  try newcomer.merge(b)
  #expect(try newcomer.resolved().bookmarks.first?.title == "Intentionally restored")
}

@Test func joiningProfileImportsUniqueLegacyRecordsAndHonorsExistingOrderAndNames() throws {
  var old = BrowserSession()
  let shared = old.createSpace("Original")!
  var remote = old
  remote.renameSpace(shared, to: "Remote name")
  old.createSpace("Local one")
  old.createSpace("Local two")
  let group = old.createGroup("Imported folder")!
  for address in [home, saved] {
    let tab = old.open(url: address)
    old.pinTab(tab)
    old.groupTab(tab, in: group)
  }
  var library = BrowsingLibrary()
  library.bookmark(saved, title: "Local bookmark", isPrivate: false)
  library.bookmark(home, title: "Another", isPrivate: false)
  library.saveForReading(saved, title: "Later", isPrivate: false)
  let peer = try ProfileJournal(importing: profile(remote), writer: writerB)
  let joined = try ProfileJournal(importing: profile(old, library), writer: writerA, peers: [peer])
  let result = try joined.resolved()
  #expect(result.spaces.map(\.name) == ["Personal", "Remote name", "Local one", "Local two"])
  #expect(result.bookmarks == library.bookmarks && result.readingList == library.readingList)
  #expect(result.spaces[0] == profile(old).spaces[0])
}

@Test func concurrentFolderMovesRecoverCyclesAndOrphanedPinsDeterministically() throws {
  var session = BrowserSession()
  let root = session.selectedSpaceID
  let folder1 = session.createGroup("One")!
  let folder2 = session.createGroup("Two")!
  let pin = session.open(url: home)
  session.pinTab(pin)
  session.groupTab(pin, in: folder1)
  let base = try ProfileJournal(importing: profile(session), writer: writerA)
  var left = base
  var right = base
  var other = session
  session.reparentGroup(folder1, under: folder2)
  other.reparentGroup(folder2, under: folder1)
  try left.record(profile(session), writer: writerA)
  try right.record(profile(other), writer: writerB)
  let fork = right
  try right.merge(left)
  try left.merge(fork)
  let merged = try left.resolved()
  #expect(try right.resolved() == merged)
  let groups = merged.spaces[0].groups
  #expect(groups.filter { $0.parentID == nil }.map(\.id) == [min(folder1, folder2)])
  #expect(merged.spaces[0].pins[0].groupID == folder1)
  let original = try left.encode()
  try left.record(merged, writer: writerA)
  #expect(try left.encode() == original)

  // One device removes a whole Space while another adds a new group and pin in it.
  let newSpace = session.createSpace("Survivor")!
  let seed = try ProfileJournal(importing: profile(session), writer: writerA)
  var deleted = seed
  var edited = seed
  let missing = try SharedProfile(
    id: nil, name: "Default",
    spaces: profile(session).spaces.filter { $0.id != root }, bookmarks: [], readingList: [])
  try deleted.record(missing, writer: writerA)
  let orphan = session.createGroup("New folder", parentID: folder1)!
  let newPin = session.open(url: saved)
  session.pinTab(newPin)
  session.groupTab(newPin, in: orphan)
  try edited.record(profile(session), writer: writerB)
  try deleted.merge(edited)
  let recovered = try deleted.resolved()
  #expect(recovered.spaces.map(\.id) == [newSpace])
  #expect(recovered.spaces[0].groups.map(\.id) == [orphan])
  #expect(recovered.spaces[0].groups[0].parentID == nil)
  #expect(recovered.spaces[0].pins[0].groupID == orphan)
}

@Test func conflictingCopiesFromOneWriterHaveAStableTieBreak() throws {
  let base = try ProfileJournal(importing: profile(BrowserSession()), writer: writerA)
  var first = base
  var second = base
  try first.record(profile(BrowserSession(), name: "Alpha"), writer: writerA)
  try second.record(profile(BrowserSession(), name: "Bravo"), writer: writerA)
  let fork = first
  try first.merge(second)
  try second.merge(fork)
  #expect(try first.encode() == second.encode())
  #expect(try first.resolved().name == "Bravo")
  let scoped = SharedProfile(
    id: UUID(), name: "Work", session: BrowserSession(), library: BrowsingLibrary())
  let wrong = try ProfileJournal(importing: scoped, writer: writerB)
  #expect(throws: SessionStoreError.corruptSnapshot) { try first.merge(wrong) }
  #expect(throws: SessionStoreError.corruptSnapshot) { try first.record(scoped, writer: writerA) }
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try ProfileJournal.decode(wrong.encode(), for: nil)
  }
}

@Test func concurrentDeletionOfTheLastSpacesKeepsAUsableWorkspace() throws {
  var session = BrowserSession()
  session.createSpace("Other")
  let initial = profile(session)
  func keeping(_ spaces: [SharedProfile.Space]) throws -> SharedProfile {
    try SharedProfile(id: nil, name: initial.name, spaces: spaces, bookmarks: [], readingList: [])
  }
  let base = try ProfileJournal(importing: initial, writer: writerA)
  var a = base
  var b = base
  try a.record(keeping([initial.spaces[0]]), writer: writerA)
  try b.record(keeping([initial.spaces[1]]), writer: writerB)
  try a.merge(b)
  let fallback = try a.resolved()
  #expect(fallback.spaces.map(\.name) == ["Personal"])
  var library = BrowsingLibrary()
  try fallback.apply(to: nil, session: &session, library: &library)
  session.createSpace("New Space")
  try a.record(profile(session), writer: writerA)
  #expect(try a.resolved().spaces.map(\.name) == ["Personal", "New Space"])
}

@Test func journalRejectsUnreadableAndAmbiguousPeerRecords() throws {
  var session = BrowserSession()
  let pin = session.open(url: home)
  session.pinTab(pin)
  var library = BrowsingLibrary()
  library.bookmark(saved, title: nil, isPrivate: false)
  let base = try ProfileJournal(importing: profile(session, library), writer: writerA)
  let bytes = try base.encode()
  let invalid = String(decoding: bytes, as: UTF8.self).replacingOccurrences(
    of: "https:", with: "file:")
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try ProfileJournal.decode(Data(invalid.utf8), for: nil)
  }
  var file = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
  let rows = try #require(file["records"] as? [[String: Any]])
  for malformed in [[], rows + rows] {
    file["records"] = malformed
    let data = try JSONSerialization.data(withJSONObject: file)
    #expect(throws: SessionStoreError.corruptSnapshot) { try ProfileJournal.decode(data, for: nil) }
  }
  file["version"] = 2
  let newer = try JSONSerialization.data(withJSONObject: file)
  #expect(throws: SessionStoreError.unsupportedVersion(2)) {
    try ProfileJournal.decode(newer, for: nil)
  }
  let json = String(decoding: bytes, as: UTF8.self)
  let maxed = json.replacingOccurrences(
    of: #""counter":1"#, with: #""counter":18446744073709551615"#)
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try ProfileJournal.decode(Data(maxed.utf8), for: nil)
  }
}

@Test func recordingAgainstTheLastObservedDeviceSnapshotPreservesUnseenRemoteChanges() throws {
  let session = BrowserSession()
  let initial = profile(session)
  let base = try ProfileJournal(importing: initial, writer: writerA)
  var peer = base
  var remote = session
  remote.createSpace("From A")
  var library = BrowsingLibrary()
  library.saveForReading(saved, title: "Reading on A", isPrivate: false)
  try peer.record(profile(remote, library), writer: writerA)
  // Only Reading List reached the local store before an interruption. A bookmark was then added.
  library.bookmark(home, title: "Bookmark on B", isPrivate: false)
  try peer.record(profile(session, library), since: initial, writer: writerB)
  let result = try peer.resolved()
  #expect(result.spaces.map(\.name) == ["Personal", "From A"])
  #expect(result.readingList == library.readingList && result.bookmarks == library.bookmarks)
  let bytes = try peer.encode()
  let wrong = SharedProfile(id: UUID(), name: "Other", session: session, library: library)
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try peer.record(initial, since: wrong, writer: writerB)
  }
  #expect(try peer.encode() == bytes)
}
