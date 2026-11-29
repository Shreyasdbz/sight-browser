// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import XCTest

@testable import Sight

final class WorkspaceLocationTests: XCTestCase {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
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
    _ = try await WorkspaceLocation(local: local, cloud: { nil }).choose(root, joiningFrom: initial)
    session.renameSpace(session.selectedSpaceID, to: "Already shared")
    _ = try await peer.prepare(snapshot())
    session.renameSpace(session.selectedSpaceID, to: "Edited during selection")
    let restored = try await WorkspaceLocation(local: local, cloud: { nil }).resolve()
    let joining = try XCTUnwrap(restored).folder
    let merged = try await joining.prepare(snapshot())
    XCTAssertEqual(merged.spaces.first?.name, "Edited during selection")
  }

  @MainActor
  private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool)
    async throws
  {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(35))
    }
    XCTAssertTrue(condition(), file: file, line: line)
  }

  @MainActor
  func testAutomaticExchangeAndQuitDuringDebounceKeepOrdinaryTabsLocal() async throws {
    let root = try directory()
    func device(_ local: URL) async -> (BrowserController, WorkspaceSync) {
      let host = BrowserController(sessionDirectory: local)
      await host.start()
      let sync = WorkspaceSync(
        browser: host, locations: WorkspaceLocation(local: local, cloud: { nil }))
      sync.start()
      return (host, sync)
    }
    let aDir = try directory()
    let bDir = try directory()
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
    let file = try XCTUnwrap(files.first { $0.pathExtension == "json" })
    let journal = try ProfileJournal.decode(Data(contentsOf: file), for: nil)
    XCTAssertEqual(try journal.resolved().spaces.first?.name, "Different workspace")
    XCTAssertEqual(b.session.selectedSpace.name, "Before quit")
    await restarted.flush()
    await b.flush()
  }
}
