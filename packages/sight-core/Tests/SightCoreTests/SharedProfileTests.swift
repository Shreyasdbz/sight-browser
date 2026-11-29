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
  let openedOnSecond = second.open(url: saved.home)
  #expect(second.tab(openedOnSecond)?.url == home && second.tab(pin) == nil)
  #expect(try received.encode() == original)
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: shared.path) == [
      profileFile.lastPathComponent
    ])
  guard case .restored(let secondRestored) = try await secondStore.load() else {
    Issue.record("Expected the independent session on the receiving device")
    return
  }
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
