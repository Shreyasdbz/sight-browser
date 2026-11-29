// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

private let home = URL(string: "https://example.test/home")!
private let next = URL(string: "https://example.test/next")!

@Test func dropsRotateOnlySiblingSlotsAndPersistTheResult() throws {
  var session = BrowserSession()
  let createdParent = session.createGroup("Parent")
  let parent = try #require(createdParent)
  let createdChild = session.createGroup("Child", parentID: parent)
  let child = try #require(createdChild)
  let createdRoot = session.createGroup("Other root")
  let root = try #require(createdRoot)
  let createdSibling = session.createGroup("Sibling", parentID: parent)
  let sibling = try #require(createdSibling)
  let a = session.open()
  let pin = session.open(url: home)
  session.pinTab(pin)
  session.groupTab(pin, in: child)
  let b = session.open()
  let c = session.open()
  let createdOtherspace = session.createSpace("Elsewhere")
  let otherSpace = try #require(createdOtherspace)
  session.selectSpace(otherSpace)
  let elsewhere = session.open()
  session.select(a)
  let original = session

  for (source, target) in [
    (WorkspaceRow.tab(a), WorkspaceRow.tab(a)), (.tab(a), .tab(pin)), (.tab(a), .tab(elsewhere)),
    (.tab(UUID()), .tab(b)), (.group(parent), .group(child)), (.group(child), .tab(pin)),
    (.group(UUID()), .group(root)),
  ] {
    let accepted = session.reorder(source, onto: target)
    #expect(!accepted)
    #expect(session == original)
  }
  let movedDown = session.reorder(.tab(a), onto: .tab(c))
  #expect(movedDown)
  #expect(session.tabs.map(\.id) == [b, pin, c, a])
  let movedUp = session.reorder(.tab(c), onto: .tab(b))
  #expect(movedUp)
  #expect(session.tabs.map(\.id) == [c, pin, b, a])
  let movedChild = session.reorder(.group(sibling), onto: .group(child))
  #expect(movedChild)
  #expect(session.selectedSpace.groups.map(\.id) == [parent, sibling, root, child])
  #expect(session.selectedID == a)
  #expect(session.tab(pin)?.pin?.groupID == child)
  #expect(try WorkspaceArchive.decode(WorkspaceArchive.encode(session)) == session)
}

@Test func reorderingSwapsOnlyNeighborsInTheSameSidebarSection() throws {
  var session = BrowserSession()
  let created = session.createGroup("Reference")
  let group = try #require(created)
  let a = session.open()
  let root = session.open(url: home)
  session.pinTab(root)
  let b = session.open()
  let first = session.open(url: home)
  session.pinTab(first)
  session.groupTab(first, in: group)
  let otherRoot = session.open(url: home)
  session.pinTab(otherRoot)
  let second = session.open(url: home)
  session.pinTab(second)
  session.groupTab(second, in: group)

  let movedUnpinned = session.moveWithinSection(b, towardStart: true)
  #expect(movedUnpinned)
  #expect(session.tabs.map(\.id) == [b, root, a, first, otherRoot, second])
  let movedPastStart = session.moveWithinSection(b, towardStart: true)
  #expect(!movedPastStart)
  let movedRootPin = session.moveWithinSection(root, towardStart: false)
  #expect(movedRootPin)
  #expect(session.tabs.map(\.id) == [b, otherRoot, a, first, root, second])
  let movedGroupedPin = session.moveWithinSection(second, towardStart: true)
  #expect(movedGroupedPin)
  let movedPastEnd = session.moveWithinSection(first, towardStart: false)
  #expect(!movedPastEnd)
  let movedUnknownTab = session.moveWithinSection(UUID(), towardStart: false)
  #expect(!movedUnknownTab)
  #expect(session.tabs.map(\.id) == [b, otherRoot, a, second, root, first])
  #expect(session.selectedID == second)
}

@Test func spacesKeepIndependentSelectionAndUndoReturnsToItsSource() throws {
  var session = BrowserSession()
  let personal = session.selectedSpaceID
  let first = session.open()
  let second = session.open()
  #expect(session.createSpace(" \n ") == nil)
  let created = session.createSpace(" Work ")
  let work = try #require(created)
  session.selectSpace(work)
  #expect(session.selectedID == nil)
  let third = session.open()
  session.moveSpace(work, to: -1)
  session.renameSpace(work, to: " Projects ")
  session.renameSpace(work, to: "")
  session.renameSpace(UUID(), to: "Unknown")
  session.moveSpace(UUID(), to: 0)
  session.selectSpace(UUID())
  #expect(session.spaces.map(\.name) == ["Projects", "Personal"])
  #expect(session.selectedID == third)
  session.moveTab(second, toSpace: work)
  session.moveTab(second, toSpace: work)
  session.moveTab(first, toSpace: UUID())
  session.moveTab(UUID(), toSpace: work)
  #expect(session.tabs.map(\.id) == [third, second])
  #expect(session.selectedID == third)
  session.update(first, url: home, title: "Background")
  session.selectSpace(personal)
  #expect(session.selectedID == first)
  #expect(session.tab(first)?.title == "Background")
  #expect(session.tab(UUID()) == nil)
  session.close(second)
  #expect(session.selectedSpaceID == personal)
  #expect(session.reopenLast() == second)
  #expect(session.selectedSpaceID == work)
  #expect(session.selectedID == second)
}

@Test func pinHomeAndGroupHierarchySurviveNavigationAndClose() throws {
  var session = BrowserSession()
  let tab = session.open(url: home)
  let blank = session.open()
  let secret = session.open(url: home, isPrivate: true)
  session.pinTab(UUID())
  session.pinTab(blank)
  session.pinTab(secret)
  #expect(session.tab(blank)?.pin == nil)
  #expect(session.tab(secret)?.pin == nil)
  session.pinTab(tab)
  session.update(tab, url: next, title: "Other page")
  session.pinTab(tab)
  let createdRoot = session.createGroup("Root")
  let createdSibling = session.createGroup("Sibling")
  let root = try #require(createdRoot)
  let sibling = try #require(createdSibling)
  let createdChild = session.createGroup("Child", parentID: root)
  let child = try #require(createdChild)
  #expect(session.createGroup("", parentID: root) == nil)
  #expect(session.createGroup("Orphan", parentID: UUID()) == nil)
  session.reparentGroup(root, under: child)
  session.reparentGroup(UUID(), under: root)
  session.reparentGroup(root, under: UUID())
  session.renameGroup(child, to: " Renamed ")
  session.renameGroup(child, to: "")
  session.moveGroup(sibling, by: -1)
  session.moveGroup(sibling, by: Int.max)
  session.moveGroup(root, by: Int.max)
  session.moveGroup(UUID(), by: 1)
  #expect(session.selectedSpace.groups.first { $0.id == root }?.parentID == nil)
  #expect(session.selectedSpace.groups.first { $0.id == child }?.name == "Renamed")
  session.reparentGroup(child, under: sibling)
  #expect(session.selectedSpace.groups.first { $0.id == child }?.parentID == sibling)
  session.groupTab(tab, in: child)
  session.groupTab(tab, in: UUID())
  #expect(session.tab(tab)?.pin == BrowserPin(home: home, groupID: child))
  session.select(tab)
  session.close(tab)
  #expect(session.tab(tab)?.url == home)
  #expect(session.tab(tab)?.title == nil)
  #expect(session.selectedID == blank)
  #expect(!session.canReopen)
  let createdWork = session.createSpace("Work")
  let work = try #require(createdWork)
  session.moveTab(tab, toSpace: work)
  #expect(session.tab(tab)?.pin == BrowserPin(home: home, groupID: nil))
  session.selectSpace(work)
  session.close(tab)
  #expect(session.selectedID == tab)
  session.unpinTab(UUID())
  session.unpinTab(tab)
  session.close(tab)
  #expect(session.tabs.isEmpty)
  #expect(session.reopenLast() == tab)
  #expect(session.tab(tab)?.pin == nil)
}

@Test func archiveRoundTripsSpacesAndExcludesPrivateMetadata() throws {
  var session = BrowserSession()
  let tab = session.open(url: home)
  session.pinTab(tab)
  let createdGroup = session.createGroup("Parent")
  let group = try #require(createdGroup)
  let createdChild = session.createGroup("Child", parentID: group)
  let child = try #require(createdChild)
  session.groupTab(tab, in: child)
  session.update(tab, url: next, title: "Navigated")
  let createdWork = session.createSpace("Work")
  let work = try #require(createdWork)
  session.selectSpace(work)
  let closed = session.open(url: home)
  session.close(closed)
  let bytes = try WorkspaceArchive.encode(session)
  #expect(try WorkspaceArchive.decode(bytes) == session)
  let privateTab = session.open(url: URL(string: "https://example.test/private"), isPrivate: true)
  let privateClosed = session.open(url: next, isPrivate: true)
  session.close(privateClosed)
  #expect(try WorkspaceArchive.encode(session) == bytes)
  let exported = try WorkspaceArchive.decode(bytes)
  #expect(exported.tab(privateTab) == nil)
  #expect(exported.selectedSpaceID == work)
  var reopened = exported
  #expect(reopened.reopenLast() == closed)
}

@Test func legacySnapshotMigratesInPlaceOnNextSaveAndKeepsRecoveryBytes() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("session.json")
  let backup = directory.appendingPathComponent("session.previous.json")
  let legacy = Data(
    """
    {"version":1,"session":{
      "tabs":[{"id":"10000000-0000-0000-0000-000000000000","url":"https://example.test/home","title":"Home"},
              {"id":"20000000-0000-0000-0000-000000000000"}],
      "selectedID":"20000000-0000-0000-0000-000000000000",
      "closed":[{"tab":{"id":"30000000-0000-0000-0000-000000000000"},"originalIndex":1}]
    }}
    """.utf8)
  try legacy.write(to: file)
  let store = SessionStore(directory: directory)
  guard case .restored(let migrated) = try await store.load() else {
    Issue.record("Expected a migrated session")
    return
  }
  #expect(migrated.spaces.map(\.name) == ["Personal"])
  #expect(migrated.tabs.map { $0.id.uuidString.first } == ["1", "2"])
  #expect(migrated.tabs.first?.url == home)
  #expect(migrated.selectedID?.uuidString.first == "2")
  #expect(try Data(contentsOf: file) == legacy)
  var working = migrated
  #expect(working.reopenLast()?.uuidString.first == "3")
  #expect(working.tabs.map { $0.id.uuidString.first } == ["1", "3", "2"])
  try await store.save(working)
  #expect(try Data(contentsOf: backup) == legacy)
  #expect(try await store.load() == .restored(working))
  try Data("corrupt".utf8).write(to: file)
  #expect(try await store.load() == .recovered(migrated))
}

@Test(arguments: [
  "cycle", "orphan", "duplicate-group", "missing-space", "missing-selection", "blank-space",
  "blank-group", "foreign-pin", "unsafe-home", "group-without-home", "duplicate-tab",
  "duplicate-space", "foreign-closed",
])
func workspaceRejectsInvalidOrganization(_ defect: String) throws {
  let space = UUID().uuidString
  let group = UUID().uuidString
  let child = UUID().uuidString
  let tab = UUID().uuidString
  let unknown = UUID().uuidString
  var groups: [[String: Any]] = [
    ["id": group, "name": "Parent"], ["id": child, "name": "Child", "parentID": group],
  ]
  var pin: [String: Any] = [
    "metadata": ["id": tab], "home": home.absoluteString, "groupID": child,
  ]
  var spaces: [[String: Any]] = []
  var entry: [String: Any] = ["id": space, "name": "Personal", "selectedID": tab]
  var closeSpace = space
  switch defect {
  case "cycle": groups[0]["parentID"] = child
  case "orphan": groups[1]["parentID"] = unknown
  case "duplicate-group": groups[1]["id"] = group
  case "missing-selection": entry["selectedID"] = unknown
  case "blank-space": entry["name"] = " "
  case "blank-group": groups[0]["name"] = ""
  case "foreign-pin": pin["groupID"] = unknown
  case "unsafe-home": pin["home"] = "file:///etc/hosts"
  case "group-without-home": pin["home"] = nil
  case "duplicate-tab":
    spaces.append([
      "id": unknown, "name": "Work", "tabs": [["metadata": ["id": tab]]], "groups": [],
      "selectedID": tab,
    ])
  case "foreign-closed": closeSpace = unknown
  default: break
  }
  entry["tabs"] = [pin]
  entry["groups"] = groups
  spaces.append(entry)
  if defect == "duplicate-space" { spaces.append(entry) }
  let bytes = try JSONSerialization.data(withJSONObject: [
    "version": 2,
    "session": [
      "spaces": spaces, "selectedSpaceID": defect == "missing-space" ? unknown : space,
      "closed": [["tab": ["id": UUID().uuidString], "originalIndex": 0, "spaceID": closeSpace]],
    ],
  ])
  #expect(throws: SessionStoreError.corruptSnapshot) { try WorkspaceArchive.decode(bytes) }
}

@Test(arguments: [1, 2], [false, true])
func archiveRejectsUnopenableTabAddresses(_ version: Int, _ isClosed: Bool) throws {
  let space = UUID().uuidString
  let tab = UUID().uuidString
  for address in ["file:///workspace-example.txt", "https://example:placeholder@example.test"] {
    let metadata = ["id": tab, "url": address]
    var entry: [String: Any] = [
      "id": space, "name": "Personal", "groups": [],
      "tabs": isClosed ? [] : [["metadata": metadata]],
    ]
    var legacy: [String: Any] = [
      "tabs": isClosed ? [] : [metadata],
      "closed": isClosed ? [["tab": metadata, "originalIndex": 0]] : [],
    ]
    if !isClosed {
      entry["selectedID"] = tab
      legacy["selectedID"] = tab
    }
    let workspace: [String: Any] = [
      "spaces": [entry], "selectedSpaceID": space,
      "closed": isClosed ? [["tab": metadata, "originalIndex": 0, "spaceID": space]] : [],
    ]
    let bytes = try JSONSerialization.data(withJSONObject: [
      "version": version, "session": version == 1 ? legacy : workspace,
    ])
    #expect(throws: SessionStoreError.corruptSnapshot) { try WorkspaceArchive.decode(bytes) }
  }
}

@Test
func extensionPageArchivesRequireProfileValidationAndExcludePrivateTabs() async throws {
  let available = try #require(URL(string: "webkit-extension://current.profile/options.html"))
  let unavailable = try #require(URL(string: "webkit-extension://other.profile/options.html"))
  let privateURL = try #require(URL(string: "webkit-extension://private.profile/options.html"))
  var session = BrowserSession()
  let valid = session.open(url: available)
  session.update(valid, url: available, title: "Kept")
  let closed = session.open(url: unavailable)
  session.update(closed, url: unavailable, title: "Discarded")
  session.close(closed)
  let created = session.createSpace("Other")
  let other = try #require(created)
  session.selectSpace(other)
  let invalid = session.open(url: unavailable)
  let privateTab = session.open(url: privateURL, isPrivate: true)
  var checked = session
  #expect(checked.discardUnavailableExtensionPages { $0 == available })
  #expect(checked.tab(privateTab)?.url == nil)

  let bytes = try WorkspaceArchive.encodeSnapshot(session)
  var restored = try WorkspaceArchive.decodeSnapshot(bytes)
  #expect(restored.tab(privateTab) == nil)
  #expect(restored.tab(invalid)?.url == unavailable)
  #expect(restored.discardUnavailableExtensionPages { $0 == available })
  #expect(!restored.discardUnavailableExtensionPages { $0 == available })
  #expect(restored.tab(valid)?.url == available)
  #expect(restored.tab(valid)?.title == "Kept")
  #expect(restored.tab(invalid)?.url == nil)
  #expect(restored.reopenLast() == closed)
  #expect(restored.tab(closed)?.url == nil)
  #expect(restored.tab(closed)?.title == nil)

  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = SessionStore(directory: directory)
  try await store.save(session)
  guard case .restored(let unchecked) = try await store.load(allowExtensionPages: true),
    case .restored(let sanitized) = try await store.load()
  else {
    Issue.record("Expected the snapshot to load with or without extension pages")
    return
  }
  #expect(unchecked.tab(valid)?.url == available)
  #expect(sanitized.tab(valid)?.url == nil)
  #expect(sanitized.tab(invalid)?.url == nil)
  try await store.save(sanitized)
}

@Test(arguments: [false, true])
func portableWorkspacesOmitExtensionPages(closedOnly: Bool) throws {
  let extensionURL = try #require(URL(string: "webkit-extension://current.profile/options.html"))
  let webURL = try #require(URL(string: "https://example.test"))
  var session = BrowserSession()
  let webClosed = session.open(url: webURL)
  session.close(webClosed)
  let extensionClosed = session.open(url: extensionURL)
  session.update(extensionClosed, url: extensionURL, title: "Extension undo")
  session.close(extensionClosed)
  let open = session.open(url: closedOnly ? webURL : extensionURL)
  session.update(open, url: closedOnly ? webURL : extensionURL, title: "Selected page")

  let exported = try WorkspaceArchive.encode(session)
  let raw = String(decoding: exported, as: UTF8.self)
  #expect(!raw.contains("webkit-extension"))
  #expect(!raw.contains(extensionClosed.uuidString))
  #expect(!raw.contains("Extension undo"))
  let imported = try WorkspaceArchive.decode(exported)
  let olderExport = try WorkspaceArchive.encodeSnapshot(session)
  #expect(try WorkspaceArchive.decode(olderExport) == imported)
  #expect(try WorkspaceArchive.decodeSnapshot(olderExport) == session)
  #expect(imported.selectedID == open)
  #expect(imported.tab(open)?.url == (closedOnly ? webURL : nil))
  #expect(imported.tab(open)?.title == (closedOnly ? "Selected page" : nil))
  var reopened = imported
  let reopenedID = reopened.reopenLast()
  #expect(reopenedID == webClosed)
  #expect(reopened.tab(webClosed)?.url == webURL)
  #expect(!reopened.canReopen)
}

@Test
func portableImportOmitsExtensionPagesFromV1() throws {
  let open = UUID()
  let closed = UUID()
  let bytes = try JSONSerialization.data(withJSONObject: [
    "version": 1,
    "session": [
      "tabs": [["id": open.uuidString, "url": "webkit-extension:/options", "title": "Options"]],
      "selectedID": open.uuidString,
      "closed": [
        [
          "tab": ["id": closed.uuidString, "url": "webkit-extension://host:443/other"],
          "originalIndex": 0,
        ]
      ],
    ],
  ])
  let imported = try WorkspaceArchive.decode(bytes)
  #expect(imported.selectedID == open)
  #expect(imported.tab(open)?.url == nil)
  #expect(imported.tab(open)?.title == nil)
  #expect(!imported.canReopen)
}

@Test
func portableImportOmitsExtensionPinHomeButPreservesWebPage() throws {
  let space = UUID()
  let tab = UUID()
  let webURL = "https://example.test"
  let bytes = try JSONSerialization.data(withJSONObject: [
    "version": 2,
    "session": [
      "spaces": [
        [
          "id": space.uuidString, "name": "Personal", "groups": [], "selectedID": tab.uuidString,
          "tabs": [
            [
              "metadata": ["id": tab.uuidString, "url": webURL, "title": "Web page"],
              "home": "webkit-extension://current.profile/options",
            ]
          ],
        ]
      ],
      "selectedSpaceID": space.uuidString, "closed": [],
    ],
  ])
  let imported = try WorkspaceArchive.decode(bytes)
  #expect(imported.tab(tab)?.pin == nil)
  #expect(imported.tab(tab)?.url == URL(string: webURL))
  #expect(imported.tab(tab)?.title == "Web page")
}

@Test(arguments: [false, true])
func uninstallDiscardsOnlyMatchingExtensionFromPrimaryAndRecovery(backupOnly: Bool) async throws {
  let removed = try #require(URL(string: "webkit-extension://removed.profile/options.html"))
  let kept = try #require(URL(string: "webkit-extension://kept.profile/options.html"))
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = SessionStore(directory: directory)
  var session = BrowserSession()
  let closed = session.open(url: removed)
  session.update(closed, url: removed, title: "Closed Options")
  session.close(closed)
  let open = session.open(url: removed)
  session.update(open, url: removed, title: "Open Options")
  let other = session.open(url: kept)
  try await store.save(session)
  if backupOnly {
    session.discardUninstalledExtensionPages(host: "removed.profile")
    try await store.save(session)
  }
  try await store.save(session, uninstallingExtensionHost: "removed.profile")

  let primary = try await store.load(allowExtensionPages: true)
  try FileManager.default.removeItem(at: directory.appendingPathComponent("session.json"))
  let recovery = try await store.load(allowExtensionPages: true)
  guard case .restored(let restored) = primary, case .recovered(let recovered) = recovery else {
    Issue.record("Expected both the primary and the recovery snapshot")
    return
  }
  #expect(restored == recovered)
  #expect(restored.tab(open)?.url == nil)
  #expect(restored.tab(open)?.title == nil)
  #expect(restored.tab(other)?.url == kept)
  var reopened = recovered
  let reopenedID = reopened.reopenLast()
  #expect(reopenedID == closed)
  #expect(reopened.tab(closed)?.url == nil)
  #expect(reopened.tab(closed)?.title == nil)
}

@Test func uninstallScrubsInactiveWindowAndRecoveryWhilePreservingDamagedRecords() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = SessionStore(directory: directory)
  let options = try #require(URL(string: "webkit-extension://removed.profile/options.html"))
  let site = try #require(URL(string: "https://example.test/"))
  var session = BrowserSession()
  let tab = session.open(url: options)
  try await store.save(session)
  let inactive = try await store.createWindow(from: session)
  try await store.save(session, window: inactive)
  session.open(url: site)
  try await store.save(session, window: inactive)
  let bad = directory.appendingPathComponent("session.previous.json")
  let original = Data("damaged".utf8)
  try original.write(to: bad)
  await #expect(throws: SessionStoreError.corruptSnapshot) {
    try await store.discardUninstalledExtensionPages(host: "removed.profile")
  }
  #expect(try Data(contentsOf: bad) == original)
  guard
    case .restored(let saved) = try await store.load(window: inactive, allowExtensionPages: true)
  else {
    Issue.record("Missing inactive window")
    return
  }
  #expect(saved.tab(tab)?.url == nil)
  #expect(saved.tabs.last?.url == site)
  let primary = directory.appendingPathComponent("Windows/").appendingPathComponent(
    inactive.uuidString
  )
  .appendingPathComponent("session.json")
  try FileManager.default.removeItem(at: primary)
  guard
    case .recovered(let backup) = try await store.load(window: inactive, allowExtensionPages: true)
  else {
    Issue.record("Missing recovery snapshot")
    return
  }
  #expect(backup.tab(tab)?.url == nil)
  #expect(backup.tabs.count == 1)
}

@Test(arguments: [
  "webkit-extension:/options.html",
  "webkit-extension://credentials@current.profile/options.html",
  "webkit-extension://current.profile:443/options.html",
  "file:///options.html",
])
func extensionArchiveOptInRejectsMalformedAddresses(_ address: String) throws {
  var session = BrowserSession()
  let url = try #require(URL(string: address))
  session.open(url: url)
  let bytes = try WorkspaceArchive.encodeSnapshot(session)
  #expect(throws: SessionStoreError.corruptSnapshot) {
    try WorkspaceArchive.decodeSnapshot(bytes)
  }
}
