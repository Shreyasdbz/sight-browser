// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func sharedProfileOnlyTravelsWithSavedDestinations() async throws {
  let home = URL(string: "https://home.example/")!
  let live = URL(string: "https://live-pin.example/")!
  var first = BrowserSession()
  let createdSpace = first.createSpace("Work")
  let work = try #require(createdSpace)
  first.selectSpace(work)
  let createdFolder = first.createGroup("Documentation")
  let folder = try #require(createdFolder)
  let pin = first.open(url: home)
  first.update(pin, url: home, title: "Saved home")
  first.pinTab(pin)
  first.groupTab(pin, in: folder)
  var library = BrowsingLibrary()
  library.bookmark(home, title: "Saved bookmark", isPrivate: false)
  library.saveForReading(home, title: "To read", isPrivate: false)
  let profileID = UUID()
  func encode() throws -> Data {
    try SharedProfile(id: profileID, name: "Work", session: first, library: library).encode()
  }
  let original = try encode()
  first.update(pin, url: live, title: "Live title sentinel")
  let ordinary = first.open(url: URL(string: "https://ordinary.example/"))
  first.open(url: URL(string: "https://closed.example/"))
  first.close(try #require(first.selectedID))
  first.open(url: URL(string: "https://private.example/"), isPrivate: true)
  _ = first.openLocalDocument(named: "private-file-name", isPrivate: false)
  library.visit(live, title: "History sentinel", isPrivate: false)
  library.bookmark(live, title: "Private bookmark sentinel", isPrivate: true)
  #expect(try encode() == original)

  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let shared = directory.appendingPathComponent("Shared")
  try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
  let profileFile = shared.appendingPathComponent(profileID.uuidString + ".json")
  try original.write(to: profileFile, options: .atomic)
  let store = SessionStore(directory: directory.appendingPathComponent("Device A"))
  try await store.save(first)
  guard case .restored(let restored) = try await store.load() else {
    Issue.record("Expected a device-local session")
    return
  }
  #expect(restored.tab(ordinary)?.url?.host == "ordinary.example")
  #expect(restored.tab(pin)?.url == live)
  #expect(restored.tab(pin)?.pin?.savedTitle == "Saved home")

  var second = BrowserSession()
  second.open(url: URL(string: "https://second.example/"))
  let secondStore = SessionStore(directory: directory.appendingPathComponent("Device B"))
  try await secondStore.save(second)
  let received = try SharedProfile.decode(Data(contentsOf: profileFile))
  #expect(received.id == profileID)
  #expect(received.spaces.map(\.id) == first.spaces.map(\.id))
  let space = try #require(received.spaces.first { $0.id == work })
  #expect(space.groups.first?.name == "Documentation")
  let saved = try #require(space.pins.first)
  #expect(saved.id == pin && saved.groupID == folder && saved.savedTitle == "Saved home")
  #expect(received.bookmarks.first?.title == "Saved bookmark")
  #expect(received.readingList.first?.title == "To read")
  #expect(second.tabs.count == 1 && second.tabs.first?.url?.host == "second.example")
  var secondLibrary = BrowsingLibrary()
  let independentTab = second.selectedID
  try received.apply(to: profileID, session: &second, library: &secondLibrary)
  #expect(second.selectedID == independentTab && second.tab(ordinary) == nil)
  #expect(second.tab(pin)?.isUnopenedPin == true)
  secondLibrary.bookmark(live, title: "Second bookmark", isPrivate: false)
  let outgoing = SharedProfile(id: profileID, name: "Work", session: second, library: secondLibrary)
  #expect(outgoing.spaces == received.spaces && outgoing.bookmarks.count == 2)
  let reply = try SharedProfile.decode(outgoing.encode())
  let firstSelected = first.selectedID
  try reply.apply(to: profileID, session: &first, library: &library)
  #expect(first.selectedID == firstSelected && first.tab(pin)?.url == live)
  #expect(first.tab(ordinary) != nil && library.bookmarks == outgoing.bookmarks)
  try await secondStore.save(second)
  #expect(try received.encode() == original)
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: shared.path) == [
      profileFile.lastPathComponent
    ])
  guard case .restored(let secondRestored) = try await secondStore.load() else {
    Issue.record("Expected the independent session on the receiving device")
    return
  }
  #expect(secondRestored.tab(pin)?.isUnopenedPin == true)
  #expect(secondRestored.spaces.first { $0.id == work }?.selectedID == nil)
  second = secondRestored
  second.select(pin)
  #expect(second.selectedSpaceID == work && second.selectedID == pin)
  #expect(second.tab(pin)?.url == home && second.tab(pin)?.isUnopenedPin == false)
  #expect(
    secondRestored.tabs.count == 1 && secondRestored.tabs.first?.url?.host == "second.example")
}

@Test func sharedProfileValidatesUntrustedFolderRecords() throws {
  var session = BrowserSession()
  let createdFolder = session.createGroup("Group")
  let group = try #require(createdFolder)
  let tab = session.open(url: URL(string: "https://pin.example/"))
  session.pinTab(tab)
  session.groupTab(tab, in: group)
  let profile = SharedProfile(
    id: nil, name: "Default", session: session, library: BrowsingLibrary())
  let bytes = try profile.encode()
  let json = String(decoding: bytes, as: UTF8.self)
  let replacements = [
    ("\"version\":1", "\"version\":7", SessionStoreError.unsupportedVersion(7)),
    ("\"name\":\"Default\"", "\"name\":\" \"", .corruptSnapshot),
    ("\"name\":\"Personal\"", "\"name\":\"\"", .corruptSnapshot),
    ("\"groupID\":\"" + group.uuidString, "\"groupID\":\"" + UUID().uuidString, .corruptSnapshot),
    ("https:", "file:", .corruptSnapshot),
    ("\"groups\"", "\"missing\"", .corruptSnapshot),
  ]
  for (before, after, error) in replacements {
    #expect(json.contains(before))
    let invalid = Data(json.replacingOccurrences(of: before, with: after).utf8)
    #expect(throws: error) { try SharedProfile.decode(invalid) }
  }
  #expect(throws: SessionStoreError.corruptSnapshot) { try SharedProfile.decode(Data()) }
}

@Test func legacyPinWithoutSavedTitleNeverBorrowsLiveTitle() throws {
  var session = BrowserSession()
  let home = URL(string: "https://example.test/home")!
  let pin = session.open(url: home)
  session.pinTab(pin)
  session.update(pin, url: URL(string: "https://example.test/other"), title: "Live secret")
  let archive = try WorkspaceArchive.encode(session)
  #expect(!String(decoding: archive, as: UTF8.self).contains("savedTitle"))
  let restored = try WorkspaceArchive.decode(archive)
  let shared = SharedProfile(
    id: nil, name: "Default", session: restored, library: BrowsingLibrary())
  let received = try SharedProfile.decode(shared.encode())
  #expect(received.spaces.first?.pins.first?.home == home)
  #expect(received.spaces.first?.pins.first?.savedTitle == nil)
  #expect(!String(decoding: try received.encode(), as: UTF8.self).contains("Live secret"))
}

@Test func folderIndexPreservesProfileOrderAndAppearance() throws {
  let first = UUID()
  let second = UUID()
  var appearance = SharedWorkspaceIndex.Appearance()
  #expect(appearance.layout == .mixed && appearance.showsBookmarks && appearance.expandsBookmarks)
  appearance.layout = .vertical
  appearance.autoHidesRail = true
  appearance.showsBookmarks = false
  let index = try SharedWorkspaceIndex(profileOrder: [nil, second, first], appearance: appearance)
  let bytes = try index.encode()
  #expect(try SharedWorkspaceIndex.decode(bytes) == index)
  for invalid: [UUID?] in [[], [first], [nil, nil], [nil, first, first]] {
    #expect(throws: SessionStoreError.corruptSnapshot) {
      try SharedWorkspaceIndex(profileOrder: invalid, appearance: appearance)
    }
  }
  for (json, error): (String, SessionStoreError) in [
    ("{}", .corruptSnapshot), ("{\"version\":4}", .unsupportedVersion(4)),
    ("{\"version\":1}", .corruptSnapshot),
  ] {
    #expect(throws: error) { try SharedWorkspaceIndex.decode(Data(json.utf8)) }
  }
}

@Test func sharedPinMovesAndDeletionPreserveLocalBrowsingAndCloseHistory() throws {
  let home = URL(string: "https://home.example/")!
  let live = URL(string: "https://live.example/")!
  var origin = BrowserSession()
  let root = origin.selectedSpaceID
  let created = origin.createSpace("Work")
  let work = try #require(created)
  let pin = origin.open(url: home)
  origin.pinTab(pin)
  let secondPin = origin.open(url: live)
  origin.pinTab(secondPin)
  let thirdPin = origin.open(url: home)
  origin.pinTab(thirdPin)
  var local = BrowserSession()
  let ordinary = local.open(url: live)
  let privateTab = local.open(url: home, isPrivate: true)
  let removed = local.createSpace("Retired")
  let retired = try #require(removed)
  local.selectSpace(retired)
  let relocated = local.open(url: home)
  let closed = local.open(url: live)
  local.close(closed)
  var library = BrowsingLibrary()
  func receive() throws {
    let shared = SharedProfile(id: nil, name: "Default", session: origin, library: library)
    try shared.apply(to: nil, session: &local, library: &library)
    #expect(SharedProfile(id: nil, name: "Default", session: local, library: library) == shared)
  }
  try receive()
  #expect(local.selectedID == relocated && local.selectedSpaceID == root)
  #expect(local.tab(privateTab)?.isPrivate == true && local.tab(ordinary) != nil)
  #expect(local.reopenLast() == closed && local.selectedSpaceID == root)
  local.select(pin)
  local.update(pin, url: live, title: "Local article")
  let paired = local.pairSelected(with: ordinary)
  let added = local.addSplitTab(secondPin, beside: ordinary)
  #expect(paired && added)
  #expect(local.tab(secondPin)?.isUnopenedPin == false)
  let split = local.activeSplit
  try receive()
  #expect(local.activeSplit == split)
  origin.moveTab(pin, toSpace: work)
  origin.unpinTab(thirdPin)
  try receive()
  #expect(local.selectedSpaceID == work && local.selectedID == pin && local.tab(pin)?.url == live)
  #expect(local.spaces.first { $0.id == root }?.splits.first?.tabs == [ordinary, secondPin])
  #expect(local.tab(thirdPin) == nil)
  origin.unpinTab(pin)
  try receive()
  #expect(local.tab(pin)?.pin == nil && local.tab(pin)?.title == "Local article")
}

@Test func collidingSharedPinCannotAdoptALocalOrRecentlyClosedTab() throws {
  let home = URL(string: "https://home.example/")!
  var local = BrowserSession()
  let id = local.open(url: home)
  var origin = local
  origin.pinTab(id)
  var library = BrowsingLibrary()
  let shared = SharedProfile(id: nil, name: "Default", session: origin, library: library)
  let untouched = local
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try shared.apply(to: UUID(), session: &local, library: &library)
  }
  #expect(local == untouched)
  for closed in [false, true] {
    local = untouched
    if closed { local.close(id) }
    try shared.apply(to: nil, session: &local, library: &library)
    let unopened = local.tabs.first(where: \.isUnopenedPin)
    let pin = try #require(unopened)
    #expect(pin.id != id && local.tab(id)?.pin == nil)
    local = try WorkspaceArchive.decode(WorkspaceArchive.encode(local))
    try shared.apply(to: nil, session: &local, library: &library)
    #expect(local.tab(pin.id)?.isUnopenedPin == true)
    #expect(SharedProfile(id: nil, name: "Default", session: local, library: library) == shared)
    if closed { #expect(local.reopenLast() == id) }
    local.pinTab(id)
    let withLocalPin = SharedProfile(id: nil, name: "Default", session: local, library: library)
    #expect(try SharedProfile.decode(withLocalPin.encode()).spaces[0].pins.count == 2)
  }
}

@Test func sharedBookmarksPreserveLocalHistoryAndOnlyUnchangedImportReceipts() throws {
  var local = BrowsingLibrary()
  let one = URL(string: "https://one.example/")!
  let two = URL(string: "https://two.example/")!
  var bookmarks = BookmarkImport()
  bookmarks.append(address: one.absoluteString, title: "One", folderPath: [])
  bookmarks.append(address: two.absoluteString, title: "Two", folderPath: ["Imported"])
  local.importBookmarks(bookmarks.preview(in: local))
  local.visit(two, title: "Local history", isPrivate: false)
  var origin = local
  origin.bookmark(one, title: "Updated on A", isPrivate: false)
  origin.saveForReading(two, title: "Read later", isPrivate: false)
  var session = BrowserSession()
  try SharedProfile(id: nil, name: "Default", session: session, library: origin)
    .apply(to: nil, session: &session, library: &local)
  #expect(local.history.first?.title == "Local history" && local.readingList == origin.readingList)
  local.undoBookmarkImport()
  #expect(local.bookmarks == [origin.bookmarks[0]])
}

@Test func unopenedPinSnapshotsProtectSelectionAndRejectPrematureActivation() throws {
  var origin = BrowserSession()
  let home = URL(string: "https://home.example/")!
  let pin = origin.open(url: home)
  origin.pinTab(pin)
  var local = BrowserSession()
  var library = BrowsingLibrary()
  let shared = SharedProfile(id: nil, name: "Default", session: origin, library: library)
  try shared.apply(to: nil, session: &local, library: &library)
  let raw = String(decoding: try WorkspaceArchive.encode(local), as: UTF8.self)
  #expect(local.selectedID == nil)
  for (old, new) in [
    (#""version":5"#, #""version":4"#),
    (#""unopened":true"#, #""unopened":false"#),
    (#""groups":[]"#, #""selectedID":""# + pin.uuidString + #"","groups":[]"#),
    (#""home":"#, #""other":"#),
  ] {
    #expect(raw.contains(old))
    #expect(throws: SessionStoreError.corruptSnapshot) {
      try WorkspaceArchive.decode(Data(raw.replacingOccurrences(of: old, with: new).utf8))
    }
  }
  let ordinary = local.open(url: home)
  local.close(ordinary)
  #expect(local.selectedID == pin && local.tab(pin)?.isUnopenedPin == false)
  #expect(try WorkspaceArchive.decode(WorkspaceArchive.encode(local)) == local)
}

@Test func sharedPinWithPrivateTabIdentityRemainsIndependentAcrossReceipts() throws {
  var local = BrowserSession()
  let privateID = local.open(url: URL(string: "https://private.example/"), isPrivate: true)
  var origin = BrowserSession()
  let pin = origin.open(url: URL(string: "https://public.example/"))
  origin.pinTab(pin)
  var library = BrowsingLibrary()
  let bytes = try SharedProfile(id: nil, name: "Default", session: origin, library: library)
    .encode()
  let collision = String(decoding: bytes, as: UTF8.self)
    .replacingOccurrences(of: pin.uuidString, with: privateID.uuidString)
  let shared = try SharedProfile.decode(Data(collision.utf8))
  try shared.apply(to: nil, session: &local, library: &library)
  #expect(local.selectedID == privateID && local.tab(privateID)?.pin == nil)
  #expect(local.tabs.filter(\.isUnopenedPin).count == 1)
  let reply = try SharedProfile(id: nil, name: "Default", session: local, library: library).encode()
  #expect(try SharedProfile.decode(reply) == shared)
  #expect(!String(decoding: reply, as: UTF8.self).contains("private.example"))
}

@Test func tabNamesFollowTheTabAndOnlyPinnedNamesEnterTheSharedJournal() throws {
  let home = URL(string: "https://example.test/home")!
  let live = URL(string: "https://example.test/next")!
  let library = BrowsingLibrary()
  let writer = UUID()
  var source = BrowserSession()
  let ordinary = source.open(url: home)
  source.renameTab(ordinary, to: "  Research notes  ")
  source.update(ordinary, url: live, title: "Document headline")
  let secret = source.open(url: home, isPrivate: true)
  source.renameTab(secret, to: "Private notes")
  let pin = source.open(url: home)
  source.update(pin, url: home, title: "Original pin")
  source.pinTab(pin)
  let regular = PaletteSearch(session: source, library: library, isPrivate: false, text: [:])
  for query in ["research", "DOCUMENT HEADLINE", "notes headline"] {
    let result = try #require(regular.matches(query).first)
    #expect(result.id == .tab(ordinary) && result.title == "Research notes")
  }
  #expect(regular.matches("Private notes").isEmpty)
  let privateIndex = PaletteSearch(session: source, library: library, isPrivate: true, text: [:])
  #expect(privateIndex.matches("Private notes").first?.id == .tab(secret))
  source.close(ordinary)
  let archive = try WorkspaceArchive.encode(source)
  var restored = try WorkspaceArchive.decode(archive)
  #expect(
    restored.tab(secret) == nil
      && !String(decoding: archive, as: UTF8.self).contains("Private notes"))
  let reopened = restored.reopenLast()
  #expect(reopened == ordinary)
  #expect(restored.tab(ordinary)?.displayTitle == "Research notes")
  restored.renameTab(ordinary, to: " \n ")
  #expect(restored.tab(ordinary)?.displayTitle == "Document headline")

  func profile() -> SharedProfile {
    SharedProfile(id: nil, name: "Default", session: source, library: library)
  }
  var journal = try ProfileJournal(importing: profile(), writer: writer)
  var receiver = BrowserSession()
  var peerLibrary = BrowsingLibrary()
  func receive() throws {
    let bytes = try journal.encode()
    let json = String(decoding: bytes, as: UTF8.self)
    #expect(!json.contains("Research notes") && !json.contains("Private notes"))
    let received = try ProfileJournal.decode(bytes, for: nil).resolved()
    try received.apply(to: nil, session: &receiver, library: &peerLibrary)
  }
  source.renameTab(pin, to: "Handbook")
  try journal.record(profile(), writer: writer)
  try receive()
  #expect(receiver.tab(pin)?.displayTitle == "Handbook" && receiver.tab(pin)?.isUnopenedPin == true)
  receiver.select(pin)
  receiver.update(pin, url: live, title: "Peer page")
  source.renameTab(pin, to: "Reference")
  try journal.record(profile(), writer: writer)
  try receive()
  #expect(receiver.tab(pin)?.displayTitle == "Reference")
  #expect(receiver.tab(pin)?.pin?.savedTitle == "Original pin")
  source.renameTab(pin, to: "")
  try journal.record(profile(), writer: writer)
  try receive()
  #expect(receiver.selectedID == pin && receiver.tab(pin)?.url == live)
  #expect(receiver.tab(pin)?.displayTitle == "Peer page" && receiver.tab(pin)?.pin?.home == home)
}

@Test func discardedDocumentsAndInvalidNamesCannotPopulateRestoredTabs() throws {
  var session = BrowserSession()
  let blank = session.open()
  session.renameTab(blank, to: "Keep this tab")
  let doc = session.openLocalDocument(named: "File", isPrivate: false, reusingEmptyTab: true)
  #expect(doc != blank && session.tab(blank)?.displayTitle == "Keep this tab")
  session.renameTab(doc, to: "Local file name")
  session.leaveLocalDocument(doc)
  #expect(session.tab(doc)?.customName == nil)
  let archive = try WorkspaceArchive.encode(session)
  let invalid = String(decoding: archive, as: UTF8.self)
    .replacingOccurrences(of: "Keep this tab", with: " ")
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try WorkspaceArchive.decode(Data(invalid.utf8))
  }

  let url = URL(string: "https://example.test/")!
  session.update(blank, url: url, title: "Home")
  session.pinTab(blank)
  let profile = SharedProfile(
    id: nil, name: "Default", session: session, library: BrowsingLibrary())
  let journal = try ProfileJournal(importing: profile, writer: UUID())
  func malformed(_ bytes: Data) -> Data {
    Data(
      String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "Keep this tab", with: " ")
        .utf8)
  }
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try SharedProfile.decode(malformed(profile.encode()))
  }
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try ProfileJournal.decode(malformed(journal.encode()), for: nil)
  }
}
