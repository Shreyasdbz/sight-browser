// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import XCTest
import os

@testable import Sight

final class WorkspaceLocationTests: XCTestCase {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  private func preferences() -> UserDefaults {
    let name = "SightTests.Workspace." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return defaults
  }

  func testCloudOnlyWritersAreRequestedTogetherAndRetriedWithoutPartialPublication() async throws {
    let files = FileManager.default
    let root = try directory()
    let state = try directory()
    let requests = OSAllocatedUnfairLock(initialState: [String]())
    let rejectFirst = OSAllocatedUnfairLock(initialState: true)
    let folder = try SharedProfileFolder(root: root, stateDirectory: state, requestDownload: { url in
      requests.withLock { $0.append(url.lastPathComponent) }
      let refused = rejectFirst.withLock { first in
        defer { first = false }
        return first
      }
      if refused { throw CocoaError(.fileReadNoPermission) }
    })
    func profile(_ session: BrowserSession, id: UUID? = nil) -> SharedProfile {
      SharedProfile(id: id, name: "Fixture", session: session, library: BrowsingLibrary())
    }
    var local = BrowserSession()
    _ = try await folder.prepare(profile(local))
    let writer = try DeviceProfileCheckpoint.writer(in: state)
    let own = root.appendingPathComponent("sight-profile-default-" + writer.uuidString + ".json")
    let before = try Data(contentsOf: own)
    local.createSpace("Offline edit")

    var peers: [(placeholder: URL, ready: URL, journal: Data)] = []
    for name in ["Books", "Recipes", "Travel"] {
      let id = UUID()
      let filename = "sight-profile-default-" + id.uuidString + ".json"
      let placeholder = root.appendingPathComponent("." + filename + ".icloud")
      try Data().write(to: placeholder)
      var remote = BrowserSession()
      remote.createSpace(name)
      let journal = try ProfileJournal(importing: profile(remote), writer: id)
      peers.append((placeholder, root.appendingPathComponent(filename), try journal.encode()))
    }

    do {
      _ = try await folder.prepare(profile(local))
      XCTFail("The download request failed")
    } catch let error as CocoaError {
      XCTAssertEqual(error.code, .fileReadNoPermission)
    } catch { XCTFail("Expected the provider failure, got \(error)") }
    let all = peers.map { $0.placeholder.lastPathComponent }.sorted()
    XCTAssertEqual(requests.withLock { $0.sorted() }, all)
    XCTAssertEqual(try Data(contentsOf: own), before)
    requests.withLock { $0.removeAll() }
    do {
      _ = try await folder.prepare(profile(local))
      XCTFail("The profile still has pending writers")
    } catch SharedProfileFolder.FolderError.awaitingDownload {}
    XCTAssertEqual(requests.withLock { $0.sorted() }, all)
    XCTAssertEqual(try Data(contentsOf: own), before)

    let sibling = profile(BrowserSession(), id: UUID())
    let received = try await folder.prepare(sibling)
    XCTAssertEqual(received, sibling)
    func finishDownload(_ peer: (placeholder: URL, ready: URL, journal: Data)) throws {
      try peer.journal.write(to: peer.ready)
      try files.removeItem(at: peer.placeholder)
    }
    try finishDownload(peers[0])
    requests.withLock { $0.removeAll() }
    do {
      _ = try await folder.prepare(profile(local))
      XCTFail("One downloaded writer cannot establish the complete profile")
    } catch SharedProfileFolder.FolderError.awaitingDownload {}
    XCTAssertEqual(requests.withLock { $0.sorted() }, peers.dropFirst().map { $0.placeholder.lastPathComponent }.sorted())
    XCTAssertEqual(try Data(contentsOf: own), before)
    let cached = try await folder.cachedProfile(for: profile(local))
    XCTAssertEqual(cached, profile(local))
    for peer in peers.dropFirst() { try finishDownload(peer) }
    let merged = try await folder.prepare(profile(local))
    XCTAssertEqual(Set(merged.spaces.map(\.name)), ["Personal", "Offline edit", "Books", "Recipes", "Travel"])
  }

  func testPendingIndexRequestsStopOnCancellationAndResumeFromTheSameBaseline() async throws {
    let root = try directory()
    let local = try directory()
    let attempts = OSAllocatedUnfairLock(initialState: [URL]())
    let cancel = OSAllocatedUnfairLock(initialState: true)
    let folder = try SharedProfileFolder(root: root, stateDirectory: local, requestDownload: { url in
      attempts.withLock { $0.append(url) }
      if cancel.withLock({ $0 }) { withUnsafeCurrentTask { $0?.cancel() } }
    })
    let index = try SharedWorkspaceIndex(profileOrder: [nil], appearance: .init())
    let writer = try DeviceProfileCheckpoint.writer(in: local)
    let own = root.appendingPathComponent("sight-index-" + writer.uuidString + ".json")
    _ = try await folder.prepareIndex(index, joiningFrom: nil, online: true)
    let before = try Data(contentsOf: own)
    let peer = UUID()
    let stem = ".sight-index-" + peer.uuidString
    let names = [stem + ".json.icloud", stem + " (conflicted copy).json.icloud"]
    let items = names.map { root.appendingPathComponent($0) }
    for item in items { try Data().write(to: item) }

    let cancelled = Task { try await folder.prepareIndex(index, joiningFrom: nil, online: true) }
    do {
      _ = try await cancelled.value
      XCTFail("Expected a cancelled provider scan")
    } catch is CancellationError {}
    XCTAssertEqual(attempts.withLock { $0.count }, 1)
    XCTAssertEqual(try Data(contentsOf: own), before)
    attempts.withLock { $0.removeAll() }
    cancel.withLock { $0 = false }
    do {
      _ = try await folder.prepareIndex(index, joiningFrom: nil, online: true)
      XCTFail("Both index files still need downloading")
    } catch SharedProfileFolder.FolderError.awaitingDownload {}
    XCTAssertEqual(attempts.withLock { Set($0.map(\.lastPathComponent)) }, Set(names))
    XCTAssertEqual(try Data(contentsOf: own), before)
    let remote = try SharedWorkspaceIndex(profileOrder: [nil], appearance: .init(layout: .vertical))
    var journal = WorkspaceIndexJournal(index, writer: peer)
    try journal.record(remote, since: index, writer: peer)
    for item in items {
      let name = String(item.lastPathComponent.dropFirst().dropLast(".icloud".count))
      try journal.encode().write(to: root.appendingPathComponent(name))
      try FileManager.default.removeItem(at: item)
    }
    let merged = try await folder.prepareIndex(index, joiningFrom: nil, online: true)
    XCTAssertEqual(merged, remote)
  }

  func testDriveBindingSurvivesRestartAndRejectsAChangedAccountOrReplacedFolder() async throws {
    let parent = try directory()
    let drive = parent.appendingPathComponent("Drive", isDirectory: true)
    let local = parent.appendingPathComponent("Local", isDirectory: true)
    try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
    func locations(_ account: String?) -> WorkspaceLocation {
      WorkspaceLocation(local: local) {
        account.map { WorkspaceLocation.CloudDrive(url: drive, account: $0 as NSString) }
      }
    }
    let unavailable = try await locations(nil).resolve()
    XCTAssertNil(unavailable)
    let first = try await locations("A").resolve()
    let target = try XCTUnwrap(first)
    XCTAssertEqual(target.url.lastPathComponent, "Sight")
    XCTAssertFalse(target.custom)
    XCTAssertNil(target.unavailable)
    let restored = try await locations("A").resolve()
    XCTAssertEqual(restored?.generation, target.generation)
    let reconfirmed = try await locations("A").choose(target.url)
    XCTAssertEqual(reconfirmed.generation, target.generation)
    let reset = try await locations("A").useCloud()
    XCTAssertEqual(reset.generation, target.generation)
    let offline = try await locations(nil).resolve()
    XCTAssertEqual(offline?.unavailable, .needsDrive)
    let other = try await locations("B").resolve()
    XCTAssertEqual(other?.unavailable, .differentAccount)
    let previous = drive.appendingPathComponent("Old Sight")
    try FileManager.default.moveItem(at: target.url, to: previous)
    let missing = try await locations("A").resolve()
    XCTAssertEqual(missing?.unavailable, .missingFolder)
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.url.path))
    try FileManager.default.createDirectory(at: target.url, withIntermediateDirectories: true)
    let replaced = try await locations("A").resolve()
    XCTAssertEqual(replaced?.unavailable, .differentDirectory)
    let replacement = try await locations("B").useCloud()
    XCTAssertNotEqual(replacement.generation, target.generation)
    XCTAssertNil(replacement.unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: previous.path))
    let manual = try directory()
    let chosen = try await locations("B").choose(manual)
    XCTAssertTrue(chosen.custom)
    let same = try await locations("B").choose(manual)
    XCTAssertEqual(same.generation, chosen.generation)
    let recovered = try await locations(nil).resolve()
    XCTAssertEqual(recovered?.generation, chosen.generation)
    XCTAssertEqual(recovered?.url.path, manual.resolvingSymlinksInPath().path)
    do {
      _ = try await locations(nil).choose(parent)
      XCTFail("The provider root cannot contain local session files")
    } catch WorkspaceLocation.LocationError.localStorageOverlap {}
    let unchanged = try await locations(nil).resolve()
    XCTAssertEqual(unchanged?.generation, chosen.generation)
  }

  func testCachedDriveWithoutIdentityKeepsTheExistingLocalSelection() async throws {
    let drive = try directory()
    let local = try directory()
    let folder = try directory()
    let child = drive.appendingPathComponent("Research", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    let location = WorkspaceLocation(local: local) {
      WorkspaceLocation.CloudDrive(url: drive, account: nil)
    }
    let automatic = try await location.resolve()
    XCTAssertNil(automatic)
    let chosen = try await location.choose(folder)
    for target in [drive, child] {
      do {
        _ = try await location.choose(target)
        XCTFail("A cached Drive needs a current account")
      } catch WorkspaceLocation.LocationError.needsDrive {}
    }
    do {
      _ = try await location.useCloud()
      XCTFail("An explicit switch needs an available Drive")
    } catch WorkspaceLocation.LocationError.needsDrive {}
    let restored = try await location.resolve()
    XCTAssertEqual(restored?.generation, chosen.generation)
    XCTAssertNil(restored?.unavailable)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.path), ["Research"])
  }

  func testExistingUnboundDriveSelectionWaitsForExplicitAccountConfirmation() async throws {
    let drive = try directory()
    let selected = drive.appendingPathComponent("Workspace", isDirectory: true)
    try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
    let local = try directory()
    // Older builds stored a manual selection without an account when Drive was signed out.
    let previous = try await WorkspaceLocation(local: local, cloud: { nil }).choose(selected)
    let location = WorkspaceLocation(local: local) {
      WorkspaceLocation.CloudDrive(url: drive, account: "Returned account" as NSString)
    }
    let restored = try await location.resolve()
    XCTAssertEqual(restored?.unavailable, .differentAccount)
    let held = try XCTUnwrap(restored)
    let profile = SharedProfile(
      id: nil, name: "Default", session: BrowserSession(), library: BrowsingLibrary())
    do {
      _ = try await held.folder.prepare(profile)
      XCTFail("An unconfirmed selection must reject publication")
    } catch WorkspaceLocation.LocationError.differentAccount {}
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: selected.path).isEmpty)
    let confirmed = try await location.choose(selected)
    XCTAssertNil(confirmed.unavailable)
    XCTAssertNotEqual(confirmed.generation, previous.generation)
    _ = try await confirmed.folder.prepare(profile)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: selected.path).count, 1)
  }

  func testMovingLocalWorkspaceIntoDriveRequiresReselection() async throws {
    let parent = try directory()
    let source = parent.appendingPathComponent("Workspace", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    let drive = try directory()
    let location = WorkspaceLocation(local: try directory()) {
      WorkspaceLocation.CloudDrive(url: drive, account: "A" as NSString)
    }
    let original = try await location.choose(source)
    let moved = drive.appendingPathComponent("Workspace", isDirectory: true)
    try FileManager.default.moveItem(at: source, to: moved)
    let restored = try await location.resolve()
    let held = try XCTUnwrap(restored)
    XCTAssertEqual(held.unavailable, .differentAccount)
    XCTAssertEqual(held.url, moved.resolvingSymlinksInPath())
    let confirmed = try await location.choose(moved)
    XCTAssertNotEqual(confirmed.generation, original.generation)
    XCTAssertNil(confirmed.unavailable)
  }

  func testDriveIsRecheckedBeforeUsingAnAlreadyResolvedFolder() async throws {
    let drive = try directory()
    let local = try directory()
    let marker = local.appendingPathComponent("simulated-account")
    func setAccount(_ account: String) throws {
      try Data(account.utf8).write(to: marker, options: .atomic)
    }
    try setAccount("A")
    let location = WorkspaceLocation(local: local) {
      guard let token = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
      return WorkspaceLocation.CloudDrive(url: drive, account: token as NSString)
    }
    let target = try await location.useCloud()
    try setAccount("B")
    let profile = SharedProfile(
      id: nil, name: "Default", session: BrowserSession(), library: BrowsingLibrary())
    do {
      _ = try await target.folder.prepare(profile)
      XCTFail("A resolved folder cannot publish under a different account")
    } catch WorkspaceLocation.LocationError.differentAccount {}
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.url.path).isEmpty)
    let rebound = try await location.useCloud()
    XCTAssertNotEqual(target.generation, rebound.generation)
  }

  func testFirstExchangePreservesAnEditMadeAfterSelectingAnExistingWorkspace() async throws {
    let root = try directory()
    let peer = try SharedProfileFolder(root: root, stateDirectory: directory())
    let local = try directory()
    var session = BrowserSession()
    func snapshot() -> SharedProfile {
      SharedProfile(id: nil, name: "Default", session: session, library: BrowsingLibrary())
    }
    let initial = snapshot()
    _ = try await WorkspaceLocation(local: local, cloud: { nil }).choose(root, joiningFrom: [initial])
    session.renameSpace(session.selectedSpaceID, to: "Already shared")
    _ = try await peer.prepare(snapshot())
    session.renameSpace(session.selectedSpaceID, to: "Edited during selection")
    let restored = try await WorkspaceLocation(local: local, cloud: { nil }).resolve()
    let joining = try XCTUnwrap(restored).folder
    let merged = try await joining.prepare(snapshot())
    XCTAssertEqual(merged.spaces.first?.name, "Edited during selection")
  }

  @MainActor
  func testJoiningFolderPreservesLaterEditsToOtherOpenAndInactiveProfiles() async throws {
    try await checkProfileEditsDuringJoin(automatic: false)
  }

  @MainActor
  func testDefaultDriveStagesOtherProfilesBeforeItsFirstExchange() async throws {
    try await checkProfileEditsDuringJoin(automatic: true)
  }

  @MainActor
  func testPreviouslyBoundFolderStagesMissingProfilesDuringStartup() async throws {
    try await checkProfileEditsDuringJoin(automatic: false, legacy: true)
  }

  @MainActor
  private func checkProfileEditsDuringJoin(automatic: Bool, legacy: Bool = false) async throws {
    let local = try directory()
    let defaults = preferences()
    let storage = DeviceProfileStorage(directory: local, defaults: defaults)
    let primary = BrowserController(deviceStorage: storage, windowID: nil)
    await primary.start()
    await primary.createProfile("Filed")
    let inactive = try XCTUnwrap(primary.profile.id)
    let personal = primary.session.selectedSpaceID
    let localTab = try XCTUnwrap(primary.session.selectedID)
    await primary.selectProfile(nil)
    let window = try await storage.stores(for: nil).session.createWindow(from: primary.session)
    let second = BrowserController(deviceStorage: storage, windowID: window)
    await second.start()
    await second.createProfile("Open")
    let active = try XCTUnwrap(second.profile.id)
    let home = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    second.addressText = home.absoluteString
    XCTAssertTrue(second.submitAddress())
    try await waitFor { second.status.committedURL == home && !second.status.isLoading }
    second.bookmarkSelected()
    let bookmark = try XCTUnwrap(second.library.bookmarks.first)
    let openOnly = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/second.html?local-window-only"))
    second.addressText = openOnly.absoluteString
    XCTAssertTrue(second.submitAddress())
    try await waitFor { second.status.committedURL == openOnly && !second.status.isLoading }
    let secondTab = try XCTUnwrap(second.session.selectedID)
    let drive = try directory()
    let root = drive.appendingPathComponent("Sight", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let peer = try SharedProfileFolder(root: root, stateDirectory: directory())
    var remote = BrowserSession()
    remote.renameSpace(personal, to: "Peer Space")
    var library = BrowsingLibrary()
    library.bookmark(home, title: "Peer bookmark", isPrivate: false)
    for id in [inactive, active] {
      _ = try await peer.prepare(SharedProfile(id: id, name: "Peer name", session: remote, library: library))
    }

    let location = WorkspaceLocation(local: local) {
      automatic ? WorkspaceLocation.CloudDrive(url: drive, account: "QA" as NSString) : nil
    }
    if legacy {
      let old = try await location.choose(root, joiningFrom: [primary.currentSharedProfile])
      // Delay both named scopes at the provider, as when a Mac starts before Drive downloads them.
      let placeholders = [inactive, active].map { root.appendingPathComponent(".sight-profile-\($0)-pending.json.icloud") }
      for url in placeholders { try Data().write(to: url) }
      let resumed = WorkspaceSync(browser: primary, locations: location)
      resumed.start()
      let directory = await old.folder.stateDirectory
      try await waitFor {
        [inactive, active].allSatisfy { !DeviceProfileCheckpoint.needsJoin($0, in: directory) }
      }
      resumed.stop()
      for url in placeholders { try FileManager.default.removeItem(at: url) }
    } else if automatic {
      let selected = try await location.resolve(
        joiningFrom: WorkspaceJoin(browser: primary), index: primary.workspaceIndex())
      XCTAssertEqual(selected?.custom, false)
    } else {
      let joining = WorkspaceSync(browser: primary, locations: location)
      await joining.select(root)
      XCTAssertNil(joining.selectionError)
    }
    second.removeLibraryPage(bookmark, from: .bookmarks)
    second.renameSpace(personal, to: "Edited in second window")
    await primary.selectProfile(inactive)
    try primary.renameProfile(inactive, to: "Renamed after choosing folder")
    await primary.flush()
    await second.flush()

    // Restart before the first exchange. The two profiles now sync from their saved sessions.
    let restored = BrowserController(sessionDirectory: local, profileDefaults: defaults)
    await restored.start()
    await restored.selectProfile(nil)
    let rebound = try await location.resolve()
    let folder = try XCTUnwrap(rebound).folder
    let files = try await folder.list()
    for id in [inactive, active] {
      let saved = try await restored.synchronizeInactiveProfile(id, with: folder, listing: files)
      XCTAssertTrue(saved)
    }
    await restored.selectProfile(inactive)
    XCTAssertEqual(restored.profile.name, "Renamed after choosing folder")
    XCTAssertEqual(restored.session.selectedSpace.name, "Peer Space")
    XCTAssertEqual(restored.session.selectedID, localTab)
    XCTAssertEqual(restored.library.bookmarks.first?.url, home)
    await restored.selectProfile(active)
    XCTAssertEqual(restored.session.selectedSpace.name, "Edited in second window")
    XCTAssertEqual(restored.profile.name, "Peer name")
    XCTAssertTrue(restored.library.bookmarks.isEmpty)
    let peerOffer = try await peer.prepare(SharedProfile(id: active, name: "Peer name", session: remote, library: library))
    XCTAssertTrue(peerOffer.bookmarks.isEmpty)
    XCTAssertEqual(peerOffer.spaces.first?.name, "Edited in second window")
    let localWindow = try await restored.deviceStorage.stores(for: active).session.load(window: window)
    guard case .restored(let kept) = localWindow else { return XCTFail("Expected the second window to restore") }
    XCTAssertEqual(kept.selectedID, secondTab)
    XCTAssertEqual(kept.tab(secondTab)?.url, openOnly)
    for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
      let bytes = try Data(contentsOf: url)
      XCTAssertNil(bytes.range(of: Data("local-window-only".utf8)))
      XCTAssertNil(bytes.range(of: Data(secondTab.uuidString.utf8)))
    }
    await restored.flush()
  }

  @MainActor
  private func waitFor(
    file: StaticString = #filePath, line: UInt = #line, _ condition: () async throws -> Bool
  )
    async throws
  {
    let deadline = ContinuousClock.now + .seconds(10)
    repeat {
      if try await condition() { return }
      try await Task.sleep(for: .milliseconds(35))
    } while ContinuousClock.now < deadline
    XCTFail("Workspace condition did not arrive", file: file, line: line)
  }

  @MainActor
  func testAutomaticExchangeAndQuitDuringDebounceKeepOrdinaryTabsLocal() async throws {
    let root = try directory()
    let aDefaults = preferences()
    let bDefaults = preferences()
    let aDir = try directory()
    let bDir = try directory()
    func device(_ local: URL) async -> (BrowserController, WorkspaceSync) {
      let host = BrowserController(
        sessionDirectory: local, profileDefaults: local == aDir ? aDefaults : bDefaults)
      await host.start()
      let sync = WorkspaceSync(
        browser: host, locations: WorkspaceLocation(local: local, cloud: { nil }))
      sync.start()
      return (host, sync)
    }
    let (a, first) = await device(aDir)
    let (b, second) = await device(bDir)
    defer {
      first.stop()
      second.stop()
    }
    await first.select(root)
    await second.select(root)
    let aTab = try XCTUnwrap(a.session.selectedID)
    let bTab = try XCTUnwrap(b.session.selectedID)
    let personal = a.session.selectedSpaceID
    a.renameSpace(personal, to: "Research")
    try await waitFor { b.session.selectedSpace.name == "Research" }
    XCTAssertEqual(b.session.selectedID, bTab)
    XCTAssertNil(b.session.tab(aTab))
    // Quit before the coalesced provider exchange. Only the normal local stores need draining.
    a.renameSpace(personal, to: "Before quit")
    first.stop()
    await a.flush()
    let (restarted, resumed) = await device(aDir)
    defer { resumed.stop() }
    try await waitFor { b.session.selectedSpace.name == "Before quit" }
    XCTAssertEqual(restarted.session.selectedID, aTab)
    XCTAssertNil(restarted.session.tab(bTab))
    XCTAssertEqual(resumed.path, root.resolvingSymlinksInPath().path)
    let switched = try directory()
    await resumed.select(switched)
    restarted.renameSpace(personal, to: "Different workspace")
    try await waitFor { resumed.status == "Saved to the workspace folder." }
    let files = try FileManager.default.contentsOfDirectory(
      at: switched, includingPropertiesForKeys: nil)
    let file = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("sight-profile-") })
    let journal = try ProfileJournal.decode(Data(contentsOf: file), for: nil)
    XCTAssertEqual(try journal.resolved().spaces.first?.name, "Different workspace")
    XCTAssertEqual(b.session.selectedSpace.name, "Before quit")
    await restarted.flush()
    await b.flush()
  }
  @MainActor
  func testInactiveProfileTransfersAndOpensOfflineOnAFreshDevice() async throws {
    let root = try directory()
    let aDir = try directory()
    let bDir = try directory()
    let bDefaults = preferences()
    let a = BrowserController(sessionDirectory: aDir, profileDefaults: preferences())
    let b = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    await a.start()
    await b.start()
    await a.createProfile("Fieldwork")
    let id = try XCTUnwrap(a.profile.id)
    let sourceTab = try XCTUnwrap(a.session.selectedID)
    a.renameSpace(a.session.selectedSpaceID, to: "Survey")
    await a.selectProfile(nil)
    let source = LocalProfileStores(
      directory: aDir.appendingPathComponent("Profiles").appendingPathComponent(id.uuidString))
    let original = try await source.load()
    var session = original.session
    let home = try XCTUnwrap(URL(string: "https://fieldwork.example/guide"))
    let pin = session.open(url: home)
    session.pinTab(pin)
    session.select(sourceTab)
    try await source.session.save(session)
    var library = original.library
    library.bookmark(home, title: "Guide", isPrivate: false)
    try await source.library.save(library)

    let first = WorkspaceSync(browser: a, locations: WorkspaceLocation(local: aDir, cloud: { nil }))
    let second = WorkspaceSync(
      browser: b, locations: WorkspaceLocation(local: bDir, cloud: { nil }))
    first.start()
    second.start()
    defer {
      first.stop()
      second.stop()
    }
    b.openTab()
    await b.flush()
    let bTab = b.session.selectedID
    let realized = b.realizedPageCount
    await second.select(root)
    await first.select(root)
    try await waitFor { b.profiles.contains { $0.id == id && $0.name == "Fieldwork" } }
    XCTAssertNil(a.profile.id)
    XCTAssertNil(b.profile.id)
    XCTAssertEqual(b.session.selectedID, bTab)
    XCTAssertEqual(b.realizedPageCount, realized)
    XCTAssertTrue(b.library.bookmarks.isEmpty)
    XCTAssertEqual(b.session.selectedSpace.name, "Personal")
    first.stop()
    second.stop()
    await b.flush()
    // A fresh controller has no provider connection when the profile is opened.
    let offline = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    await offline.start()
    await offline.selectProfile(id)
    XCTAssertEqual(offline.profile.name, "Fieldwork")
    XCTAssertEqual(offline.session.selectedSpace.name, "Survey")
    XCTAssertTrue(offline.session.tab(pin)?.isUnopenedPin == true)
    XCTAssertEqual(offline.session.tab(pin)?.pin?.home, home)
    XCTAssertNil(offline.session.tab(sourceTab))
    XCTAssertEqual(offline.library.bookmarks.first?.url, home)
    offline.renameSpace(offline.session.selectedSpaceID, to: "Winter survey")
    await offline.selectProfile(nil)
    let otherBookmark = try XCTUnwrap(URL(string: "https://fieldwork.example/equipment"))
    library.bookmark(otherBookmark, title: "Equipment", isPrivate: false)
    try await source.library.save(library)
    let receiver = LocalProfileStores(
      directory: bDir.appendingPathComponent("Profiles").appendingPathComponent(id.uuidString))
    let resumed = WorkspaceSync(
      browser: offline, locations: WorkspaceLocation(local: bDir, cloud: { nil }))
    first.start()
    resumed.start()
    defer { resumed.stop() }
    try await waitFor {
      let sender = try await source.load()
      let restored = try await receiver.load()
      return sender.session.selectedSpace.name == "Winter survey"
        && restored.library.bookmarks.contains { $0.url == otherBookmark }
    }
    XCTAssertNil(a.profile.id)
    XCTAssertNil(offline.profile.id)
    XCTAssertEqual(offline.session.selectedID, bTab)
  }

  @MainActor
  func testDiscoverySkipsDamagedProfileAndImportsItsHealthySibling() async throws {
    let root = try directory()
    let local = try directory()
    let valid = UUID()
    let invalid = UUID()
    let journal = try SharedProfileFolder(root: root, stateDirectory: directory())
    let saved = SharedProfile(
      id: valid, name: "Healthy", session: BrowserSession(), library: BrowsingLibrary())
    _ = try await journal.prepare(saved)
    let imposter = root.appendingPathComponent(
      "sight-profile-" + invalid.uuidString + "-" + UUID().uuidString + ".json")
    let files = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil)
    try FileManager.default.copyItem(at: XCTUnwrap(files.first), to: imposter)
    let browser = BrowserController(sessionDirectory: local, profileDefaults: preferences())
    await browser.start()
    let sync = WorkspaceSync(
      browser: browser, locations: WorkspaceLocation(local: local, cloud: { nil }))
    sync.start()
    defer { sync.stop() }
    await sync.select(root)
    try await waitFor {
      browser.profiles.contains { $0.id == valid } && sync.status.contains("Some profiles")
    }
    XCTAssertFalse(browser.profiles.contains { $0.id == invalid })
    XCTAssertNil(browser.profile.id)
    let after = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil)
    XCTAssertEqual(
      after.map(\.lastPathComponent).filter { $0.contains(invalid.uuidString) },
      [imposter.lastPathComponent])
  }

  @MainActor
  func testActiveEditsKeepRetryingAnUnreadableSiblingUntilItIsImported() async throws {
    let root = try directory()
    let local = try directory()
    let browser = BrowserController(sessionDirectory: local, profileDefaults: preferences())
    await browser.start()
    let sync = WorkspaceSync(browser: browser, locations: WorkspaceLocation(local: local, cloud: { nil }))
    // Drive individual passes without the filesystem watcher or the periodic retry scheduling another.
    defer { sync.stop() }
    await sync.select(root)
    let id = UUID()
    let writer = UUID()
    let item = root.appendingPathComponent("sight-profile-\(id)-\(writer).json")
    try Data("incomplete".utf8).write(to: item)
    await sync.exchange(force: true)
    XCTAssertEqual(sync.status, "Some profiles couldn’t sync. Sight will retry.")

    let space = browser.session.selectedSpaceID
    browser.renameSpace(space, to: "Field notes")
    await sync.exchange(force: false)
    XCTAssertEqual(sync.status, "Some profiles couldn’t sync. Sight will retry.")
    XCTAssertFalse(browser.profiles.contains { $0.id == id })
    let localWriter = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasPrefix("sight-profile-default-") })
    let published = try ProfileJournal.decode(Data(contentsOf: localWriter), for: nil).resolved()
    XCTAssertEqual(published.spaces.first { $0.id == space }?.name, "Field notes")

    let peer = SharedProfile(id: id, name: "Fieldwork", session: BrowserSession(), library: BrowsingLibrary())
    try ProfileJournal(importing: peer, writer: writer, peers: []).encode().write(to: item)
    await sync.exchange(force: false)
    XCTAssertTrue(browser.profiles.contains { $0.id == id && $0.name == "Fieldwork" })
    XCTAssertEqual(sync.status, "Saved to the workspace folder.")
    XCTAssertNil(browser.profile.id)
  }

  @MainActor
  func testSwitchDuringInactiveProviderReadPreservesNewActiveEdits() async throws {
    let root = try directory()
    let host = BrowserController(sessionDirectory: try directory(), profileDefaults: preferences())
    await host.start()
    await host.createProfile("Work")
    let id = try XCTUnwrap(host.profile.id)
    let peer = try SharedProfileFolder(root: root, stateDirectory: directory())
    var remote = BrowserSession()
    remote.renameSpace(remote.selectedSpaceID, to: "Remote")
    _ = try await peer.prepare(
      SharedProfile(id: id, name: "Work", session: remote, library: BrowsingLibrary()))
    await host.selectProfile(nil)
    let listing = try await peer.list()
    let read = expectation(description: "inactive exchange reached provider")
    let release = DispatchSemaphore(value: 0)
    // The verifier runs on the folder actor. Only its first call pauses.
    let firstCheck = OSAllocatedUnfairLock(initialState: true)
    let folder = try SharedProfileFolder(root: root, stateDirectory: directory(), verifyDirectory: {
      let shouldWait = firstCheck.withLock { pending in
        defer { pending = false }
        return pending
      }
      if shouldWait {
        read.fulfill()
        _ = release.wait(timeout: .now() + 8)
      }
    })
    let syncing = Task {
      try await host.synchronizeInactiveProfile(id, with: folder, listing: listing)
    }
    await fulfillment(of: [read], timeout: 4)
    await host.selectProfile(id)
    host.renameSpace(host.session.selectedSpaceID, to: "New active edit")
    release.signal()
    let committed = try await syncing.value
    XCTAssertFalse(committed)
    XCTAssertEqual(host.session.selectedSpace.name, "New active edit")
    let retried = try await host.synchronizeProfile(with: folder)
    XCTAssertTrue(retried)
    XCTAssertEqual(host.session.selectedSpace.name, "New active edit")
    await host.flush()
  }

  @MainActor
  func testSecondaryWindowProfileAndAppearanceEditsReachTheFolderThroughThePrimary() async throws {
    let local = try directory()
    let root = try directory()
    let defaults = preferences()
    let storage = DeviceProfileStorage(directory: local, defaults: defaults)
    let primary = BrowserController(deviceStorage: storage, windowID: nil)
    await primary.start()
    let page = URL(string: "http://127.0.0.1:8765/index.html")!
    primary.addressText = page.absoluteString
    XCTAssertTrue(primary.submitAddress())
    try await waitFor { primary.status.committedURL == page && !primary.status.isLoading }
    let originalTab = primary.session.selectedID
    let window = try await storage.stores(for: nil).session.createWindow(from: primary.session)
    let second = BrowserController(deviceStorage: storage, windowID: window)
    await second.start()
    let sync = WorkspaceSync(browser: primary, locations: WorkspaceLocation(local: local, cloud: { nil }))
    sync.start()
    defer { sync.stop() }
    await sync.select(root)
    try await waitFor { sync.status == "Saved to the workspace folder." }
    await second.createProfile("Research")
    let named = try XCTUnwrap(second.profile.id)
    XCTAssertNil(primary.profile.id)
    XCTAssertEqual(primary.session.selectedID, originalTab)
    XCTAssertEqual(primary.profiles.map(\.name), ["Default", "Research"])
    try second.renameProfile(named, to: "Fieldwork")
    try second.moveCurrentProfile(earlier: true)
    second.appearance.layout = .vertical
    second.appearance.autoHidesRail = true
    XCTAssertTrue(primary.appearance.zenMode)
    XCTAssertEqual(primary.profiles.map(\.name), ["Fieldwork", "Default"])
    XCTAssertNil(primary.availableProfileName("Fieldwork"))

    let expected = try second.workspaceIndex()
    try await waitFor {
      let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      guard let index = files.first(where: { $0.lastPathComponent.hasPrefix("sight-index-") }),
        let profile = files.first(where: { $0.lastPathComponent.hasPrefix("sight-profile-" + named.uuidString) })
      else { return false }
      return try WorkspaceIndexJournal.decode(Data(contentsOf: index)).resolved() == expected
        && ProfileJournal.decode(Data(contentsOf: profile), for: named).resolved().name == "Fieldwork"
    }
    let secondTab = second.session.selectedID
    await primary.selectProfile(named)
    try primary.renameProfile(named, to: "Sources")
    XCTAssertEqual(second.profile.name, "Sources")
    XCTAssertEqual(second.session.selectedID, secondTab)
    await primary.selectProfile(nil)
    XCTAssertEqual(primary.session.selectedID, originalTab)
    XCTAssertEqual(second.profile.id, named)
    sync.stop()
    await sync.flushLocalReceipt()
    let restored = BrowserController(sessionDirectory: local, profileDefaults: defaults)
    XCTAssertEqual(restored.profiles.map(\.name), ["Sources", "Default"])
    XCTAssertTrue(restored.appearance.zenMode)
  }

  @MainActor
  func testProfileSwitcherEditsConvergeAfterOfflineRenameAndReorder() async throws {
    let root = try directory()
    let aDir = try directory()
    let bDir = try directory()
    let aDefaults = preferences()
    let bDefaults = preferences()
    let a = BrowserController(sessionDirectory: aDir, profileDefaults: aDefaults)
    let b = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    await a.start()
    await b.start()
    await a.createProfile("Research")
    let id = try XCTUnwrap(a.profile.id)
    a.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(a.submitAddress())
    let aTab = try XCTUnwrap(a.session.selectedID)
    let aView = try XCTUnwrap(a.displayedView(for: aTab))
    let bTab = b.session.selectedID
    let first = WorkspaceSync(browser: a, locations: WorkspaceLocation(local: aDir, cloud: { nil }))
    let second = WorkspaceSync(browser: b, locations: WorkspaceLocation(local: bDir, cloud: { nil }))
    defer {
      first.stop()
      second.stop()
    }
    first.start()
    await first.select(root)
    second.start()
    await second.select(root)
    try await waitFor {
      b.profiles.map(\.id) == [nil, id] && first.status == "Saved to the workspace folder."
        && second.status == "Saved to the workspace folder."
    }
    first.stop()
    second.stop()
    await first.flushLocalReceipt()
    await second.flushLocalReceipt()
    try a.renameProfile(id, to: "Default")
    try a.renameProfile(id, to: "  ")
    XCTAssertEqual(a.profile.name, "Research")
    try a.renameProfile(id, to: "  Fieldwork  ")
    try b.moveCurrentProfile(earlier: false)
    try b.moveCurrentProfile(earlier: false)
    try b.renameProfile(id, to: "Wrong selection")
    XCTAssertEqual(b.profiles.map(\.id), [id, nil])
    first.start()
    second.start()
    try await waitFor {
      a.profiles.map(\.id) == [id, nil] && b.profiles.map(\.name) == ["Fieldwork", "Default"]
    }
    XCTAssertEqual(a.profile.id, id)
    XCTAssertEqual(a.profile.name, "Fieldwork")
    XCTAssertEqual(a.session.selectedID, aTab)
    XCTAssertTrue(a.displayedView(for: aTab) === aView)
    XCTAssertNil(b.profile.id)
    XCTAssertEqual(b.session.selectedID, bTab)
    let restored = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    XCTAssertEqual(restored.profiles.map(\.name), ["Fieldwork", "Default"])
    XCTAssertEqual(restored.profiles.map(\.id), [id, nil])
  }

  @MainActor
  func testPortableAppearanceAndProfileOrderConvergeWithoutSwitchingProfiles() async throws {
    let root = try directory()
    let aDir = try directory()
    let bDir = try directory()
    let aDefaults = preferences()
    let bDefaults = preferences()
    let a = BrowserController(sessionDirectory: aDir, profileDefaults: aDefaults)
    let b = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    await a.start()
    await b.start()
    await a.createProfile("Zoology")
    await a.createProfile("Archaeology")
    let order = a.profiles.map(\.id)
    a.appearance.layout = .vertical
    a.appearance.autoHidesRail = true
    let first = WorkspaceSync(browser: a, locations: WorkspaceLocation(local: aDir, cloud: { nil }))
    let second = WorkspaceSync(
      browser: b, locations: WorkspaceLocation(local: bDir, cloud: { nil }))
    first.start()
    defer {
      first.stop()
      second.stop()
    }
    await first.select(root)
    try await waitFor { first.status == "Saved to the workspace folder." }
    second.start()
    await second.select(root)
    try await waitFor {
      b.appearance.zenMode && b.profiles.map(\.id) == order
        && second.status == "Saved to the workspace folder."
    }
    XCTAssertNil(b.profile.id)
    let tab = b.session.selectedID
    first.stop()
    second.stop()
    await first.flushLocalReceipt()
    await second.flushLocalReceipt()
    a.appearance.showsBookmarks = false
    b.appearance.autoHidesRail = false
    b.appearance.expandsBookmarks = false
    // No provider event is needed to notice a settings change after reconnecting.
    first.start()
    second.start()
    try await waitFor {
      a.appearance.settings == b.appearance.settings && !b.appearance.showsBookmarks
        && !a.appearance.autoHidesRail && !a.appearance.expandsBookmarks
    }
    b.appearance.layout = .horizontal
    try await waitFor { a.appearance.layout == .horizontal }
    XCTAssertEqual(b.session.selectedID, tab)
    XCTAssertNil(b.profile.id)
    XCTAssertEqual(a.profile.id, order.last!)
    second.stop()
    await second.flushLocalReceipt()
    let restarted = BrowserController(sessionDirectory: bDir, profileDefaults: bDefaults)
    XCTAssertEqual(restarted.appearance.settings, b.appearance.settings)
    XCTAssertEqual(restarted.profiles.map(\.id), order)
  }

  func testIndexJoinAfterRelaunchAndCorruptProviderKeepTheUsersChoices() async throws {
    let root = try directory()
    let local = try directory()
    let remote = try SharedProfileFolder(root: root, stateDirectory: directory())
    let initial = try SharedWorkspaceIndex(profileOrder: [nil], appearance: .init())
    let shared = try SharedWorkspaceIndex(profileOrder: [nil], appearance: .init(layout: .vertical))
    _ = try await remote.prepareIndex(shared, joiningFrom: nil, online: true)
    _ = try await WorkspaceLocation(local: local, cloud: { nil }).choose(root, index: initial)
    let destination = try await WorkspaceLocation(local: local, cloud: { nil }).resolve()
    let folder = try XCTUnwrap(destination).folder
    let edited = try SharedWorkspaceIndex(
      profileOrder: [nil], appearance: .init(showsBookmarks: false))
    let offer = try await folder.prepareIndex(edited, joiningFrom: nil, online: true)
    let received = try XCTUnwrap(offer)
    XCTAssertEqual(received.appearance.layout, .vertical)
    XCTAssertFalse(received.appearance.showsBookmarks)
    try await folder.acknowledgeIndex(received)

    let invalid = root.appendingPathComponent("sight-index-broken.json")
    try Data("damaged".utf8).write(to: invalid)
    let after = try SharedWorkspaceIndex(
      profileOrder: [nil],
      appearance: .init(layout: .vertical, showsBookmarks: false, autoHidesRail: true))
    do {
      _ = try await folder.prepareIndex(after, joiningFrom: nil, online: true)
      XCTFail("A corrupt peer must stop index publication")
    } catch SessionStoreError.corruptSnapshot {}
    XCTAssertEqual(try Data(contentsOf: invalid), Data("damaged".utf8))
    let offline = try await folder.prepareIndex(after, joiningFrom: nil, online: false)
    XCTAssertEqual(offline, after)
    try FileManager.default.removeItem(at: invalid)
    _ = try await folder.prepareIndex(after, joiningFrom: nil, online: true)
    let peer = try await remote.prepareIndex(shared, joiningFrom: nil, online: true)
    XCTAssertEqual(peer, after)
  }

  @MainActor
  func testOrderMigratesTheOldProfileListAndWaitsForVerifiedProfiles() throws {
    let storage = preferences()
    let directory = try directory()
    let first = BrowserController.Profile(id: UUID(), name: "First")
    let second = BrowserController.Profile(id: UUID(), name: "Second")
    let missing = UUID()
    storage.set(try JSONEncoder().encode([first, second]), forKey: "local-profiles")
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: storage)
    XCTAssertEqual(browser.profiles.map(\.id), [nil, first.id, second.id])
    let offered = try SharedWorkspaceIndex(
      profileOrder: [second.id, missing, nil, first.id], appearance: .init())
    let actual = try browser.applyWorkspaceIndex(offered)
    XCTAssertEqual(actual.profileOrder, [second.id, nil, first.id])
    XCTAssertNil(browser.profile.id)
    let restored = BrowserController(sessionDirectory: directory, profileDefaults: storage)
    XCTAssertEqual(try restored.workspaceIndex(), actual)
  }

}
