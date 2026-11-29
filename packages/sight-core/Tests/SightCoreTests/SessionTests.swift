// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func tabsRetainIdentityAndSelectionWhileMovingAndClosing() {
  var session = BrowserSession()
  let first = session.open()
  let second = session.open(url: URL(string: "https://example.test/"))
  let third = session.open()
  session.select(first)
  session.move(first, to: 99)
  session.move(third, to: -3)
  #expect(session.tabs.map(\.id) == [third, second, first])
  #expect(session.selectedID == first)
  session.close(third)
  #expect(session.selectedID == first)
  session.close(first)
  #expect(session.selectedID == second)
  #expect(session.reopenLast() == first)
  #expect(session.tabs.map(\.id) == [second, first])
  #expect(session.selectedID == first)
  session.update(first, url: URL(string: "https://example.test/recovered"), title: "New title")
  #expect(session.tabs.last?.title == "New title")
  #expect(session.tabs.last?.url?.path == "/recovered")
  session.select(second)
  session.close(second)
  #expect(session.selectedID == first)
  session.close(first)
  #expect(session.selectedID == nil)
}

@Test func duplicateKeepsSourceSpaceAndSplitAndOpensAnOrdinaryTab() throws {
  var session = BrowserSession()
  let home = URL(string: "https://example.test/home")!
  let current = URL(string: "https://example.test/current#section")!
  let source = session.open(url: home)
  session.pinTab(source)
  session.update(source, url: current, title: "Current page")
  let other = session.open(url: home)
  let paired = session.pairSelected(with: source)
  #expect(paired)
  let split = session.activeSplit
  let space = session.selectedSpaceID
  let newSpace = session.createSpace("Other")
  let second = try #require(newSpace)
  session.selectSpace(second)
  let duplicate = session.duplicateTab(source)
  let copy = try #require(duplicate)
  #expect(session.selectedSpaceID == space)
  #expect(session.selectedID == copy.id)
  #expect(session.tabs.map(\.id) == [source, copy.id, other])
  #expect(copy.url == current && copy.title == "Current page")
  #expect(copy.pin == nil && session.tab(source)?.pin?.home == home)
  #expect(session.activeSplit == nil && session.selectedSpace.splits.first == split)
  let next = session.duplicateTab(copy.id)
  let nextID = try #require(next).id
  #expect(session.tabs.map(\.id) == [source, copy.id, nextID, other])
}

@Test func duplicatingAnUnopenedSharedPinKeepsTheCopyDeviceLocal() throws {
  var sender = BrowserSession()
  let home = URL(string: "https://shared.example.test/")!
  let pin = sender.open(url: home)
  sender.pinTab(pin)
  let shared = SharedProfile(id: nil, name: "Default", session: sender, library: BrowsingLibrary())
  var receiver = BrowserSession()
  var library = BrowsingLibrary()
  try shared.apply(to: nil, session: &receiver, library: &library)
  let duplicate = receiver.duplicateTab(pin)
  let copy = try #require(duplicate)
  #expect(receiver.tab(pin)?.isUnopenedPin == true)
  #expect(receiver.tabs.map(\.id) == [pin, copy.id])
  #expect(copy.url == home && copy.pin == nil)
  let outgoing = SharedProfile(id: nil, name: "Default", session: receiver, library: library)
  #expect(outgoing == shared)
}

@Test func duplicateRequiresAWebAddressAndInheritsPrivateMode() {
  var session = BrowserSession()
  for url in [
    nil, URL(string: "file:///fixture.md"), URL(string: "safari-web-extension://abc/options"),
    URL(string: "https://user:pass@example.test/"),
  ] {
    let id = session.open(url: url)
    let copy = session.duplicateTab(id)
    #expect(copy == nil && session.selectedID == id)
  }
  let local = session.openLocalDocument(named: "Fixture", isPrivate: false)
  let localCopy = session.duplicateTab(local)
  #expect(localCopy == nil)
  let privateTab = session.open(url: URL(string: "https://example.test/private"), isPrivate: true)
  let copy = session.duplicateTab(privateTab)
  #expect(copy?.isPrivate == true && copy?.isRestorable == false)
}

@Test func unknownIDsDoNotMutateState() {
  var session = BrowserSession()
  #expect(session.reopenLast() == nil)
  let id = session.open()
  let unknown = UUID()
  let before = session
  session.select(unknown)
  session.move(unknown, to: 1)
  session.update(unknown, url: nil, title: "Unreachable")
  session.close(unknown)
  session.duplicateTab(unknown)
  #expect(session == before)
  #expect(session.selectedID == id)
  #expect(!session.canReopen)
}

@Test func closeHistoryRetainsOnlyTheMostRecentTwentyTabs() {
  var session = BrowserSession()
  let ids = (0..<21).map { _ in session.open() }
  for id in ids { session.close(id) }
  #expect(session.canReopen)
  for id in ids.dropFirst().reversed() {
    #expect(session.reopenLast() == id)
  }
  #expect(session.reopenLast() == nil)
}

private struct StoreFixture {
  let directory: URL

  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  }

  var primary: URL { directory.appendingPathComponent("session.json") }
  var backup: URL { directory.appendingPathComponent("session.previous.json") }
  var store: SessionStore { SessionStore(directory: directory) }

  func clean() {
    try? FileManager.default.removeItem(at: directory)
  }
}

@Test func persistsOrderSelectionAndUndoAcrossStoreInstances() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  #expect(try await store.load() == .empty)
  var session = BrowserSession()
  let a = session.open()
  let b = session.open()
  let c = session.open()
  session.move(c, to: 0)
  session.close(b)
  session.select(a)
  try await store.save(session)
  guard case .restored(var restored) = try await disk.store.load() else {
    Issue.record("Expected a primary snapshot from the previous instance")
    return
  }
  #expect(restored == session)
  #expect(restored.tabs.map(\.id) == [c, a])
  #expect(restored.reopenLast() == b)
  #expect(restored.tabs.map(\.id) == [c, a, b])
}

@Test func privateTabsAndClosedPrivateHistoryNeverReachEitherSnapshot() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  var session = BrowserSession()
  let normal = session.open(url: URL(string: "https://example.test/public"))
  let closed = session.open(
    url: URL(string: "https://example.test/private-closed"), isPrivate: true)
  session.update(
    closed, url: URL(string: "https://example.test/private-closed"), title: "Private title")
  session.close(closed)
  #expect(!session.canReopen)
  let selected = session.open(
    url: URL(string: "https://example.test/private-open"), isPrivate: true)
  try await store.save(session)
  session.update(normal, url: URL(string: "https://example.test/updated"), title: "Public")
  try await store.save(session)
  for file in [disk.primary, disk.backup] {
    let bytes = try Data(contentsOf: file)
    let text = String(decoding: bytes, as: UTF8.self)
    #expect(!text.contains("private-"))
    #expect(!text.contains("Private title"))
    #expect(!text.contains(selected.uuidString))
    #expect(!text.contains(closed.uuidString))
  }
  guard case .restored(let loaded) = try await store.load() else {
    Issue.record("Expected a sanitized snapshot")
    return
  }
  #expect(loaded.tabs.map(\.id) == [normal])
  #expect(loaded.selectedID == normal)
  #expect(!loaded.canReopen)
  session.close(normal)
  try await store.save(session)
  guard case .restored(let noOpenTabs) = try await store.load() else {
    Issue.record("Expected a snapshot containing no open public tabs")
    return
  }
  #expect(noOpenTabs.tabs.isEmpty)
  #expect(noOpenTabs.selectedID == nil)
  #expect(noOpenTabs.canReopen)
}

@Test func recoversBackupAndProtectsCorruptOriginal() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  var prior = BrowserSession()
  prior.open()
  try await store.save(prior)
  var current = prior
  current.open()
  try await store.save(current)
  let corrupt = Data("not a snapshot".utf8)
  try corrupt.write(to: disk.primary)
  #expect(try await store.load() == .recovered(prior))
  await #expect(throws: SessionStoreError.corruptSnapshot) { try await store.save(current) }
  #expect(try Data(contentsOf: disk.primary) == corrupt)
  try FileManager.default.removeItem(at: disk.primary)
  #expect(try await store.load() == .recovered(prior))
  try await store.save(current)
  #expect(try await store.load() == .restored(current))
}

@Test(arguments: [0, 42])
func unsupportedSchemasArePreservedWithoutFallingBack(version: Int) async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  var session = BrowserSession()
  session.open()
  try await store.save(session)
  session.open()
  try await store.save(session)
  let unknown = Data("{\"version\":\(version),\"different\":true}".utf8)
  try unknown.write(to: disk.primary)
  await #expect(throws: SessionStoreError.unsupportedVersion(version)) { try await store.load() }
  await #expect(throws: SessionStoreError.unsupportedVersion(version)) {
    try await store.save(session)
  }
  #expect(try Data(contentsOf: disk.primary) == unknown)
}

@Test func invalidVersionOnePayloadIsRejectedWithoutBackup() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  let tab = #"{"id":"10000000-0000-0000-0000-000000000000"}"#
  let invalidBodies = [
    #"{"version":1}"#,
    #"{"version":1,"session":{"tabs":[\#(tab),\#(tab)],"closed":[]}}"#,
    #"{"version":1,"session":{"tabs":[],"selectedID":"10000000-0000-0000-0000-000000000000","closed":[]}}"#,
    #"{"version":1,"session":{"tabs":[],"closed":[{"tab":\#(tab),"originalIndex":-1}]}}"#,
  ]
  for body in invalidBodies {
    try Data(body.utf8).write(to: disk.primary)
    await #expect(throws: SessionStoreError.corruptSnapshot) { try await store.load() }
  }
}

private struct InterruptedWrite: Error {}

@Test func failedAtomicReplacementPreservesLastCommittedSession() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  var first = BrowserSession()
  first.open()
  try await disk.store.save(first)
  let original = try Data(contentsOf: disk.primary)
  var next = first
  next.open()
  let interrupted = SessionStore(directory: disk.directory) { data, url in
    if url.lastPathComponent == "session.json" { throw InterruptedWrite() }
    try data.write(to: url, options: .atomic)
  }
  await #expect(throws: InterruptedWrite.self) { try await interrupted.save(next) }
  #expect(try Data(contentsOf: disk.primary) == original)
  #expect(try await disk.store.load() == .restored(first))
}

@Test func unchangedMetadataLeavesPreviousVersionIntact() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  var original = BrowserSession()
  original.open()
  try await store.save(original)
  var current = original
  current.open()
  try await store.save(current)
  try await store.save(current)
  try FileManager.default.removeItem(at: disk.primary)
  #expect(try await store.load() == .recovered(original))
}

@Test func localDocumentIdentityLivesOnlyInTheOpenTab() throws {
  var session = BrowserSession()
  let page = session.open(url: URL(string: "https://example.test/"))
  let file = session.openLocalDocument(named: "synthetic.md", isPrivate: false)
  #expect(session.tab(file)?.title == "synthetic.md")
  let paired = session.pairSelected(with: page)
  #expect(paired)
  let snapshot = try WorkspaceArchive.encode(session)
  let restored = try WorkspaceArchive.decode(snapshot)
  #expect(restored.tabs.map(\.id) == [page])
  #expect(restored.selectedID == page)
  #expect(!String(decoding: snapshot, as: UTF8.self).contains("synthetic.md"))
  let secondPage = session.open(url: URL(string: "https://second.test/"))
  session.select(file)
  let added = session.addSplitTab(secondPage, beside: file)
  #expect(added)
  let withSplit = try WorkspaceArchive.decode(WorkspaceArchive.encode(session))
  #expect(Set(withSplit.selectedSpace.splits.flatMap(\.tabs)) == [page, secondPage])
  session.close(file)
  #expect(session.reopenLast() == nil)

  for privacy in [false, true] {
    let transient = session.openLocalDocument(named: "second.md", isPrivate: privacy)
    session.leaveLocalDocument(UUID())
    session.leaveLocalDocument(transient)
    #expect(session.tab(transient)?.title == nil)
    #expect(session.tab(transient)?.isRestorable == !privacy)
    #expect(session.tab(transient)?.isLocalDocument == false)
    session.close(transient)
    #expect(session.reopenLast() == (privacy ? nil : transient))
  }
}

@Test func localDocumentCanOccupyAnUnusedTabInTheSameMode() {
  var session = BrowserSession()
  let initial = session.open()
  let privateFile = session.openLocalDocument(
    named: "private.md", isPrivate: true, reusingEmptyTab: true)
  #expect(privateFile != initial)
  session.select(initial)
  let first = session.openLocalDocument(named: "first.md", isPrivate: false, reusingEmptyTab: true)
  #expect(first == initial)
  let second = session.openLocalDocument(
    named: "second.md", isPrivate: false, reusingEmptyTab: true)
  #expect(second != initial)
  #expect(session.tab(first)?.title == "first.md")
}

@Test func additionalWindowStartsInTheSameSpaceWithOnlySavedPinsAndOneRegularTab() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  let originalID = UUID()
  let legacy = """
    {"version":1,"session":{"tabs":[{"id":"\(originalID)","url":"https://legacy.test/"}],"closed":[],"selectedID":"\(originalID)"}}
    """
  try Data(legacy.utf8).write(to: disk.primary)
  #expect(try await store.additionalWindows().isEmpty)
  guard case .restored(var first) = try await store.load() else {
    throw SessionStoreError.corruptSnapshot
  }
  #expect(first.selectedID == originalID)
  let newSpace = first.createSpace("Work")
  let work = try #require(newSpace)
  first.selectSpace(work)
  let home = URL(string: "https://pin.test/home")!
  let pin = first.open(url: home)
  first.pinTab(pin)
  first.update(pin, url: URL(string: "https://navigated.test/"), title: "Current pin page")
  let ordinary = first.open(url: URL(string: "https://ordinary.test/"))
  let paired = first.pairSelected(with: pin)
  #expect(paired)
  let closed = first.open()
  first.close(closed)
  _ = first.openLocalDocument(named: "draft-fixture.md", isPrivate: false)
  first.open(url: URL(string: "https://private.test/"), isPrivate: true)
  let id = try await store.createWindow(from: first)
  #expect(try Data(contentsOf: disk.primary) == Data(legacy.utf8))
  let relaunched = disk.store
  #expect(try await relaunched.additionalWindows() == [id])
  guard case .restored(let second) = try await relaunched.load(window: id) else {
    throw SessionStoreError.corruptSnapshot
  }
  #expect(second.selectedSpaceID == work)
  #expect(second.spaces.map(\.id) == first.spaces.map(\.id))
  #expect(
    second.tabs.count == 2 && second.tab(pin)?.isUnopenedPin == true && second.tab(pin)?.url == home
  )
  let blank = try #require(second.selectedID.flatMap(second.tab))
  #expect(blank.pin == nil && blank.url == nil && !blank.isPrivate)
  #expect(second.activeSplit == nil && second.canReopen == false && second.tab(ordinary) == nil)
  let shared = SharedProfile(id: nil, name: "Default", session: second, library: BrowsingLibrary())
  #expect(
    shared == SharedProfile(id: nil, name: "Default", session: first, library: BrowsingLibrary()))
  let directory = disk.directory.appendingPathComponent("Windows/" + id.uuidString)
  let text = try String(
    contentsOf: directory.appendingPathComponent("session.json"), encoding: .utf8)
  for localOnly in [
    "legacy.test", "private.test", "draft-fixture", "navigated.test", "ordinary.test",
    closed.uuidString,
  ] {
    #expect(!text.contains(localOnly))
  }
}

@Test func concurrentWindowSavesAndLateWritesAfterClosePreserveSiblings() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  var primary = BrowserSession()
  primary.open()
  let first = try await store.createWindow(from: primary)
  let second = try await store.createWindow(from: primary)
  var sibling = BrowserSession()
  let chosen = sibling.open(url: URL(string: "https://second.test/"))
  sibling.open()
  sibling.select(chosen)
  let one = primary
  let two = sibling
  async let savePrimary: Void = store.save(one)
  async let saveFirst: Void = store.save(one, window: first)
  async let saveSecond: Void = store.save(two, window: second)
  _ = try await (savePrimary, saveFirst, saveSecond)
  #expect(try await store.load(window: second) == .restored(two))
  #expect(try await store.load(window: first) == .restored(one))
  #expect(
    try await store.additionalWindows() == [first, second].sorted { $0.uuidString < $1.uuidString })
  try await store.closeWindow(first)
  try await store.closeWindow(first)
  await #expect(throws: SessionStoreError.unknownWindow) {
    try await store.save(two, window: first)
  }
  await #expect(throws: SessionStoreError.unknownWindow) { try await store.load(window: first) }
  let reopened = disk.store
  #expect(try await reopened.additionalWindows() == [second])
  #expect(try await reopened.load() == .restored(one))
  #expect(try await reopened.load(window: second) == .restored(two))
}

@Test func failedWindowCreationOrReplacementDoesNotPublishPartialState() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  var primary = BrowserSession()
  primary.open(url: URL(string: "https://first.test/"))
  try await disk.store.save(primary)
  let accepted = try await disk.store.createWindow(from: primary)
  let before = try await disk.store.load(window: accepted)
  let failing = SessionStore(directory: disk.directory) { data, url in
    if url.lastPathComponent == "session.json" { throw InterruptedWrite() }
    try data.write(to: url, options: .atomic)
  }
  await #expect(throws: InterruptedWrite.self) { try await failing.createWindow(from: primary) }
  await #expect(throws: InterruptedWrite.self) { try await failing.save(primary, window: accepted) }
  let reopened = disk.store
  #expect(try await reopened.additionalWindows() == [accepted])
  #expect(try await reopened.load(window: accepted) == before)
  #expect(try await reopened.load() == .restored(primary))
  let root = disk.directory.appendingPathComponent("Windows")
  let active = root.appendingPathComponent(accepted.uuidString)
  try FileManager.default.removeItem(at: active.appendingPathComponent("session.json"))
  guard case .restored(let original) = before else { throw SessionStoreError.corruptSnapshot }
  #expect(try await reopened.load(window: accepted) == .recovered(original))
  // Simulate a crash between retirement and cleanup, and an interrupted first publication.
  let retired = root.appendingPathComponent("." + accepted.uuidString + ".closing")
  try FileManager.default.moveItem(at: active, to: retired)
  let staged = root.appendingPathComponent("." + UUID().uuidString + ".opening")
  try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
  let unrelated = root.appendingPathComponent(".notes")
  try Data().write(to: unrelated)
  #expect(try await reopened.additionalWindows().isEmpty)
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [".notes"])
}

@Test func damagedOrAliasedWindowCannotReplaceAnotherSnapshot() async throws {
  let disk = try StoreFixture()
  defer { disk.clean() }
  let store = disk.store
  let source = BrowserSession()
  let id = try await store.createWindow(from: source)
  let before = try await store.load(window: id)
  await #expect(throws: (any Error).self) { try await store.createWindow(from: source, id: id) }
  let root = disk.directory.appendingPathComponent("Windows")
  let active = root.appendingPathComponent(id.uuidString)
  let alias = UUID()
  try FileManager.default.createSymbolicLink(
    at: root.appendingPathComponent(alias.uuidString), withDestinationURL: active)
  #expect(try await store.additionalWindows() == [id])
  await #expect(throws: SessionStoreError.corruptSnapshot) {
    try await store.save(source, window: alias)
  }
  #expect(try await store.load(window: id) == before)
  try FileManager.default.removeItem(at: active.appendingPathComponent("session.json"))
  await #expect(throws: SessionStoreError.corruptSnapshot) { try await store.load(window: id) }
  await #expect(throws: SessionStoreError.corruptSnapshot) {
    try await store.save(source, window: id)
  }
}

@Test func secondaryCatalogUpdatesOnlySharedDefinitionsAndProtectsDamagedOriginal() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = SessionStore(directory: root)
  var source = BrowserSession()
  let pin = source.open(url: URL(string: "https://home.test/")!)
  source.pinTab(pin)
  let window = try await store.createWindow(from: source)
  #expect(try await store.primarySpaces() == nil)
  try await store.save(source, window: window, updatingPrimarySpaces: true)
  #expect(try await store.primarySpaces() == SpaceCatalog(source))
  guard case .restored(var original) = try await store.load() else {
    Issue.record("Missing original window")
    return
  }
  #expect(original.tab(pin)?.isUnopenedPin == true)
  let local = original.open(url: URL(string: "https://local.test/")!)
  try await store.save(original)
  source.renameSpace(source.selectedSpaceID, to: "Work")
  try await store.save(source, window: window, updatingPrimarySpaces: true)
  guard case .restored(let updated) = try await store.load() else {
    Issue.record("Missing updated window")
    return
  }
  #expect(updated.selectedID == local)
  #expect(updated.selectedSpace.name == "Work")
  try await store.save(source, window: window, updatingPrimarySpaces: true)
  let primary = root.appendingPathComponent("session.json")
  let corrupt = Data("damaged fixture".utf8)
  try corrupt.write(to: primary)
  let previousWindow = try await store.load(window: window)
  source.renameSpace(source.selectedSpaceID, to: "Uncommitted")
  await #expect(throws: SessionStoreError.corruptSnapshot) {
    try await store.save(source, window: window, updatingPrimarySpaces: true)
  }
  #expect(try await store.load(window: window) == previousWindow)
  #expect(try Data(contentsOf: primary) == corrupt)
}

@Test func firstOpeningCommitsOneBlankTabAndReopeningPreservesLaterWrites() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = SessionStore(directory: root)
  #expect(try await store.load() == .empty)
  guard case .restored(var first) = try await store.openPrimaryWindow() else {
    Issue.record("Missing first window")
    return
  }
  #expect(first.selectedID != nil && first.tabs.count == 1)
  #expect(try await store.load() == .restored(first))
  first.open(url: URL(string: "https://fixture.test/")!)
  try await store.save(first)
  #expect(try await store.openPrimaryWindow() == .restored(first))
}
