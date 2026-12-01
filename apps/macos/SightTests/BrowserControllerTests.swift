// SPDX-License-Identifier: MPL-2.0
import Foundation
import PDFKit
import SightCore
import WebKit
import XCTest

@testable import Sight

extension XCTestCase {
  func removeProfileAfterTest(_ id: UUID) {
    addTeardownBlock { @MainActor in
      // WebKit can retain the network process briefly after the last view closes.
      for attempt in 0...20 {
        do {
          try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            WKWebsiteDataStore.remove(forIdentifier: id) { error in
              if let error { reply.resume(throwing: error) } else { reply.resume() }
            }
          }
          let remaining = await WKWebsiteDataStore.allDataStoreIdentifiers
          XCTAssertFalse(remaining.contains(id), "WebKit still lists the fixture’s named data store after removal")
          return
        } catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
  }
}

final class BrowserControllerTests: XCTestCase {
  @MainActor
  func testHostedSessionAndProfilePreferencesStayInTheirFixture() throws {
    let systemSession = URL.applicationSupportDirectory.appendingPathComponent("Sight/LocalSession", isDirectory: true)
    XCTAssertNotEqual(BrowserController.defaultSessionDirectory().standardizedFileURL, systemSession.standardizedFileURL)
    let root = temporaryDirectory()
    let first = root.appendingPathComponent("first/profile")
    let second = root.appendingPathComponent("second/profile")
    let a = DeviceProfileStorage(directory: first)
    let b = DeviceProfileStorage(directory: second)
    XCTAssertFalse(a.defaults === UserDefaults.standard)
    guard a.defaults !== UserDefaults.standard else { return }
    let key = UUID().uuidString
    defer { a.defaults.removeObject(forKey: key) }
    a.defaults.set(true, forKey: key)
    XCTAssertTrue(DeviceProfileStorage(directory: first).defaults.bool(forKey: key))
    XCTAssertFalse(b.defaults.bool(forKey: key))
  }

  @MainActor
  func testPaletteUpdatesPeerTabsAndRejectsStaleWindowChoices() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let roster = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    let source = try XCTUnwrap(roster.controller(for: roster.first))
    await roster.start(roster.first)
    let created = await roster.open(from: source)
    let windowID = try XCTUnwrap(created)
    let peer = try XCTUnwrap(roster.controller(for: windowID))
    await roster.start(windowID)
    let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
                          styleMask: .titled, backing: .buffered, defer: true)
    peer.browserWindow = native
    defer { native.orderOut(nil) }
    let tab = try XCTUnwrap(peer.session.selectedID)
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    peer.addressText = url.absoluteString
    XCTAssertTrue(peer.submitAddress())
    let loaded = await waitUntil { peer.status.committedURL == url && !peer.status.isLoading }
    XCTAssertTrue(loaded)
    peer.renameTab(tab, to: "Shared reference")
    source.togglePalette()
    let palette = try XCTUnwrap(source.palette)
    let choice = CommandPalette.Choice.match(.windowTab(window: windowID, tab: tab))
    palette.query = "reference"
    func expectRow(_ title: String?, line: UInt = #line) async {
      let reached = await waitUntil {
        !palette.searching && palette.rows.first(where: { $0.id == choice })?.title == title
      }
      XCTAssertTrue(reached, line: line)
    }
    await expectRow("Shared reference")
    peer.renameTab(tab, to: "Updated reference")
    await expectRow("Updated reference")
    peer.openPrivateTab()
    let hidden = peer.session.selectedID
    roster.activateTab(tab, in: windowID, from: source)
    XCTAssertEqual(peer.session.selectedID, hidden)
    await expectRow(nil)
    peer.selectTab(tab)
    await expectRow("Updated reference")
    await peer.createProfile("Other")
    removeProfileAfterTest(try XCTUnwrap(peer.profile.id))
    await expectRow(nil)
    await peer.selectProfile(nil)
    await expectRow("Updated reference")
    roster.close(windowID)
    await expectRow(nil)
    XCTAssertTrue(source.palette === palette)
    await roster.prepareToQuit()
  }

  @MainActor
  func testDragRequiresTheLiveSourceRowAndAnEligibleDestinationAtDrop() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let roster = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    let source = try XCTUnwrap(roster.controller(for: roster.first))
    await roster.start(roster.first)
    let id = try XCTUnwrap(source.session.selectedID)
    let created = await roster.open(from: source)
    let secondID = try XCTUnwrap(created)
    let target = try XCTUnwrap(roster.controller(for: secondID))
    await roster.start(secondID)
    let item = SidebarRowPayload(window: roster.first, profile: source.profile.id, space: source.session.selectedSpaceID,
                                 siblings: .tabs, row: .tab(id))
    XCTAssertNil(roster.dragSource(item, droppingInto: target))
    roster.beginDragging(item, from: target)
    XCTAssertNil(roster.draggedTab)
    roster.beginDragging(item, from: source)
    XCTAssertTrue(roster.dragSource(item, droppingInto: target) === source)
    XCTAssertNil(roster.dragSource(item, droppingInto: source))
    target.openPrivateTab()
    XCTAssertNil(roster.dragSource(item, droppingInto: target))
    target.closeSelected()
    await target.createProfile("Drag fixture")
    removeProfileAfterTest(try XCTUnwrap(target.profile.id))
    XCTAssertNil(roster.dragSource(item, droppingInto: target))
    await target.selectProfile(nil)
    source.createSpace("Other Space")
    XCTAssertNil(roster.dragSource(item))
    source.selectSpace(item.space)
    XCTAssertTrue(roster.dragSource(item) === source)
    roster.endDragging(item)
    XCTAssertNil(roster.dragSource(item))
    roster.beginDragging(item, from: source)
    roster.close(roster.first)
    XCTAssertNil(roster.draggedTab)
    XCTAssertNil(roster.dragSource(item, droppingInto: target))
    await roster.prepareToQuit()
  }

  @MainActor
  func testLiveTabMovesToExistingAndNewWindowsWithItsPageAndExtensionHandle() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let roster = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: true)
    let firstID = roster.first
    let first = try XCTUnwrap(roster.controller(for: firstID))
    await roster.start(firstID)
    let tab = try XCTUnwrap(first.session.selectedID)
    let newID = await roster.open(from: first)
    let secondID = try XCTUnwrap(newID)
    let second = try XCTUnwrap(roster.controller(for: secondID))
    await roster.start(secondID)
    let priorTab = second.session.selectedID
    func visit(_ name: String) async throws -> URL {
      let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/" + name))
      first.addressText = url.absoluteString
      XCTAssertTrue(first.submitAddress())
      let loaded = await waitUntil { first.status.committedURL == url && !first.status.isLoading }
      XCTAssertTrue(loaded)
      return url
    }
    let home = try await visit("index.html")
    _ = try await visit("second.html")
    let page = try XCTUnwrap(first.selectedPage)
    _ = try await page.webView.evaluateJavaScript("""
      const input = document.createElement('input'); input.id = 'draft';
      document.body.append(input); input.value = 'unsaved fixture';
      """)
    let package = directory.appendingPathComponent("Extension", isDirectory: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data(#"{"manifest_version":3,"name":"Window fixture","version":"1"}"#.utf8)
      .write(to: package.appendingPathComponent("manifest.json"))
    let fixture = try await WKWebExtension(resourceBaseURL: package)
    let context = WKWebExtensionContext(for: fixture)
    let handle = try XCTUnwrap(first.extensions?.activeTab(for: context))
    second.openPrivateTab()
    XCTAssertTrue(roster.destinations(from: first).isEmpty)
    let refused = await roster.moveTab(tab, from: first, to: secondID)
    XCTAssertNil(refused)
    second.closeSelected()
    XCTAssertEqual(roster.destinations(from: first).map(\.id), [secondID])
    let moved = await roster.moveTab(tab, from: first, to: secondID)
    XCTAssertEqual(moved, secondID)
    XCTAssertNil(first.page(for: tab))
    XCTAssertTrue(second.selectedPage === page)
    XCTAssertTrue(second.extensions?.activeTab(for: context) === handle)
    XCTAssertTrue(handle.window?(for: context) === second.extensions)
    XCTAssertEqual(second.session.tabs.map(\.id), [priorTab, tab])
    let thirdID = await roster.moveTab(tab, from: second, to: nil)
    let third = try XCTUnwrap(thirdID.flatMap(roster.controller(for:)))
    XCTAssertTrue(third.selectedPage === page)
    XCTAssertTrue(handle.window?(for: context) === third.extensions)
    XCTAssertEqual(third.session.tabs.map(\.id), [tab])
    XCTAssertEqual(second.session.selectedID, priorTab)
    let draft = try await page.webView.evaluateJavaScript("document.getElementById('draft').value")
    XCTAssertEqual(draft as? String, "unsaved fixture")
    roster.close(secondID)
    XCTAssertFalse(roster.destinations(from: third).map(\.id).contains(secondID))
    let closed = await roster.moveTab(tab, from: third, to: secondID)
    XCTAssertNil(closed)
    third.goBack()
    let back = await waitUntil { third.status.committedURL == home && !third.status.isLoading }
    XCTAssertTrue(back)
    _ = try await page.webView.evaluateJavaScript("""
      const file = document.createElement('a'); file.href = 'data:text/plain,fixture';
      file.download = 'moved.txt'; document.body.append(file); file.click();
      """)
    let requested = await waitUntil { third.downloads.items.first?.state == .cancelled }
    XCTAssertTrue(requested, "The unmounted test window cancels its destination picker")
    XCTAssertEqual(third.downloads.items.first?.name, "moved.txt")
    XCTAssertTrue(first.downloads.items.isEmpty)
    let target = home.deletingLastPathComponent().appendingPathComponent("second.html")
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                        styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.contentView = page.webView
    panel.makeKeyAndOrderFront(nil)
    defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
    let mounted = await waitUntil { panel.isKeyWindow && page.webView.window === panel }
    XCTAssertTrue(mounted)
    let center = try await page.webView.evaluateJavaScript("""
      const r = document.querySelector('a').getBoundingClientRect();
      [r.x + r.width / 2, r.y + r.height / 2]
      """)
    let point = try XCTUnwrap(center as? [Double])
    guard point.count == 2 else { return XCTFail("Missing fixture link") }
    let y = page.webView.isFlipped ? point[1] : page.webView.bounds.height - point[1]
    let location = page.webView.convert(NSPoint(x: point[0], y: y), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseDown ? 1 : 0))
      NSApp.postEvent(event, atStart: false)
    }
    let openedBackground = await waitUntil { third.session.tabs.contains { $0.url == target } }
    XCTAssertTrue(openedBackground)
    XCTAssertEqual(third.session.selectedID, tab)
    XCTAssertFalse(first.session.tabs.contains { $0.url == target })
    await roster.prepareToQuit()
    let relaunched = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    let restored = try XCTUnwrap(thirdID.flatMap(relaunched.controller(for:)))
    await relaunched.start(try XCTUnwrap(thirdID))
    XCTAssertEqual(restored.session.selectedID, tab)
    XCTAssertEqual(restored.session.tab(tab)?.url, home)
    await relaunched.prepareToQuit()
  }

  @MainActor
  func testClosingTargetWhileMoveWaitsKeepsPageAndRendererUpdatesInSource() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let roster = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    let source = try XCTUnwrap(roster.controller(for: roster.first))
    await roster.start(roster.first)
    let tab = try XCTUnwrap(source.session.selectedID)
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    source.addressText = url.absoluteString
    XCTAssertTrue(source.submitAddress())
    let loaded = await waitUntil {
      source.status.committedURL == url && !source.status.isLoading && source.session.tab(tab)?.title == "First Fixture"
    }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(source.selectedPage)
    let opened = await roster.open(from: source)
    let target = try XCTUnwrap(opened)
    await roster.start(target)
    await source.flush()
    let gate = AsyncStream<Void>.makeStream()
    source.profileSessions.pendingWrite = Task { for await _ in gate.stream {} }
    let move = Task { await roster.moveTab(tab, from: source, to: target) }
    let waiting = await waitUntil { !source.ready }
    XCTAssertTrue(waiting)
    _ = try await page.webView.evaluateJavaScript("document.title = 'Updated while saving'")
    let rendererUpdated = await waitUntil { page.webView.title == "Updated while saving" }
    XCTAssertTrue(rendererUpdated)
    XCTAssertEqual(source.session.tab(tab)?.title, "First Fixture")
    roster.close(target)
    XCTAssertNil(roster.controller(for: target))
    XCTAssertTrue(roster.records.contains { $0.id == target })
    gate.continuation.finish()
    let result = await move.value
    XCTAssertNil(result)
    XCTAssertTrue(source.selectedPage === page)
    XCTAssertEqual(source.session.tab(tab)?.title, "Updated while saving")
    await roster.prepareToQuit()
    XCTAssertFalse(roster.records.contains { $0.id == target })
    let restored = try await roster.device.stores(for: nil).session.load()
    guard case .restored(let session) = restored else { return XCTFail("Expected regular session") }
    XCTAssertEqual(session.tab(tab)?.title, "Updated while saving")
  }

  @MainActor
  func testWindowRosterRestoresEachProfileAndRetiresClosedWindowsAcrossProfiles() async throws {
    let directory = temporaryDirectory()
    let suite = directory.lastPathComponent
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: directory)
    }
    func launch() -> BrowserWindows {
      BrowserWindows(device: DeviceProfileStorage(directory: directory, defaults: defaults), enableExtensions: false)
    }
    let windows = launch()
    let original = windows.first
    let url = URL(string: "http://127.0.0.1:8765/index.html?legacy")!
    var legacy = BrowserSession()
    let tab = legacy.open(url: url)
    try await windows.device.stores(for: nil).session.save(legacy)
    let primary = try XCTUnwrap(windows.controller(for: original))
    await windows.start(original)
    XCTAssertEqual(primary.session.selectedID, tab)
    await primary.createProfile("Research")
    let named = try XCTUnwrap(primary.profile.id)
    removeProfileAfterTest(named)
    primary.createSpace("Reading")
    let space = primary.session.selectedSpaceID
    primary.openPrivateTab()
    let created = await windows.open(from: primary)
    let id = try XCTUnwrap(created)
    let secondary = try XCTUnwrap(windows.controller(for: id))
    await windows.start(id)
    XCTAssertEqual(secondary.profile.id, named)
    XCTAssertEqual(secondary.session.selectedSpaceID, space)
    XCTAssertEqual(secondary.session.tabs.count, 1)
    XCTAssertFalse(secondary.isPrivateSelection)
    await secondary.selectProfile(nil)
    let secondTab = secondary.session.selectedID
    await windows.prepareToQuit()

    let restarted = launch()
    let first = try XCTUnwrap(restarted.controller(for: original))
    let second = try XCTUnwrap(restarted.controller(for: id))
    await restarted.start(original)
    await restarted.start(id)
    XCTAssertEqual(first.profile.id, named)
    XCTAssertEqual(first.session.selectedSpaceID, space)
    XCTAssertFalse(first.isPrivateSelection)
    XCTAssertNil(second.profile.id)
    XCTAssertEqual(second.session.selectedID, secondTab)
    let data = try Data(contentsOf: directory.appendingPathComponent("open-windows.json"))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(Set(object.keys), ["version", "windows"])
    let records = try XCTUnwrap(object["windows"] as? [[String: Any]])
    XCTAssertEqual(records.count, 2)
    XCTAssertTrue(records.allSatisfy { Set($0.keys).isSubset(of: ["id", "profile"]) })

    restarted.close(id)
    await restarted.prepareToQuit()
    for profile in [nil, named] {
      let saved = try await restarted.device.stores(for: profile).session.additionalWindows()
      XCTAssertFalse(saved.contains(id))
    }
    // Recreate a quit after the roster committed the close but before the file cleanup ran.
    _ = try await restarted.device.stores(for: named).session.createWindow(from: first.session, id: id)
    let rosterFile = directory.appendingPathComponent("open-windows.json")
    var interrupted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: rosterFile)) as? [String: Any])
    interrupted["pendingRemoval"] = [id.uuidString]
    try JSONSerialization.data(withJSONObject: interrupted).write(to: rosterFile)
    let final = launch()
    await final.start(original)
    let afterRecovery = try await final.device.stores(for: named).session.additionalWindows()
    XCTAssertFalse(afterRecovery.contains(id))
    let last = try XCTUnwrap(final.controller(for: original))
    last.openPrivateTab()
    final.close(original)
    let reopened = await final.open(from: last)
    XCTAssertEqual(reopened, original)
    let replacement = try XCTUnwrap(final.controller(for: original))
    await final.start(original)
    XCTAssertFalse(replacement.isPrivateSelection)
    XCTAssertTrue(replacement.ready)
    XCTAssertFalse(last.ready)
    await final.prepareToQuit()
    XCTAssertEqual(final.records.map(\.id), [original])
    XCTAssertEqual(final.records.first?.profile, named)
  }

  @MainActor
  func testWindowRosterWriteFailureLeavesOtherWindowsRecoverableAndReleasesClosedPages() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let windows = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    let primary = try XCTUnwrap(windows.controller(for: windows.first))
    await windows.start(windows.first)
    let opened = await windows.open(from: primary)
    let id = try XCTUnwrap(opened)
    await windows.start(id)
    let secondary = try XCTUnwrap(windows.controller(for: id))
    let file = directory.appendingPathComponent("open-windows.json")
    let saved = try Data(contentsOf: file)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    let failed = await windows.open(from: primary)
    XCTAssertNil(failed)
    let committed = try await windows.device.stores(for: nil).session.additionalWindows()
    XCTAssertEqual(committed, [id])
    windows.close(id)
    XCTAssertNil(windows.controller(for: id))
    await windows.prepareToQuit()
    XCTAssertFalse(secondary.ready)
    try FileManager.default.removeItem(at: file)
    try saved.write(to: file)
    let recovered = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    XCTAssertEqual(recovered.records.count, 2)
    let previous = try await recovered.device.stores(for: nil).session.load(window: id)
    if case .restored = previous {} else { XCTFail("Expected the last committed secondary window") }

    let future = Data(#"{"version":2,"windows":[]}"#.utf8)
    try future.write(to: file)
    let protected = BrowserWindows(device: DeviceProfileStorage(directory: directory), enableExtensions: false)
    await protected.start(protected.first)
    let fallback = try XCTUnwrap(protected.controller(for: protected.first))
    XCTAssertNotNil(fallback.sessionWarning)
    let unavailable = await protected.open(from: fallback)
    XCTAssertNil(unavailable)
    XCTAssertEqual(try Data(contentsOf: file), future)
    await protected.prepareToQuit()
  }

  func testRecentTabsOmitUnopenedSharedPinsAndLabelUntitledPages() throws {
    let destination = try XCTUnwrap(URL(string: "https://example.test/"))
    var source = BrowserSession()
    let pin = source.open(url: destination)
    source.pinTab(pin)
    let shared = SharedProfile(id: nil, name: "Default", session: source, library: BrowsingLibrary())
    var receiver = BrowserSession()
    let ordinary = receiver.open(url: destination)
    receiver.update(ordinary, url: destination, title: "")
    var library = BrowsingLibrary()
    try shared.apply(to: nil, session: &receiver, library: &library)
    XCTAssertNil(RecentTabGesture(space: receiver.selectedSpace, recent: [pin]))
    receiver.select(pin)
    let gesture = try XCTUnwrap(RecentTabGesture(space: receiver.selectedSpace, recent: []))
    XCTAssertEqual(gesture.rows.map(\.id), [pin, ordinary])
    XCTAssertEqual(gesture.rows.last?.title, "example.test")
  }

  @MainActor
  func testRecentTabGestureFreezesActivationOrderWithoutRealizingCandidates() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var session = BrowserSession()
    let ids = (1...4).map { session.open(url: URL(string: "http://127.0.0.1:8765/index.html?tab=\($0)")) }
    let store = SessionStore(directory: directory)
    try await store.save(session)
    let browser = BrowserController(store: store)
    await browser.start()
    XCTAssertEqual(browser.realizedPageCount, 1)
    browser.stepRecentTab(backwards: true)
    XCTAssertEqual(browser.recentTabGesture?.current.id, ids[2])
    browser.stepRecentTab(backwards: false)
    XCTAssertEqual(browser.recentTabGesture?.current.id, ids[3])
    browser.cancelRecentTabSwitch()
    browser.finishRecentTabSwitch()
    XCTAssertEqual(browser.session.selectedID, ids[3])
    XCTAssertEqual(browser.realizedPageCount, 1)

    browser.selectTab(ids[1])
    browser.selectTab(ids[0])
    browser.stepRecentTab(backwards: false)
    let order = browser.recentTabGesture?.rows.map(\.id)
    XCTAssertEqual(order, [ids[0], ids[1], ids[3], ids[2]])
    browser.stepRecentTab(backwards: false)
    XCTAssertEqual(browser.recentTabGesture?.current.id, ids[3])
    XCTAssertEqual(browser.recentTabGesture?.rows.map(\.id), order)
    XCTAssertEqual(browser.session.selectedID, ids[0])
    browser.finishRecentTabSwitch()
    XCTAssertEqual(browser.session.selectedID, ids[3])
    browser.stepRecentTab(backwards: false)
    browser.finishRecentTabSwitch()
    XCTAssertEqual(browser.session.selectedID, ids[0])
    await browser.flush()
  }

  @MainActor
  func testRecentTabReleaseAfterCloseSpaceOrProfileChangeCannotActivateAnOldChoice() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.RecentTabs." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    let firstSpace = browser.session.selectedSpaceID
    let first = try XCTUnwrap(browser.session.selectedID)
    browser.openPrivateTab()
    let temporary = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(first)
    browser.stepRecentTab(backwards: false)
    XCTAssertEqual(browser.recentTabGesture?.current.title, "Private Tab")
    browser.closeTab(temporary)
    XCTAssertNil(browser.recentTabGesture)
    browser.finishRecentTabSwitch()
    XCTAssertEqual(browser.session.selectedID, first)
    XCTAssertFalse(browser.stepRecentTab(backwards: false))

    browser.openRegularTab()
    let second = try XCTUnwrap(browser.session.selectedID)
    browser.stepRecentTab(backwards: false)
    browser.createSpace("Notes")
    browser.finishRecentTabSwitch()
    XCTAssertNotEqual(browser.session.selectedSpaceID, firstSpace)
    browser.selectSpace(firstSpace)
    browser.stepRecentTab(backwards: false)
    await browser.createProfile("Work")
    let workID = try XCTUnwrap(browser.profile.id)
    let workTab = try XCTUnwrap(browser.session.selectedID)
    browser.finishRecentTabSwitch()
    XCTAssertEqual(browser.session.selectedID, workTab)
    XCTAssertNil(browser.recentTabGesture)
    XCTAssertFalse(browser.stepRecentTab(backwards: false))
    await browser.selectProfile(nil)
    XCTAssertEqual(browser.session.selectedID, second)
    browser.stepRecentTab(backwards: false)
    XCTAssertEqual(browser.recentTabGesture?.rows.map(\.id), [second, first])
    await browser.flush()
    removeProfileAfterTest(workID)
  }

  @MainActor
  func testBulkCloseRespectsLayoutSplitPinsAndBrowsingMode() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var session = BrowserSession()
    let originalSpace = session.selectedSpaceID
    let first = session.open()
    let pin = session.open(url: URL(string: "http://127.0.0.1:8765/index.html"))
    session.pinTab(pin)
    let group = try XCTUnwrap(session.createGroup("Notes"))
    session.groupTab(pin, in: group)
    let anchor = session.open()
    let middle = session.open()
    let partner = session.open()
    let last = session.open()
    session.select(anchor)
    XCTAssertTrue(session.pairSelected(with: partner))
    let elsewhere = try XCTUnwrap(session.createSpace("Other"))
    session.selectSpace(elsewhere)
    let externalTab = session.open()
    session.selectSpace(originalSpace)
    let store = SessionStore(directory: directory)
    try await store.save(session)
    let browser = BrowserController(store: store, sessionDirectory: directory)
    await browser.start()
    browser.openPrivateTab()
    let privateTab = try XCTUnwrap(browser.session.selectedID)
    browser.openPrivateTab()
    let otherPrivate = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(last)

    browser.appearance.layout = .horizontal
    XCTAssertEqual(browser.closeTargets(.following, relativeTo: pin, expanded: []), [anchor, middle, partner, last])
    browser.appearance.layout = .mixed
    XCTAssertEqual(browser.closeTargets(.following, relativeTo: pin, expanded: [group]), [first, anchor, middle, partner, last])
    browser.appearance.layout = .vertical
    XCTAssertTrue(browser.closeTargets(.following, relativeTo: pin, expanded: [group]).isEmpty)
    XCTAssertEqual(browser.closeTargets(.following, relativeTo: anchor, expanded: []), [last])
    browser.closeRelated(.following, to: anchor, expanded: [])
    XCTAssertEqual(browser.session.selectedID, anchor)
    XCTAssertEqual(browser.session.activeSplit?.tabs, [anchor, partner])
    XCTAssertNil(browser.session.tab(last))
    browser.closeRelated(.others, to: anchor, expanded: [])
    XCTAssertEqual(browser.session.tabs.map(\.id), [pin, anchor, partner, privateTab, otherPrivate])
    XCTAssertNotNil(browser.session.tab(externalTab))
    browser.closeRelated(.others, to: externalTab, expanded: [])
    XCTAssertEqual(browser.session.selectedSpaceID, originalSpace)
    browser.closeRelated(.others, to: privateTab, expanded: [])
    XCTAssertNil(browser.session.tab(otherPrivate))
    XCTAssertEqual(browser.session.selectedID, anchor)
    for id in [first, middle, last] {
      browser.reopenTab()
      XCTAssertEqual(browser.session.selectedID, id)
    }
    XCTAssertFalse(browser.session.canReopen)
    XCTAssertEqual(browser.session.tabs.map(\.id), [first, pin, anchor, middle, partner, last, privateTab])
    await browser.flush()
  }

  @MainActor
  func testBulkClosePersistsOneFinalSnapshotAndRestoresTheClosedTabs() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    var session = BrowserSession()
    let ids = (0..<5).map { _ in session.open() }
    try await store.save(session)
    var writes = 0
    let browser = BrowserController(store: store, sessionDirectory: directory, saveSession: { session in
      writes += 1
      try await store.save(session)
    })
    await browser.start()
    await browser.flush()
    let before = writes
    browser.closeRelated(.others, to: ids[0], expanded: [])
    await browser.flush()
    XCTAssertEqual(writes, before + 1)
    let restored = BrowserController(store: store, sessionDirectory: directory)
    await restored.start()
    XCTAssertEqual(restored.session.tabs.map(\.id), [ids[0]])
    for id in ids.dropFirst() {
      restored.reopenTab()
      XCTAssertEqual(restored.session.selectedID, id)
    }
    XCTAssertEqual(restored.session.tabs.map(\.id), ids)
    await restored.flush()
  }

  func testNumberedTabsFollowDisplayedRowsAndSkipFoldedDescendants() throws {
    var session = BrowserSession()
    let url = try XCTUnwrap(URL(string: "https://example.test/note"))
    let first = session.open(url: url)
    let nested = session.open(url: url)
    let root = session.open(url: url)
    let parentPin = session.open(url: url)
    let last = session.open(isPrivate: true)
    let parent = try XCTUnwrap(session.createGroup("Notes"))
    let child = try XCTUnwrap(session.createGroup("Reading", parentID: parent))
    for id in [nested, root, parentPin] { session.pinTab(id) }
    session.groupTab(nested, in: child)
    session.groupTab(parentPin, in: parent)

    func check(_ layout: BrowserLayout, expanded: Set<UUID>, expected: [UUID],
               line: UInt = #line) {
      let targets = DisplayedTabs(space: session.selectedSpace, layout: layout, expanded: expanded)
      XCTAssertEqual((1...8).compactMap { targets[$0] }, Array(expected.prefix(8)), line: line)
      XCTAssertEqual(targets[9], expected.last, line: line)
      XCTAssertNil(targets[0], line: line)
    }
    check(.horizontal, expanded: [], expected: [first, nested, root, parentPin, last])
    check(.mixed, expanded: [parent, child], expected: [root, parentPin, nested, first, last])
    check(.mixed, expanded: [child], expected: [root, first, last])
    check(.vertical, expanded: [parent], expected: [root, first, last, parentPin])
    check(.vertical, expanded: [parent, child], expected: [root, first, last, parentPin, nested])
    let extra = (0..<10).map { _ in session.open() }
    check(.mixed, expanded: [], expected: [root, first, last] + extra)
  }

  @MainActor
  func testNumberedSelectionCannotSwitchBackToAPreviousSpace() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let previousTab = try XCTUnwrap(browser.session.selectedID)
    browser.createSpace("Reading")
    browser.openTab()
    let currentSpace = browser.session.selectedSpaceID
    let currentTab = try XCTUnwrap(browser.session.selectedID)
    browser.selectNumberedTab(previousTab)
    XCTAssertEqual(browser.session.selectedSpaceID, currentSpace)
    XCTAssertEqual(browser.session.selectedID, currentTab)
    await browser.flush()
  }

  @MainActor
  func testPaletteActionsPersistInOriginatingProfileAndRejectStaleChoices() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.PaletteTest." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.canSavePalettePage && browser.selectedPage?.paletteText != nil }
    XCTAssertTrue(loaded)
    let url = try XCTUnwrap(browser.status.committedURL)
    for action in [CommandPalette.Action.bookmark, .save, .readingList] {
      browser.togglePalette()
      let palette = try XCTUnwrap(browser.palette)
      palette.query = action.rawValue
      let found = await waitUntil { palette.rows.contains { $0.id == .action(action) } }
      XCTAssertTrue(found)
      palette.activate(.action(action))
      XCTAssertNil(browser.palette)
    }
    XCTAssertEqual(browser.libraryPanel, .readingList)
    browser.libraryPanel = nil
    XCTAssertEqual(browser.library.bookmarks.map(\.url), [url])
    XCTAssertEqual(browser.library.readingList.map(\.url), [url])
    await browser.flush()
    let store = BrowsingLibraryStore(directory: directory)
    let persisted = try await store.load()
    XCTAssertEqual(persisted.readingList, browser.library.readingList)
    browser.togglePalette()
    let old = try XCTUnwrap(browser.palette)
    old.query = "Open Reading List"
    let matched = await waitUntil { !old.searching }
    XCTAssertTrue(matched)
    await browser.createProfile("Second")
    old.activate(.action(.readingList))
    XCTAssertNil(browser.libraryPanel)
    XCTAssertTrue(browser.library.readingList.isEmpty)
    await browser.selectProfile(nil)
    let page = try XCTUnwrap(browser.library.readingList.first)
    browser.removeLibraryPage(page, from: .readingList)
    await browser.flush()
    let cleared = try await store.load()
    XCTAssertTrue(cleared.readingList.isEmpty)
    XCTAssertEqual(cleared.bookmarks.map(\.url), [url])
  }

  @MainActor
  func testReturnDuringPaletteRefreshKeepsTheHighlightedDestination() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let first = try XCTUnwrap(browser.session.selectedID)
    browser.openRegularTab()
    let second = try XCTUnwrap(browser.session.selectedID)
    browser.selectTab(first)
    browser.togglePalette()
    let palette = try XCTUnwrap(browser.palette)
    palette.query = "New Tab"
    let found = await waitUntil { !palette.searching }
    XCTAssertTrue(found)
    palette.move(1)
    XCTAssertEqual(palette.rows[palette.selection].id, .match(.tab(second)))
    var reordered = browser.session
    reordered.move(second, to: 0)
    palette.rebuild(session: reordered, library: browser.library, text: [:])
    palette.accept()
    let activated = await waitUntil { browser.palette == nil }
    XCTAssertTrue(activated)
    XCTAssertEqual(browser.session.selectedID, second)
    browser.togglePalette()
    let next = try XCTUnwrap(browser.palette)
    next.query = "New Tab"
    let ready = await waitUntil { !next.searching }
    XCTAssertTrue(ready)
    next.move(1)
    var removed = browser.session
    removed.close(second)
    next.rebuild(session: removed, library: browser.library, text: [:])
    next.accept()
    let refreshed = await waitUntil { !next.searching }
    XCTAssertTrue(refreshed)
    XCTAssertTrue(browser.palette === next)
    XCTAssertEqual(browser.session.selectedID, second)
    await browser.flush()
  }

  @MainActor
  func testSitePaletteExceptionsRespectOriginsProfilesAndPrivateLifetime() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.PaletteTest." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    let origin = "http://127.0.0.1:8765"
    browser.addressText = origin + "/index.html"
    XCTAssertTrue(browser.submitAddress())
    let committed = await waitUntil { browser.paletteOrigin == origin }
    XCTAssertTrue(committed)
    browser.setPaletteException(true, origin: origin)
    XCTAssertTrue(browser.siteUsesPaletteKey)
    XCTAssertEqual(defaults.stringArray(forKey: "palette-exceptions-default"), [origin])
    browser.openPrivateTab()
    XCTAssertTrue(browser.paletteExceptions.isEmpty)
    browser.setPaletteException(true, origin: "https://private.test")
    browser.togglePalette()
    let privatePalette = try XCTUnwrap(browser.palette)
    let indexed = await waitUntil { !privatePalette.searching }
    XCTAssertTrue(indexed)
    let privateActions = privatePalette.rows.compactMap { row -> CommandPalette.Action? in
      if case .action(let action) = row.id { return action }
      return nil
    }
    XCTAssertEqual(privateActions, [.tabMemory])
    browser.focusAddress()
    XCTAssertNil(browser.palette)
    browser.closeSelected()
    browser.openPrivateTab()
    XCTAssertTrue(browser.paletteExceptions.isEmpty)
    browser.closeSelected()
    XCTAssertEqual(browser.paletteExceptions, [origin])
    XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("private.test") })
    await browser.createProfile("Other")
    XCTAssertTrue(browser.paletteExceptions.isEmpty)
    await browser.selectProfile(nil)
    XCTAssertEqual(browser.paletteExceptions, [origin])
    browser.setPaletteException(false, origin: origin)
    XCTAssertEqual(defaults.stringArray(forKey: "palette-exceptions-default"), [])
    await browser.flush()
  }


  func testSidebarBoundsProtectPageWidthAndPreservePreferredWidth() {
    let narrow = SidebarWidth.limits(in: 640)
    let wide = SidebarWidth.limits(in: 1000)
    XCTAssertEqual(SidebarWidth.fit(420, to: narrow), 231)
    XCTAssertEqual(SidebarWidth.fit(420, to: wide), 420)
    XCTAssertEqual(SidebarWidth.fit(-100, to: narrow), 190)
    XCTAssertEqual(SidebarWidth.fit(1000, to: wide), 440)
    XCTAssertEqual(SidebarWidth.fit(.nan, to: wide), 222)
  }

  @MainActor
  func testRemovedSuggestionLeavesTheDraftUnsubmitted() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let libraryStore = BrowsingLibraryStore(directory: directory)
    var library = BrowsingLibrary()
    let url = try XCTUnwrap(URL(string: "https://example.test/draft"))
    library.visit(url, title: "Draft reference", isPrivate: false)
    try await libraryStore.save(library)
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "Draft"
    let request = try XCTUnwrap(browser.addressRequest)
    let suggestion = try XCTUnwrap(request.matches().first)
    browser.removeLibraryPage(try XCTUnwrap(browser.library.history.first), from: .history)
    XCTAssertFalse(browser.submitAddressSuggestion(suggestion, from: request))
    XCTAssertEqual(browser.addressText, "Draft")
    XCTAssertNil(browser.selectedPage)
    await browser.flush()
  }

  @MainActor
  func testZenModeFollowsOnlyFullVerticalAutoHide() {
    let suite = "Sight.ZenTest." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = BrowserAppearance(defaults: defaults)
    for layout in BrowserLayout.allCases {
      prefs.layout = layout
      for hides in [false, true] {
        prefs.autoHidesRail = hides
        XCTAssertEqual(prefs.zenMode, layout == .vertical && hides)
        XCTAssertEqual(BrowserAppearance(defaults: defaults).zenMode, prefs.zenMode)
      }
    }
  }

  @MainActor
  func testOverlayWindowControlsPreserveWindowFrameAndRestoreTitleBar() async throws {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = BrowserWindowControls.Host(frame: NSRect(
      x: 0, y: 0, width: BrowserWindowControls.width, height: BrowserWindowControls.height))
    try XCTUnwrap(window.contentView).addSubview(host)
    let frame = window.frame
    let originalMask = window.styleMask
    let transparent = window.titlebarAppearsTransparent
    let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
    let originallyHidden = closeButton.isHiddenOrHasHiddenAncestor
    host.setEnabled(true)
    let entered = await waitUntil { host.subviews.count == 3 && window.styleMask.contains(.fullSizeContentView) }
    XCTAssertTrue(entered)
    XCTAssertEqual(window.frame, frame)
    XCTAssertTrue(window.styleMask.contains(.titled))
    XCTAssertEqual(host.subviews.compactMap { $0 as? NSButton }.count, 3)
    host.setEnabled(false)
    XCTAssertTrue(window.styleMask.contains(.titled))
    XCTAssertEqual(window.frame, frame)
    XCTAssertTrue(host.subviews.isEmpty)
    XCTAssertEqual(window.styleMask, originalMask)
    XCTAssertEqual(window.titlebarAppearsTransparent, transparent)
    XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHiddenOrHasHiddenAncestor, originallyHidden)
  }

  @MainActor
  func testLayoutPreferencesSurviveRestartAndPreserveWorkspaceState() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.LayoutTest." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    XCTAssertEqual(browser.appearance.layout, .mixed)
    XCTAssertTrue(browser.appearance.showsBookmarks)
    XCTAssertFalse(browser.appearance.autoHidesRail)
    browser.addressText = "http://127.0.0.1:8765/article.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.canToggleReader }
    XCTAssertTrue(loaded)
    browser.toggleSelectedPin()
    let selected = try XCTUnwrap(browser.session.selectedID)
    let space = browser.session.selectedSpace.id
    let original = try XCTUnwrap(browser.selectedPage)
    for layout in BrowserLayout.allCases {
      browser.appearance.layout = layout
      XCTAssertEqual(browser.session.selectedID, selected)
      XCTAssertEqual(browser.session.selectedSpace.id, space)
      XCTAssertNotNil(browser.session.tab(selected)?.pin)
      XCTAssertTrue(browser.selectedPage === original)
    }
    browser.appearance.showsBookmarks = false
    browser.appearance.autoHidesRail = true
    browser.appearance.expandsBookmarks = false
    await browser.flush()
    let reopened = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await reopened.start()
    XCTAssertEqual(reopened.appearance.layout, .vertical)
    XCTAssertFalse(reopened.appearance.showsBookmarks)
    XCTAssertFalse(reopened.appearance.expandsBookmarks)
    XCTAssertTrue(reopened.appearance.autoHidesRail)
    XCTAssertEqual(reopened.session.selectedID, selected)
    XCTAssertEqual(reopened.session.selectedSpace.id, space)
    reopened.openPrivateTab()
    let blank = reopened.session.selectedID
    reopened.goHome()
    XCTAssertTrue(reopened.isPrivateSelection)
    XCTAssertEqual(reopened.session.selectedID, blank)
    defaults.set("unknown-layout", forKey: "browser-layout")
    XCTAssertEqual(BrowserAppearance(defaults: defaults).layout, .mixed)
    await reopened.flush()
  }

  @MainActor
  func testPeekBorrowsTheLiveStoreAndLeavesPrivateVisitsOutOfRestore() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    await browser.createProfile("Peek fixture")
    removeProfileAfterTest(try XCTUnwrap(browser.profile.id))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let sourceURL = URL(string: "http://127.0.0.1:8765/index.html")!
    let privateURL = URL(string: "http://127.0.0.1:8765/article.html?peek=private-fixture")!
    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() }
      browser.addressText = sourceURL.absoluteString
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.selectedPage?.settledWebURL == sourceURL
          && browser.library.history.first?.title == "First Fixture"
      }
      XCTAssertTrue(loaded)
      let source = try XCTUnwrap(browser.selectedPage)
      window.contentView = source.webView
      let initialTabs = browser.session.tabs.map(\.id)
      let visits = browser.library.history
      let url = isPrivate ? privateURL : URL(string: "http://127.0.0.1:8765/second.html?peek=regular")!
      source.windowOwner?.peekLink(url)
      let preview = try XCTUnwrap(browser.peek)
      let rendered = await waitUntil { preview.page.settledWebURL == url }
      XCTAssertTrue(rendered)
      XCTAssertTrue(preview.page.webView.configuration.websiteDataStore === source.webView.configuration.websiteDataStore)
      XCTAssertEqual(preview.page.webView.configuration.websiteDataStore.isPersistent, !isPrivate)
      XCTAssertEqual(browser.session.tabs.map(\.id), initialTabs)
      XCTAssertEqual(browser.library.history, visits)
      if isPrivate {
        _ = try await preview.page.webView.evaluateJavaScript("""
          document.querySelector('#notes').value = 'Unsent private fixture';
          localStorage.setItem('peek-draft', document.querySelector('#notes').value);
          """)
        preview.end(.promote(url))
      } else { preview.end(.dismiss) }
      let ended = await waitUntil { browser.peek == nil }
      XCTAssertTrue(ended)
      if isPrivate {
        let promoted = await waitUntil { browser.selectedPage?.settledWebURL == privateURL }
        XCTAssertTrue(promoted)
        XCTAssertTrue(browser.isPrivateSelection)
      } else {
        XCTAssertTrue(browser.selectedPage === source)
      }
      XCTAssertEqual(browser.library.history, visits)
    }
    await browser.flush()
    let reopened = BrowserController(sessionDirectory: directory)
    await reopened.start()
    await reopened.selectProfile(browser.profile.id)
    XCTAssertFalse(reopened.session.tabs.contains { $0.isPrivate || $0.url == privateURL })
    XCTAssertFalse(reopened.library.history.contains { $0.url == privateURL })
    reopened.addressText = sourceURL.absoluteString
    XCTAssertTrue(reopened.submitAddress())
    let restored = await waitUntil { reopened.selectedPage?.settledWebURL == sourceURL }
    XCTAssertTrue(restored)
    let leaked = try await reopened.selectedPage?.webView.evaluateJavaScript("localStorage.getItem('peek-draft') !== null")
    XCTAssertEqual(leaked as? Bool, false)
    await browser.selectProfile(nil)
    await reopened.selectProfile(nil)
  }

  @MainActor
  func testReaderKeepsOriginalPageAndNavigationInRegularAndPrivateTabs() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    XCTAssertFalse(browser.canToggleReader)
    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() }
      let address = "http://127.0.0.1:8765/article.html?private=\(isPrivate)"
      browser.addressText = address
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil { browser.canToggleReader }
      XCTAssertTrue(loaded)
      let page = try XCTUnwrap(browser.selectedPage)
      window.contentView = page.webView
      let initial = try await page.webView.evaluateJavaScript(
        "document.querySelector('#notes').value='Keep these notes'; scrollTo(0, 700); scrollY")
      let position = try XCTUnwrap(initial as? Double)
      XCTAssertGreaterThan(position, 0)
      let visits = browser.library.history
      browser.toggleReader()
      let shown = await waitUntil { page.reader.view != nil && page.reader.view?.isLoading == false }
      XCTAssertTrue(shown)
      let reader = try XCTUnwrap(page.reader.view)
      window.contentView = reader
      let text = try await reader.evaluateJavaScript("document.body.innerText") as? String ?? ""
      let exactHeading = await browser.find("Restoring the orchard", backwards: false, matchCase: true)
      let wrongCase = await browser.find("RESTORING THE ORCHARD", backwards: false, matchCase: true)
      XCTAssertEqual(exactHeading, .match)
      XCTAssertEqual(wrongCase, .noMatches)
      XCTAssertTrue(text.contains("Restoring the orchard"))
      XCTAssertTrue(text.contains("What the team found"))
      XCTAssertTrue(text.contains("old trees have begun to flower"))
      XCTAssertTrue(text.contains("contact address"))
      for excluded in ["Journal navigation", "Field notes", "Related newsletters", "Unpublished paragraph"] {
        XCTAssertFalse(text.contains(excluded))
      }
      let links = try await reader.evaluateJavaScript("Array.from(document.links, a => a.href)") as? [String]
      XCTAssertEqual(links, ["http://127.0.0.1:8765/second.html"])
      let interactive = try await reader.evaluateJavaScript(
        "document.querySelectorAll('script,form,input,iframe,object,embed,[onclick]').length")
      XCTAssertEqual(interactive as? Int, 0)
      XCTAssertFalse(reader.configuration.websiteDataStore.isPersistent)
      XCTAssertFalse(reader.configuration.defaultWebpagePreferences.allowsContentJavaScript)
      XCTAssertEqual(browser.origin, "http://127.0.0.1:8765")
      XCTAssertEqual(browser.addressText, address)
      XCTAssertEqual(browser.library.history, visits)
      browser.zoomTarget?.increasePageZoom()
      browser.zoomTarget?.increasePageZoom()
      XCTAssertEqual(reader.pageZoom, 1.2, accuracy: 0.001)
      XCTAssertEqual(page.webView.pageZoom, 1)
      await page.reader.toggle(for: page)
      XCTAssertTrue(page.displayedView === page.webView)
      window.contentView = page.displayedView
      let restored = try await page.webView.evaluateJavaScript(
        "[document.querySelector('#notes').value, String(scrollY)]") as? [String]
      XCTAssertEqual(restored, ["Keep these notes", String(Int(position))])

      await page.reader.toggle(for: page)
      browser.addressText = "http://127.0.0.1:8765/index.html"
      XCTAssertTrue(browser.submitAddress())
      let changed = await waitUntil { browser.canToggleReader && page.committedURL?.path == "/index.html" }
      XCTAssertTrue(changed)
      XCTAssertNil(page.reader.view)
      await page.reader.toggle(for: page)
      XCTAssertTrue(page.reader.unavailable)
      XCTAssertTrue(page.displayedView === page.webView)
    }
    await browser.flush()
    XCTAssertFalse(browser.library.history.contains { $0.url.query == "private=true" })
  }

  @MainActor
  func testReaderDistinguishesArticleFromIndexAndRecoversItsSource() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/article.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.canToggleReader }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(browser.selectedPage)
    let prose = String(repeating: "The field crew checked the planting dates and recorded the rain. ", count: 3)
    func setBody(_ html: String) async throws {
      _ = try await page.webView.callAsyncJavaScript("document.body.innerHTML = html; return true",
        arguments: ["html": html], in: nil, contentWorld: .defaultClient)
    }

    let card = "<article><h2><a href='/second.html'>Weekly report</a></h2><p>\(prose)</p></article>"
    let wrappedCard = "<article><a href='/second.html'><h2>Weekly report</h2></a><p>\(prose)</p></article>"
    for teaser in [card, wrappedCard] {
      try await setBody(String(repeating: teaser, count: 4))
      await page.reader.toggle(for: page)
      XCTAssertTrue(page.reader.unavailable)
    }
    try await setBody("<article><p>\(String(repeating: " ", count: 400))<a href='/'>Index</a></p></article>")
    await page.reader.toggle(for: page)
    XCTAssertNil(page.reader.view)

    try await setBody("""
      <main><header><h1>Planting calendar</h1></header><section><p>\(prose)</p><p>\(prose)</p>
      <figure><a href="/second.html"><img alt="Regional planting table"></a></figure>
      <details><summary>Field appendix</summary><p>Closed discussion</p></details></section></main>
      """)
    await page.reader.toggle(for: page)
    let visible = await waitUntil { page.reader.view != nil && page.reader.view?.isLoading == false }
    XCTAssertTrue(visible)
    let reader = try XCTUnwrap(page.reader.view)
    let heading = try await reader.evaluateJavaScript("document.querySelector('h1').textContent")
    XCTAssertEqual(heading as? String, "Planting calendar")
    let link = try await reader.evaluateJavaScript("document.querySelector('a').textContent")
    XCTAssertEqual(link as? String, "Regional planting table")
    let text = try await reader.evaluateJavaScript("document.body.innerText") as? String ?? ""
    XCTAssertTrue(text.contains("Field appendix"))
    XCTAssertFalse(text.contains("Closed discussion"))
    page.reader.webViewWebContentProcessDidTerminate(reader)
    XCTAssertTrue(page.displayedView === page.webView)
    try await setBody("<article><h1>Harvest log</h1><div>\(prose)</div><div>\(prose)</div></article>")
    await page.reader.toggle(for: page)
    XCTAssertNotNil(page.reader.view)
    await browser.flush()
  }

  @MainActor
  func testPrintUsesSelectedPageAndSavesPaginatedPDFInRegularAndPrivateTabs() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    XCTAssertNil(browser.printOperation())
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    for isPrivate in [false, true] {
      if isPrivate { browser.openPrivateTab() }
      browser.addressText = "http://127.0.0.1:8765/print.html?private=\(isPrivate)"
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.selectedPage?.webView.title == "Print fixture" && !browser.status.isLoading
      }
      XCTAssertTrue(loaded)
      let webView = try XCTUnwrap(browser.selectedPage?.webView)
      window.contentView = webView
      let operation = try XCTUnwrap(browser.printOperation())
      if isPrivate { XCTAssertEqual(operation.jobTitle, "Private Page") }
      let destination = directory.appendingPathComponent("fixture-\(isPrivate).pdf")
      operation.printInfo.jobDisposition = .save
      operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destination
      operation.showsPrintPanel = false
      operation.showsProgressPanel = false
      let completion = PrintCompletion()
      operation.runModal(for: window, delegate: completion,
                         didRun: #selector(PrintCompletion.finished(_:success:context:)), contextInfo: nil)
      await fulfillment(of: [completion.done], timeout: 12)
      XCTAssertTrue(completion.succeeded)
      let pdf = try XCTUnwrap(PDFDocument(url: destination))
      XCTAssertEqual(pdf.pageCount, 2)
      let firstPage = try XCTUnwrap(pdf.page(at: 0)?.string)
      XCTAssertTrue(firstPage.contains(isPrivate ? "Private notebook" : "Field notebook"))
      XCTAssertTrue(firstPage.contains("First page specimen."))
      XCTAssertTrue(pdf.page(at: 1)?.string?.contains("Last page specimen.") == true)
    }
    await browser.flush()
    XCTAssertFalse(browser.library.history.contains { $0.url.query == "private=true" })
  }

  func testStoreFetcherDistinguishesNoPackageFromInvalidResponses() throws {
    let url = try XCTUnwrap(URL(string: "https://clients2.google.com/service/update2/crx"))
    for status in [200, 204, 503] {
      let response = try XCTUnwrap(
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
      switch status {
      case 200:
        XCTAssertNoThrow(try ChromeStoreFetcher.validate(response))
      case 204:
        XCTAssertThrowsError(try ChromeStoreFetcher.validate(response)) {
          XCTAssertEqual($0 as? ChromeStoreFetcher.Failure, .noPackageAvailable)
        }
      default:
        XCTAssertThrowsError(try ChromeStoreFetcher.validate(response)) {
          XCTAssertEqual($0 as? ChromeStoreFetcher.Failure, .invalidResponse)
        }
      }
    }
  }

  func testChromeStoreRequestUsesCurrentPackageSelectionVersion() throws {
    let id = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    let url = try XCTUnwrap(URL(string: "https://chromewebstore.google.com/detail/\(id)"))
    let listing = try XCTUnwrap(ChromeWebStoreListing(url: url))
    let request = try XCTUnwrap(ChromeStoreFetcher.request(for: listing))
    let endpoint = try XCTUnwrap(request.url)
    let components = try XCTUnwrap(URLComponents(url: endpoint, resolvingAgainstBaseURL: false))
    let query = try XCTUnwrap(components.queryItems)

    XCTAssertEqual(components.scheme, "https")
    XCTAssertEqual(components.host, "clients2.google.com")
    XCTAssertEqual(components.path, "/service/update2/crx")
    XCTAssertEqual(
      query,
      [
        .init(name: "response", value: "redirect"),
        .init(name: "acceptformat", value: "crx3"),
        .init(name: "prodversion", value: "159.0.8154.34"),
        .init(name: "x", value: "id=\(id)&uc"),
      ])
    XCTAssertEqual(request.allHTTPHeaderFields, ["User-Agent": "Sight"])
  }

  #if DEBUG
    @MainActor
    func testExtensionRollbackRetainsOnlyWholeSiteGrantsAuthorizedByBothPackages() async throws {
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let id = "eoemfhdhjljebpgehmdkfhfmlajebcdi"
      let origin = "https://example.com"
      let retained = try XCTUnwrap(URL(string: "\(origin)/private/report"))
      let excluded = try XCTUnwrap(URL(string: "\(origin)/public/report"))
      let subdomain = try XCTUnwrap(URL(string: "https://child.example.com/private/report"))
      let otherScheme = try XCTUnwrap(URL(string: "http://example.com/private/report"))
      let removed = "https://removed.example"
      let install = directory.appendingPathComponent("Extensions").appendingPathComponent(id)
      let previousID = UUID()
      let keyHash = Data(repeating: 1, count: 32)

      func store(_ version: String, hosts: [String], packageID: UUID? = nil) throws
        -> ExtensionManager.Item
      {
        let root =
          packageID.map { install.appendingPathComponent(".package-\($0.uuidString)") }
          ?? install
        let resources = root.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
          "manifest_version": 3, "name": "Scoped fixture", "version": version,
          "description": "Synthetic fixture", "version_name": "Stable", "host_permissions": hosts,
          "permissions": ["activeTab"],
        ]).write(to: resources.appendingPathComponent("manifest.json"))
        return ExtensionManager.Item(
          id: id, name: "Scoped fixture", version: "Stable", permissions: ["activeTab"],
          requestedHosts: hosts.sorted(), developer: false, keyHash: keyHash, packageID: packageID)
      }

      let previousPattern = "*://*.example.com/private/*"
      let pattern = try WKWebExtension.MatchPattern(string: previousPattern)
      XCTAssertTrue(pattern.matches(retained, options: []))
      XCTAssertFalse(pattern.matches(try XCTUnwrap(URL(string: origin)), options: []))
      let common = "https://common.example"
      let expanded = "https://expanded.example"
      let disjoint = "https://disjoint.example"
      let previous = try store(
        "1.0",
        hosts: [
          previousPattern, "\(common)/*", "\(expanded)/*", "\(disjoint)/before/*",
        ], packageID: previousID)
      var current = try store(
        "2.0",
        hosts: [
          "\(origin)/*", "\(removed)/*", "\(common)/*", "\(expanded)/after/*",
          "\(disjoint)/after/*",
        ])
      current.previous = try XCTUnwrap(ExtensionManager.Package(previous))
      current.sites = [origin, removed, common, expanded, disjoint]
      try JSONEncoder().encode(current).write(to: install.appendingPathComponent("install.json"))

      let browser = BrowserController(
        sessionDirectory: directory, profileDefaults: defaults, enableExtensions: true)
      await browser.start()
      let manager = try XCTUnwrap(browser.extensions)
      XCTAssertTrue(
        try XCTUnwrap(manager.controller.extensionContexts.first).hasAccess(to: excluded))

      XCTAssertEqual(manager.items.first?.packageVersion, "2.0")
      let scopedURL = try XCTUnwrap(URL(string: "\(expanded)/after/item"))
      XCTAssertFalse(manager.canAllow(id, on: scopedURL))
      XCTAssertFalse(manager.siteIsAllowed(current, on: scopedURL))
      XCTAssertFalse(
        try XCTUnwrap(manager.controller.extensionContexts.first).hasAccess(to: scopedURL))

      await manager.rollBack(id)

      let restored = try XCTUnwrap(manager.items.first)
      XCTAssertEqual(restored.packageVersion, "1.0")
      XCTAssertEqual(restored.version, "Stable")
      XCTAssertEqual(restored.sites, [common])
      let context = try XCTUnwrap(manager.controller.extensionContexts.first)
      XCTAssertEqual(
        context.grantedPermissionMatchPatterns.keys.map(\.string),
        [
          "\(common)/*"
        ])
      XCTAssertFalse(context.hasAccess(to: retained))
      XCTAssertTrue(context.hasAccess(to: try XCTUnwrap(URL(string: "\(common)/page"))))
      XCTAssertFalse(context.hasAccess(to: excluded))
      XCTAssertFalse(context.hasAccess(to: subdomain))
      XCTAssertFalse(context.hasAccess(to: otherScheme))
    }

    @MainActor
    func testVerifiedExtensionUpdateReviewRollbackAndInterruptedCheck() async throws {
      let id = "eoemfhdhjljebpgehmdkfhfmlajebcdi"
      let key =
        "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEL5CyMKiUgo57BHpsgnlCeCrtWHPdgdzKhc0/"
        + "wDuM3YYdbSmuedS7FYxWoQtsGgFesXTMRbNRqeQfk4vhwubu3g=="
      let update = """
        Q3IyNAMAAAC/AAAAGqYBClswWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQvkLIwqJSCjnsEemyCeUJ4Ku1Yc92B3MqFzT/A
        O4zdhh1tKa551LsVjFahC2waAV6xdMxFs1Gp5B+Ti+HC5u7eEkcwRQIgLv/Rzj9ADDpZzKqFjDCy4k9DKxqm9qyky18iTaRo
        YloCIQCR3kTTDXDY7aZNRm1FOKjIySaWJYj0bcoHJPHtdxdqEILxBBIKEE5MVzeblB9kfDpXXLCUEjhQSwMEFAAAAAgAAAAh
        AGVYAfhjAAAAegAAAA0AAABtYW5pZmVzdC5qc29uTYvBCsIwEAV/Rd65iOgtv1F6EpHQvLZ7SBp2V6mU/rtKQTzOMLMixyID
        ze9PqslcEC4NSsxEQFdTdB4GWfyhRINfg/Px9OFE61Wq7659FZ/o0v8dlZrFvpMhXGE+axyJ2/YGUEsBAhQDFAAAAAgAAAAh
        AGVYAfhjAAAAegAAAA0AAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0Lmpzb25QSwUGAAAAAAEAAQA7AAAAjgAAAAAA
        """
      let newer = """
        Q3IyNAMAAAC/AAAAGqYBClswWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQvkLIwqJSCjnsEemyCeUJ4Ku1Yc92B3MqFzT/A
        O4zdhh1tKa551LsVjFahC2waAV6xdMxFs1Gp5B+Ti+HC5u7eEkcwRQIhAKWoDMduF0WxjISlF0yy+teWGrt33TTGPvSVZ/z1
        CGAzAiADDNMsuKivs+oALpd5ERUEjL2eLhfAy84T3xJu0lTrAILxBBIKEE5MVzeblB9kfDpXXLCUEjhQSwMEFAAAAAgAAAAh
        AHhGqRddAAAAdwAAAA0AAABtYW5pZmVzdC5qc29uTYvBCkBAFEV/RXctKbv5DVlJGjx5ixnTvEck/46ULM/pnAPOeh5JtF0p
        Cs8epkjhrSMYVGGwSsnImy6RkOJrUGT5zQNJHzno68rd60TK/e8IFB3LMwlMDbWdoDkvUEsBAhQDFAAAAAgAAAAhAHhGqRdd
        AAAAdwAAAA0AAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0Lmpzb25QSwUGAAAAAAEAAQA7AAAAiAAAAAAA
        """
      let updateBytes = try XCTUnwrap(
        Data(base64Encoded: update, options: .ignoreUnknownCharacters))
      let newerBytes = try XCTUnwrap(Data(base64Encoded: newer, options: .ignoreUnknownCharacters))
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let install = directory.appendingPathComponent("Extensions").appendingPathComponent(id)
      let resources = install.appendingPathComponent("Resources")
      let record = install.appendingPathComponent("install.json")
      try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
      try Data(
        """
        {"manifest_version":3,"name":"Update fixture","version":"1.0",
         "description":"Synthetic fixture","key":"\(key)"}
        """.utf8
      ).write(to: resources.appendingPathComponent("manifest.json"))
      let legacy = ExtensionManager.Item(
        id: id, name: "Update fixture", version: "1.0", permissions: [], requestedHosts: [],
        developer: false)
      try JSONEncoder().encode(legacy).write(to: record)

      let browser = BrowserController(
        sessionDirectory: directory, profileDefaults: defaults, enableExtensions: true)
      await browser.start()
      let manager = try XCTUnwrap(browser.extensions)
      let device = browser.deviceStorage
      let windowID = try await device.stores(for: nil).session.createWindow(from: browser.session)
      let secondary = BrowserController(deviceStorage: device, windowID: windowID, enableExtensions: true)
      await secondary.start()
      let sibling = try XCTUnwrap(secondary.extensions)
      let stored = try JSONDecoder().decode(
        ExtensionManager.Item.self, from: Data(contentsOf: record))
      let pin = try XCTUnwrap(stored.keyHash)
      XCTAssertEqual(pin, VerifiedCRX.developerKeyHash(manifestKey: key, extensionID: id))
      XCTAssertEqual(manager.controller.extensionContexts.first?.webExtension.displayVersion, "1.0")

      await manager.checkForUpdate(id) { listing, expected in
        XCTAssertEqual(expected, pin)
        return try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: expected)
      }
      XCTAssertEqual(manager.review?.additions, ["Required capability: storage"])
      XCTAssertEqual(manager.items.first?.version, "1.0")
      manager.discardReview()
      XCTAssertEqual(manager.items.first?.version, "1.0")

      await manager.checkForUpdate(id) { listing, pin in
        await sibling.setEnabled(false, for: id)
        XCTAssertTrue(Task.isCancelled)
        return try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: pin)
      }
      XCTAssertNil(manager.review)
      XCTAssertEqual(manager.items.first?.enabled, false)
      await manager.setEnabled(true, for: id)

      await manager.checkForUpdate(id) { listing, pin in
        try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: pin)
      }
      let before = try Data(contentsOf: record)
      try FileManager.default.removeItem(at: record)
      try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
      await manager.approve()
      XCTAssertEqual(manager.items.first?.version, "1.0")
      XCTAssertEqual(manager.controller.extensionContexts.first?.webExtension.displayVersion, "1.0")
      try FileManager.default.removeItem(at: record)
      try before.write(to: record)

      await manager.checkForUpdate(id) { listing, pin in
        try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: pin)
      }
      await manager.approve()
      XCTAssertEqual(sibling.items.first?.packageVersion, "2.0")
      XCTAssertTrue(sibling.controller.extensionContexts.first === manager.controller.extensionContexts.first)
      XCTAssertEqual(manager.items.first?.previous?.packageVersion, "1.0")
      await manager.checkForUpdate(id) { listing, pin in
        try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: pin)
      }
      XCTAssertNil(manager.review)
      XCTAssertEqual(manager.updateStatus, "This extension is already up to date.")
      await manager.checkForUpdate(id) { listing, pin in
        try VerifiedCRX(data: newerBytes, listing: listing, developerKeyHash: pin)
      }
      await manager.approve()
      XCTAssertEqual(manager.items.first?.version, "3.0")
      XCTAssertEqual(manager.items.first?.previous?.version, "2.0")
      XCTAssertFalse(FileManager.default.fileExists(atPath: resources.path))

      await manager.checkForUpdate(id) { listing, pin in
        try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: pin)
      }
      XCTAssertNil(manager.review)
      XCTAssertEqual(manager.items.first?.version, "3.0")
      // A fresh restore reads disk only after every default-profile window has left.
      await secondary.createProfile("Secondary restart fixture")
      let interrupted = install.appendingPathComponent(".package-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: interrupted, withIntermediateDirectories: false)
      await browser.createProfile("Other profile")
      XCTAssertTrue(browser.extensions?.items.isEmpty == true)
      await browser.selectProfile(nil)
      let restored = try XCTUnwrap(browser.extensions)
      XCTAssertFalse(FileManager.default.fileExists(atPath: interrupted.path))
      XCTAssertEqual(restored.items.first?.version, "3.0")
      await restored.rollBack(id)
      XCTAssertEqual(restored.items.first?.version, "2.0")
      XCTAssertNil(restored.items.first?.previous)
      let reverted = try XCTUnwrap(restored.controller.extensionContexts.first)
      XCTAssertEqual(reverted.webExtension.version, "2.0")
      XCTAssertTrue(reverted.grantedPermissions.isEmpty)

      await browser.createProfile("Re-enrollment fixture")
      var unpinned = try JSONDecoder().decode(
        ExtensionManager.Item.self, from: Data(contentsOf: record))
      unpinned.keyHash = nil
      try JSONEncoder().encode(unpinned).write(to: record, options: .atomic)
      await browser.selectProfile(nil)
      let legacyManager = try XCTUnwrap(browser.extensions)
      XCTAssertNil(legacyManager.items.first?.keyHash)
      await legacyManager.checkForUpdate(id) { listing, expected in
        XCTAssertNil(expected)
        return try VerifiedCRX(data: updateBytes, listing: listing, developerKeyHash: expected)
      }
      XCTAssertEqual(legacyManager.review?.reenrolling, true)
      XCTAssertNil(legacyManager.items.first?.keyHash)
      await legacyManager.approve()
      XCTAssertEqual(legacyManager.items.first?.keyHash, pin)
      XCTAssertNil(legacyManager.items.first?.previous)
    }

    @MainActor
    func testSafariCompatibleUserAgentMatchesAcrossPagesPopupAndWorker() async throws {
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let fixture = directory.appendingPathComponent("Fixture", isDirectory: true)
      try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
      let manifest = """
        {
          "manifest_version": 3,
          "name": "Sight user agent fixture",
          "version": "1.0",
          "description": "Checks the user agent of extension pages and workers.",
          "action": { "default_popup": "popup.html" },
          "background": { "service_worker": "worker.js" }
        }
        """
      let worker = """
        browser.runtime.onMessage.addListener(message => {
          if (message === 'userAgent') return Promise.resolve(navigator.userAgent);
        });
        """
      for (name, contents) in [
        "manifest.json": manifest, "popup.html": "<title>User Agent Fixture</title><body style='width:180px;height:90px'>Fixture action</body>",
        "worker.js": worker,
      ] {
        try Data(contents.utf8).write(to: fixture.appendingPathComponent(name))
      }

      let browser = BrowserController(
        sessionDirectory: directory, profileDefaults: defaults, enableExtensions: true)
      await browser.start()
      await browser.createProfile("User agent fixture")
      let profileID = try XCTUnwrap(browser.profile.id)
      browser.addressText = "http://127.0.0.1:8765/index.html"
      XCTAssertTrue(browser.submitAddress())
      let pageReady = await waitUntil { browser.status.committedURL?.path == "/index.html" }
      XCTAssertTrue(pageReady)
      let page = try XCTUnwrap(browser.selectedPage?.webView)
      let userAgent = try await page.evaluateJavaScript("navigator.userAgent") as? String
      let regularUserAgent = try XCTUnwrap(userAgent)
      XCTAssertNotNil(
        regularUserAgent.range(
          of: #" Version/[0-9]+ Safari/605\.1\.15$"#, options: .regularExpression))
      let safariVersion =
        Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"]
        as? String
      if let safariMajor = safariVersion?.split(separator: ".").first {
        XCTAssertTrue(regularUserAgent.hasSuffix(" Version/\(safariMajor) Safari/605.1.15"))
      }

      let manager = try XCTUnwrap(browser.extensions)
      await manager.prepareDeveloperInstall(from: fixture)
      await manager.approve()
      let context = try XCTUnwrap(manager.controller.extensionContexts.first)
      let tab = try XCTUnwrap(manager.activeTab(for: context))
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 160),
                            styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let button = NSButton(title: "Open action", target: nil, action: nil)
      let stack = NSStackView(views: [button, page])
      stack.orientation = .vertical
      window.contentView = stack
      window.makeKeyAndOrderFront(nil)
      let action = try XCTUnwrap(context.action(for: tab))
      XCTAssertTrue(action.presentsPopup)
      let shown = expectation(forNotification: NSPopover.didShowNotification, object: nil)
      let item = try XCTUnwrap(manager.items.first)
      manager.runAction(item.id, anchoredAt: button)
      XCTAssertTrue(manager.needsPopupAnchor)
      await fulfillment(of: [shown], timeout: 8)
      XCTAssertTrue(manager.needsPopupAnchor)
      action.popupPopover?.close()
      let released = await waitUntil { !manager.needsPopupAnchor }
      XCTAssertTrue(released)

      let popup = try XCTUnwrap(context.action(for: tab)?.popupWebView)
      XCTAssertEqual(page.configuration.websiteDataStore.identifier, profileID)
      XCTAssertEqual(popup.configuration.websiteDataStore.identifier, profileID)
      let popupReady = await waitUntil { popup.title == "User Agent Fixture" }
      XCTAssertTrue(popupReady)
      let popupUserAgent = try await popup.evaluateJavaScript("navigator.userAgent") as? String
      XCTAssertEqual(popupUserAgent, regularUserAgent)
      let queryWorker = """
        return await Promise.race([
          browser.runtime.sendMessage('userAgent'),
          new Promise((_, reject) => setTimeout(() => reject(new Error('Worker did not reply')), 5000))
        ]);
        """
      let workerUserAgent =
        try await popup.callAsyncJavaScript(queryWorker, contentWorld: .page) as? String
      XCTAssertEqual(workerUserAgent, regularUserAgent)

      browser.openPrivateTab()
      browser.addressText = "http://127.0.0.1:8765/second.html"
      XCTAssertTrue(browser.submitAddress())
      let privatePageReady = await waitUntil { browser.status.committedURL?.path == "/second.html" }
      XCTAssertTrue(privatePageReady)
      let privatePage = try XCTUnwrap(browser.selectedPage?.webView)
      let privateUserAgent =
        try await privatePage.evaluateJavaScript("navigator.userAgent") as? String
      XCTAssertEqual(privateUserAgent, regularUserAgent)
      XCTAssertNil(privatePage.configuration.webExtensionController)
    }

    @MainActor
    func testExtensionOptionsAndTabRequestsStayInRegularProfile() async throws {
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let fixture = directory.appendingPathComponent("Fixture", isDirectory: true)
      try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
      let manifest = """
        {
          "manifest_version": 3,
          "name": "Sight options fixture",
          "version": "1.0",
          "options_ui": { "page": "options.html", "open_in_tab": true }
        }
        """
      try Data(manifest.utf8).write(to: fixture.appendingPathComponent("manifest.json"))
      try Data("<title>Fixture Options</title>".utf8)
        .write(to: fixture.appendingPathComponent("options.html"))
      let browser = BrowserController(
        sessionDirectory: directory, profileDefaults: defaults, enableExtensions: true)
      await browser.start()
      await browser.createProfile("Options test")
      let profile = try XCTUnwrap(browser.profile.id)
      let manager = try XCTUnwrap(browser.extensions)
      await manager.prepareDeveloperInstall(from: fixture)
      await manager.approve()
      let context = try XCTUnwrap(manager.controller.extensionContexts.first)
      let optionsURL = try XCTUnwrap(context.optionsPageURL)
      let originalCount = browser.session.tabs.count
      manager.host.webExtensionController(manager.controller, openOptionsPageFor: context) {
        XCTAssertNil($0)
      }
      let loaded = await waitUntil {
        browser.status.committedURL == optionsURL && !browser.status.isLoading
      }
      XCTAssertTrue(loaded)
      XCTAssertEqual(browser.session.tabs.count, originalCount + 1)
      XCTAssertFalse(browser.isPrivateSelection)
      let optionsTab = try XCTUnwrap(manager.activeTab(for: context))
      XCTAssertEqual(optionsTab.url?(for: context), optionsURL)
      // WebKit can deliver the document title after the main-frame finish.
      let publishedTitle = await waitUntil { optionsTab.title?(for: context) == "Fixture Options" }
      XCTAssertTrue(publishedTitle)
      let optionsID = try XCTUnwrap(browser.session.selectedID)
      let page = try XCTUnwrap(browser.selectedPage?.webView)
      let fixtureURL = "http://127.0.0.1:8765/index.html"
      let createdTabID = try await page.callAsyncJavaScript(
        "return (await browser.tabs.create({url: target, active: false})).id;",
        arguments: ["target": fixtureURL], contentWorld: .page)
      _ = try XCTUnwrap(createdTabID as? NSNumber)
      XCTAssertEqual(browser.profile.id, profile)
      XCTAssertEqual(browser.session.selectedID, optionsID)
      XCTAssertEqual(browser.session.tabs.count, originalCount + 2)
      XCTAssertTrue(browser.session.tabs.allSatisfy { !$0.isPrivate })

      browser.closeTab(optionsID)
      browser.reopenTab()
      let reopened = await waitUntil {
        browser.status.committedURL == optionsURL && !browser.status.isLoading
      }
      XCTAssertTrue(reopened)
      XCTAssertEqual(browser.session.selectedID, optionsID)
      let localWorkspace = browser.session
      let workspace = try WorkspaceArchive.encode(browser.session)
      let imported = try WorkspaceArchive.decode(workspace)
      let importedHere = await browser.importWorkspace(imported)
      XCTAssertTrue(importedHere)
      XCTAssertEqual(browser.session.selectedID, optionsID)
      XCTAssertNil(browser.session.tab(optionsID)?.url)
      XCTAssertNil(browser.session.tab(optionsID)?.title)
      XCTAssertNil(browser.selectedPage)

      browser.openPrivateTab()
      let count = browser.session.tabs.count
      manager.host.webExtensionController(manager.controller, openOptionsPageFor: context) {
        XCTAssertNotNil($0)
      }
      XCTAssertEqual(browser.session.tabs.count, count)

      await browser.selectProfile(nil)
      let importedElsewhere = await browser.importWorkspace(localWorkspace)
      XCTAssertTrue(importedElsewhere)
      XCTAssertEqual(browser.session, imported)
    }

    @MainActor
    func testExtensionOptionsSurviveLoadFailureAndDisableUntilUninstalled() async throws {
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let id = "abcdefghijklmnopabcdefghijklmnop"
      let install = directory.appendingPathComponent("Extensions").appendingPathComponent(id)
      let resources = install.appendingPathComponent("Resources")
      try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
      let name = "Saved options fixture"
      let manifest = """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "1.0",
          "options_ui": { "page": "options.html", "open_in_tab": true }
        }
        """
      let manifestFile = resources.appendingPathComponent("manifest.json")
      try Data(manifest.utf8).write(to: manifestFile)
      try Data("<title>Saved Options</title>".utf8)
        .write(to: resources.appendingPathComponent("options.html"))
      let record = install.appendingPathComponent("install.json")
      let item = ExtensionManager.Item(
        id: id, name: name, version: "1.0", permissions: [], requestedHosts: [], developer: false)
      try JSONEncoder().encode(item).write(to: record)

      let store = SessionStore(directory: directory)
      let browser = BrowserController(
        store: store, sessionDirectory: directory, profileDefaults: defaults,
        enableExtensions: true)
      await browser.start()
      let manager = try XCTUnwrap(browser.extensions)
      let context = try XCTUnwrap(manager.controller.extensionContexts.first)
      let url = try XCTUnwrap(context.optionsPageURL)
      var saved = BrowserSession()
      let closed = saved.open(url: url)
      saved.update(closed, url: url, title: "Closed Options")
      saved.close(closed)
      let open = saved.open(url: url)
      saved.update(open, url: url, title: "Saved Options")
      await browser.flush()
      try await store.save(saved)
      await browser.createProfile("Other profile")

      let mismatched = manifest.replacingOccurrences(of: "\"1.0\"", with: "\"2.0\"")
      try Data(mismatched.utf8).write(to: manifestFile)
      let otherProfile = browser.profile.id
      await browser.selectProfile(nil)
      let failedManager = try XCTUnwrap(browser.extensions)
      XCTAssertTrue(failedManager.items.first?.enabled == true)
      XCTAssertTrue(failedManager.controller.extensionContexts.isEmpty)
      XCTAssertTrue(browser.status.extensionPageUnavailable)
      XCTAssertNil(browser.selectedPage)
      XCTAssertEqual(browser.session.tab(open)?.url, url)
      XCTAssertEqual(browser.session.tab(open)?.title, "Saved Options")
      await browser.flush()
      let diskAfterFailure = try await store.load(allowExtensionPages: true)
      XCTAssertEqual(diskAfterFailure, .restored(saved))

      await browser.selectProfile(otherProfile)
      try Data(manifest.utf8).write(to: manifestFile)
      await browser.selectProfile(nil)
      let restored = await waitUntil {
        browser.status.committedURL == url && !browser.status.isLoading
      }
      XCTAssertTrue(restored)
      XCTAssertEqual(browser.session.selectedID, open)
      XCTAssertTrue(browser.library.history.isEmpty)

      let restoredManager = try XCTUnwrap(browser.extensions)
      await restoredManager.setEnabled(false, for: id)
      XCTAssertEqual(browser.session.tab(open)?.url, url)
      XCTAssertNil(browser.selectedPage)
      XCTAssertTrue(browser.status.extensionPageUnavailable)

      await browser.selectProfile(otherProfile)
      await browser.selectProfile(nil)
      XCTAssertTrue(browser.status.extensionPageUnavailable)
      browser.reopenTab()
      XCTAssertEqual(browser.session.selectedID, closed)
      XCTAssertEqual(browser.session.tab(closed)?.url, url)
      XCTAssertEqual(browser.session.tab(closed)?.title, "Closed Options")
      XCTAssertTrue(browser.status.extensionPageUnavailable)
      let disabledManager = try XCTUnwrap(browser.extensions)
      await disabledManager.setEnabled(true, for: id)
      let reopened = await waitUntil {
        browser.status.committedURL == url && !browser.status.isLoading
      }
      XCTAssertTrue(reopened)
      XCTAssertFalse(browser.status.extensionPageUnavailable)

      browser.closeTab(closed)
      await disabledManager.remove(id)
      XCTAssertNil(browser.session.tab(open)?.url)
      XCTAssertNil(browser.session.tab(open)?.title)
      await browser.flush()
      guard case .restored(var written) = try await store.load(allowExtensionPages: true) else {
        return XCTFail("Expected the workspace saved after uninstall")
      }
      XCTAssertNil(written.tab(open)?.url)
      XCTAssertEqual(written.reopenLast(), closed)
      XCTAssertNil(written.tab(closed)?.url)
      XCTAssertNil(written.tab(closed)?.title)

      browser.reopenTab()
      XCTAssertNil(browser.session.tab(closed)?.url)
      XCTAssertNil(browser.selectedPage)
      XCTAssertFalse(browser.status.extensionPageUnavailable)
    }

    @MainActor
    func testExtensionManagerRequiresReviewAndKeepsUnpackedInstallProfileLocal() async throws {
      let directory = temporaryDirectory()
      let suite = directory.lastPathComponent
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
      }
      let fixture = directory.appendingPathComponent("Fixture", isDirectory: true)
      try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
      let manifest = """
        {
          "manifest_version": 3,
          "name": "Sight review fixture",
          "version": "1.0",
          "permissions": ["storage"],
          "host_permissions": ["<all_urls>"],
          "action": { "default_title": "Fixture" }
        }
        """
      try Data(manifest.utf8).write(to: fixture.appendingPathComponent("manifest.json"))
      let browser = BrowserController(
        sessionDirectory: directory, profileDefaults: defaults, enableExtensions: true)
      await browser.start()
      let manager = try XCTUnwrap(browser.extensions)
      let site = try XCTUnwrap(URL(string: "https://example.com/"))

      await manager.prepareDeveloperInstall(from: fixture)
      let review = try XCTUnwrap(manager.review)
      XCTAssertEqual(review.item.permissions, ["storage"])
      XCTAssertTrue(manager.controller.extensionContexts.isEmpty)
      manager.discardReview()
      await manager.approve()
      XCTAssertTrue(manager.items.isEmpty)

      await manager.prepareDeveloperInstall(from: fixture)
      await manager.approve()
      let item = try XCTUnwrap(manager.items.first)
      let context = try XCTUnwrap(manager.controller.extensionContexts.first)
      XCTAssertFalse(context.hasAccess(to: site))
      XCTAssertTrue(manager.hasAction(item.id))

      let fixtureSite = try XCTUnwrap(URL(string: "http://localhost:8765/index.html"))
      let otherScheme = try XCTUnwrap(URL(string: "https://localhost:8765/"))
      let subdomain = try XCTUnwrap(URL(string: "http://child.localhost:8765/"))
      browser.addressText = fixtureSite.absoluteString
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.status.committedURL == fixtureSite && !browser.status.isLoading
      }
      XCTAssertTrue(loaded)
      manager.setSite(true, for: item.id, url: fixtureSite)
      XCTAssertTrue(context.hasAccess(to: fixtureSite))
      XCTAssertFalse(context.hasAccess(to: otherScheme))
      XCTAssertFalse(context.hasAccess(to: subdomain))
      manager.setSite(false, for: item.id, url: fixtureSite)
      XCTAssertFalse(context.hasAccess(to: fixtureSite))

      let originalSpace = browser.session.selectedSpaceID
      let originalTab = try XCTUnwrap(manager.activeTab(for: context))
      browser.createSpace("Other Space")
      browser.openRegularTab()
      XCTAssertEqual(manager.tabs(for: context).count, 2)
      XCTAssertTrue(manager.tabs(for: context).contains { $0 === originalTab })
      browser.selectSpace(originalSpace)
      XCTAssertTrue(manager.activeTab(for: context) === originalTab)

      let pin = try XCTUnwrap(browser.session.selectedID)
      XCTAssertNotNil(browser.selectedPage)
      browser.togglePin(pin)
      browser.openRegularTab()
      XCTAssertFalse(manager.activeTab(for: context) === originalTab)
      browser.goToPinHome(pin)
      XCTAssertEqual(browser.session.selectedID, pin)
      XCTAssertTrue(manager.activeTab(for: context) === originalTab)

      await manager.setEnabled(false, for: item.id)
      XCTAssertTrue(manager.controller.extensionContexts.isEmpty)
      await manager.setEnabled(true, for: item.id)
      XCTAssertEqual(manager.controller.extensionContexts.count, 1)
      await manager.remove(item.id)
      XCTAssertTrue(manager.items.isEmpty)
      XCTAssertTrue(manager.controller.extensionContexts.isEmpty)

      await manager.prepareDeveloperInstall(from: fixture)
      await manager.approve()
      browser.openPrivateTab()
      await manager.prepareDeveloperInstall(from: fixture)
      XCTAssertNil(manager.review)
      await browser.createProfile("Fixture")
      let other = try XCTUnwrap(browser.extensions)
      XCTAssertFalse(other.controller === manager.controller)
      XCTAssertTrue(other.items.isEmpty)
      XCTAssertTrue(manager.controller.extensionContexts.isEmpty)
      await browser.selectProfile(nil)
      XCTAssertTrue(browser.extensions?.items.isEmpty == true)
    }
  #endif

  #if DEBUG
    @MainActor
    func testProfileExtensionHostSharesGrantsAndKeepsPinnedTabHandlesWindowLocal() async throws {
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let device = DeviceProfileStorage(directory: directory)
      let first = BrowserController(deviceStorage: device, windowID: nil, enableExtensions: true)
      await first.start()
      await first.createProfile("Shared")
      let shared = try XCTUnwrap(first.profile.id)
      removeProfileAfterTest(shared)
      let address = URL(string: "http://127.0.0.1:8765/index.html")!
      func visit(_ window: BrowserController, _ path: String) async throws -> WKWebView {
        let url = address.appending(queryItems: [.init(name: "visit", value: path)])
        window.addressText = url.absoluteString
        XCTAssertTrue(window.submitAddress())
        let loaded = await waitUntil { window.status.committedURL == url && !window.status.isLoading }
        XCTAssertTrue(loaded)
        return try XCTUnwrap(window.selectedPage?.webView)
      }
      func marked(_ page: WKWebView) async throws -> Bool {
        try await page.evaluateJavaScript("document.documentElement.dataset.sightFixture === 'loaded'") as? Bool == true
      }
      _ = try await visit(first, "home")
      first.toggleSelectedPin()
      let pin = try XCTUnwrap(first.session.selectedID)
      let id = try await device.stores(for: shared).session.createWindow(from: first.session)
      let second = BrowserController(deviceStorage: device, windowID: id, profile: first.profile, enableExtensions: true)
      await second.start()
      second.selectTab(pin)
      let a = try XCTUnwrap(first.extensions)
      let b = try XCTUnwrap(second.extensions)
      XCTAssertTrue(a.controller === b.controller)
      let fixture = directory.appendingPathComponent("Fixture", isDirectory: true)
      try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
      try Data("""
        {"manifest_version":3,"name":"Two windows","version":"1",
         "options_ui":{"page":"options.html"},"host_permissions":["http://127.0.0.1/*"],"content_scripts":[
         {"matches":["http://127.0.0.1/*"],"js":["marker.js"],"run_at":"document_end"}]}
        """.utf8).write(to: fixture.appendingPathComponent("manifest.json"))
      try Data("document.documentElement.dataset.sightFixture = 'loaded';".utf8)
        .write(to: fixture.appendingPathComponent("marker.js"))
      try Data("<title>Two windows</title>".utf8).write(to: fixture.appendingPathComponent("options.html"))
      await b.prepareDeveloperInstall(from: fixture)
      await a.approve()
      XCTAssertTrue(a.items.isEmpty)
      await b.approve()
      let item = try XCTUnwrap(a.items.first)
      let context = try XCTUnwrap(b.controller.extensionContexts.first)
      XCTAssertEqual(a.host.webExtensionController(a.controller, openWindowsFor: context).count, 2)
      device.lastKeyBrowser = second
      XCTAssertTrue(a.host.webExtensionController(a.controller, focusedWindowFor: context) === b)
      let firstHandle = try XCTUnwrap(a.activeTab(for: context))
      let secondHandle = try XCTUnwrap(b.activeTab(for: context))
      XCTAssertFalse(firstHandle === secondHandle)
      XCTAssertTrue(firstHandle.window?(for: context) === a)
      XCTAssertTrue(secondHandle.window?(for: context) === b)
      let denied = try await marked(visit(second, "before-grant"))
      XCTAssertFalse(denied)
      a.setSite(true, for: item.id, url: address)
      let granted = try await marked(visit(second, "after-grant"))
      XCTAssertTrue(granted)
      b.setSite(false, for: item.id, url: address)
      let revoked = try await marked(visit(first, "after-revoke"))
      XCTAssertFalse(revoked)
      b.setSite(true, for: item.id, url: address)
      first.openPrivateTab()
      let privatePage = try await visit(first, "private")
      XCTAssertNil(privatePage.configuration.webExtensionController)
      let privateMark = try await marked(privatePage)
      XCTAssertFalse(privateMark)
      XCTAssertNil(a.activeTab(for: context))
      XCTAssertTrue(b.activeTab(for: context) === secondHandle)
      first.closeSelected()
      await a.setEnabled(false, for: item.id)
      XCTAssertTrue(b.controller.extensionContexts.isEmpty)
      let disabled = try await marked(visit(second, "disabled"))
      XCTAssertFalse(disabled)
      await b.setEnabled(true, for: item.id)
      let reenabled = try await marked(visit(first, "enabled"))
      XCTAssertTrue(reenabled)
      await first.createProfile("Other")
      removeProfileAfterTest(try XCTUnwrap(first.profile.id))
      XCTAssertFalse(first.extensions?.controller === b.controller)
      XCTAssertTrue(first.extensions?.items.isEmpty == true)
      XCTAssertNil(firstHandle.webView?(for: context))
      let retained = try await marked(visit(second, "sibling-departed"))
      XCTAssertTrue(retained)
      await first.selectProfile(shared)
      XCTAssertTrue(first.extensions?.controller === b.controller)
      device.lastKeyBrowser = second
      let enabledContext = try XCTUnwrap(b.controller.extensionContexts.first)
      let options = try XCTUnwrap(enabledContext.optionsPageURL)
      b.host.webExtensionController(b.controller, openOptionsPageFor: enabledContext) { XCTAssertNil($0) }
      let opened = await waitUntil { second.status.committedURL == options && !second.status.isLoading }
      XCTAssertTrue(opened)
      let optionsPage = try XCTUnwrap(second.selectedPage?.webView)
      let windowCount = try await optionsPage.callAsyncJavaScript(
        "return (await browser.windows.getAll()).length", contentWorld: .page)
      XCTAssertEqual(windowCount as? Int, 2)
      let before = first.session.tabs.count
      let routed = try await optionsPage.callAsyncJavaScript(
        """
        const current = await browser.windows.getCurrent();
        const other = (await browser.windows.getAll()).find(w => w.id !== current.id);
        const tab = await browser.tabs.create({windowId: other.id, active: false});
        return tab.windowId === other.id;
        """, contentWorld: .page)
      XCTAssertEqual(routed as? Bool, true)
      XCTAssertEqual(first.session.tabs.count, before + 1)
      await b.remove(item.id)
      XCTAssertTrue(first.extensions?.items.isEmpty == true)
      let removed = try await marked(visit(first, "uninstalled"))
      XCTAssertFalse(removed)
      await first.selectProfile(nil)
      await second.selectProfile(nil)
    }
  #endif

  @MainActor
  func testExtensionFixtureGrantsAndRevokesAccessWithoutSharingWithPrivateOrNamedProfiles()
    async throws
  {
    let directory = temporaryDirectory()
    let profileSuite = directory.lastPathComponent
    let defaults = try XCTUnwrap(UserDefaults(suiteName: profileSuite))
    defer {
      defaults.removePersistentDomain(forName: profileSuite)
      try? FileManager.default.removeItem(at: directory)
    }
    let fixture = directory.appendingPathComponent("Extension", isDirectory: true)
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
    let manifest = """
      {
        "manifest_version": 3,
        "name": "Sight permission fixture",
        "version": "1.0",
        "host_permissions": ["http://127.0.0.1/*"],
        "content_scripts": [{
          "matches": ["http://127.0.0.1/*"],
          "js": ["marker.js"],
          "run_at": "document_end"
        }]
      }
      """
    try Data(manifest.utf8).write(to: fixture.appendingPathComponent("manifest.json"))
    let marker = "document.documentElement.dataset.sightFixture = 'loaded';"
    try Data(marker.utf8).write(to: fixture.appendingPathComponent("marker.js"))
    let webExtension = try await WKWebExtension(resourceBaseURL: fixture)
    let context = WKWebExtensionContext(for: webExtension)
    context.hasAccessToPrivateData = false
    let extensions = WKWebExtensionController(configuration: .nonPersistent())
    try extensions.load(context)

    let browser = BrowserController(
      sessionDirectory: directory, profileDefaults: defaults,
      extensionControllerForProfile: { $0 == nil ? extensions : nil })
    await browser.start()
    let address = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let otherHost = try XCTUnwrap(URL(string: "http://localhost:8765/index.html"))

    func navigate(_ url: URL) async throws -> WKWebView {
      browser.addressText = url.absoluteString
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.status.committedURL == url && !browser.status.isLoading
      }
      XCTAssertTrue(loaded, "Expected the fixture page to finish")
      return try XCTUnwrap(browser.selectedPage?.webView)
    }
    func isMarked(_ webView: WKWebView) async throws -> Bool {
      try await webView.evaluateJavaScript(
        "document.documentElement.dataset.sightFixture === 'loaded'") as? Bool == true
    }

    XCTAssertFalse(context.hasAccess(to: address))
    let denied = try await navigate(address)
    XCTAssertTrue(denied.configuration.webExtensionController === extensions)
    let markedBeforeGrant = try await isMarked(denied)
    XCTAssertFalse(markedBeforeGrant)

    context.setPermissionStatus(.grantedExplicitly, for: address)
    XCTAssertTrue(context.hasAccess(to: address))
    XCTAssertFalse(context.hasAccess(to: otherHost))
    browser.openRegularTab()
    let granted = try await navigate(address)
    let markedAfterGrant = try await isMarked(granted)
    XCTAssertTrue(markedAfterGrant)

    browser.openPrivateTab()
    let privatePage = try await navigate(address)
    XCTAssertNil(privatePage.configuration.webExtensionController)
    let markedInPrivate = try await isMarked(privatePage)
    XCTAssertFalse(markedInPrivate)

    await browser.createProfile("Fixture")
    let otherProfile = try await navigate(address)
    XCTAssertNil(otherProfile.configuration.webExtensionController)
    let markedInOtherProfile = try await isMarked(otherProfile)
    XCTAssertFalse(markedInOtherProfile)

    context.setPermissionStatus(.deniedExplicitly, for: address)
    XCTAssertFalse(context.hasAccess(to: address))
    await browser.selectProfile(nil)
    browser.openRegularTab()
    let revoked = try await navigate(address)
    let markedAfterRevocation = try await isMarked(revoked)
    XCTAssertFalse(markedAfterRevocation)
    try extensions.unload(context)
    XCTAssertTrue(extensions.extensionContexts.isEmpty)
    await browser.flush()
  }

  @MainActor
  func testRestoringATabDoesNotRecreateDeletedHistoryButVisitingDoes() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let initial = BrowserController(sessionDirectory: directory)
    await initial.start()
    initial.addressText = url.absoluteString
    XCTAssertTrue(initial.submitAddress())
    let visited = await waitUntil { initial.library.history.first?.url == url }
    XCTAssertTrue(visited)
    let entry = try XCTUnwrap(initial.library.history.first)
    initial.removeLibraryPage(entry, from: .history)
    await initial.flush()

    let restored = BrowserController(sessionDirectory: directory)
    await restored.start()
    let loaded = await waitUntil {
      restored.status.committedURL == url && !restored.status.isLoading
    }
    XCTAssertTrue(loaded)
    XCTAssertTrue(restored.library.history.isEmpty)
    await restored.flush()
    let library = try await BrowsingLibraryStore(directory: directory).load()
    XCTAssertTrue(library.history.isEmpty)

    restored.addressText = url.absoluteString
    XCTAssertTrue(restored.submitAddress())
    let revisited = await waitUntil { restored.library.history.first?.url == url }
    XCTAssertTrue(revisited)
    await restored.flush()
  }

  @MainActor
  func testLibrarySaveRetriesAfterTransientFailure() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.library.history.first?.title == "First Fixture" }
    XCTAssertTrue(loaded)
    await browser.flush()

    let file = directory.appendingPathComponent("library.json")
    let parked = directory.appendingPathComponent("parked-library.json")
    try FileManager.default.moveItem(at: file, to: parked)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    browser.bookmarkSelected()
    await browser.flush()
    XCTAssertNotNil(browser.libraryWarning)

    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: parked, to: file)
    browser.bookmarkSelected()
    await browser.flush()
    XCTAssertNil(browser.libraryWarning)
    let restored = try await BrowsingLibraryStore(directory: directory).load()
    XCTAssertEqual(restored.bookmarks.map { $0.url.path }, ["/index.html"])
  }

  @MainActor
  func testAuthenticatedDownloadUsesExplicitDestinationWithoutReplacingFiles() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let newFile = directory.appendingPathComponent("fixture.txt")
    var destination: URL? = newFile
    var proposals: [String] = []
    let downloads = DownloadCenter { name in
      proposals.append(name)
      return destination
    }
    let browser = BrowserController(sessionDirectory: directory, downloads: downloads)
    await browser.start()
    browser.openPrivateTab()
    let authPage = "http://127.0.0.1:8765/download-auth"
    browser.addressText = authPage
    XCTAssertTrue(browser.submitAddress())
    let loggedIn = await waitUntil { browser.status.committedURL?.absoluteString == authPage }
    XCTAssertTrue(loggedIn)
    let webView = try XCTUnwrap(browser.selectedPage?.webView)

    _ = try await webView.evaluateJavaScript("document.querySelector('a').click()")
    let saved = await waitUntil { downloads.items.first?.state == .completed }
    XCTAssertTrue(saved)
    XCTAssertEqual(try Data(contentsOf: newFile), Data("Sight synthetic download\n".utf8))
    XCTAssertEqual(browser.status.committedURL?.absoluteString, authPage)
    XCTAssertFalse(browser.status.isLoading)
    XCTAssertNil(browser.status.error)

    _ = try await webView.evaluateJavaScript("document.querySelector('a').click()")
    let protected = await waitUntil { downloads.items.first?.state == .failed }
    XCTAssertTrue(protected)
    XCTAssertEqual(try Data(contentsOf: newFile), Data("Sight synthetic download\n".utf8))
    XCTAssertNil(browser.status.error)
    XCTAssertFalse(browser.status.isLoading)

    destination = nil
    _ = try await webView.evaluateJavaScript("document.querySelector('a').click()")
    let cancelled = await waitUntil { downloads.items.first?.state == .cancelled }
    XCTAssertTrue(cancelled)
    XCTAssertNil(browser.status.error)

    destination = directory.appendingPathComponent("missing/new.txt")
    _ = try await webView.evaluateJavaScript("document.querySelector('a').click()")
    let failed = await waitUntil { downloads.items.first?.state == .failed }
    XCTAssertTrue(failed)
    XCTAssertNil(browser.status.error)
    XCTAssertEqual(proposals, Array(repeating: "fixture.txt", count: 4))
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination).path))
    browser.closeSelected()
    XCTAssertTrue(downloads.items.isEmpty)
  }

  @MainActor
  func testBackgroundAttachmentEndsLoadingWithoutStartingADownload() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let downloads = DownloadCenter { _ in
      XCTFail("A background attachment must not request a destination")
      return nil
    }
    let browser = BrowserController(sessionDirectory: directory, downloads: downloads)
    await browser.start()
    browser.openPrivateTab()
    let authPage = "http://127.0.0.1:8765/download-auth"
    browser.addressText = authPage
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil {
      browser.status.committedURL?.absoluteString == authPage && !browser.status.isLoading
    }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(browser.selectedPage)
    let tab = try XCTUnwrap(browser.session.selectedID)

    browser.addressText = "http://127.0.0.1:8765/fixture-download?slow"
    XCTAssertTrue(browser.submitAddress())
    guard await waitUntil({ browser.status.isLoading && page.isMainFrameProvisional }) else {
      return XCTFail("Expected the attachment navigation to start")
    }
    browser.openTab()
    XCTAssertNotEqual(browser.session.selectedID, tab)
    guard await waitUntil({ !page.isMainFrameProvisional && !page.webView.isLoading }) else {
      return XCTFail("Expected WebKit to end the background navigation")
    }

    browser.selectTab(tab)
    XCTAssertFalse(browser.status.isLoading)
    XCTAssertNil(browser.status.error)
    XCTAssertEqual(browser.status.committedURL?.absoluteString, authPage)
    XCTAssertTrue(downloads.items.isEmpty)
  }

  @MainActor
  func testBlobAndDataDownloadLinksUseTheDestinationPicker() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let downloads = DownloadCenter { directory.appendingPathComponent($0) }
    let browser = BrowserController(sessionDirectory: directory, downloads: downloads)
    await browser.start()
    let fixture = "http://127.0.0.1:8765/index.html"
    browser.addressText = fixture
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.status.committedURL?.absoluteString == fixture }
    XCTAssertTrue(loaded)
    let webView = try XCTUnwrap(browser.selectedPage?.webView)
    for (name, expression) in [
      ("blob.txt", "URL.createObjectURL(new Blob(['fixture'], { type: 'text/plain' }))"),
      ("data.txt", "'data:text/plain,fixture'"),
    ] {
      _ = try await webView.evaluateJavaScript(
        """
        (() => {
          const link = document.createElement('a');
          link.href = \(expression);
          link.download = '\(name)';
          document.body.appendChild(link);
          link.click();
        })();
        """)
      let saved = await waitUntil {
        downloads.items.contains { $0.name == name && $0.state == .completed }
      }
      XCTAssertTrue(saved, "Expected a completed \(name) download")
      XCTAssertEqual(
        try Data(contentsOf: directory.appendingPathComponent(name)), Data("fixture".utf8))
      XCTAssertEqual(browser.status.committedURL?.absoluteString, fixture)
    }
  }

  @MainActor
  func testDownloadNameTreatsPathAndControlCharactersAsData() {
    let name = DownloadCenter.safeName("../elsewhere\\foo:\nbar")
    XCTAssertEqual(name, "_elsewhere_foo__bar")
    XCTAssertEqual(DownloadCenter.safeName("..."), "Download")
    XCTAssertLessThanOrEqual(
      DownloadCenter.safeName(String(repeating: "💾", count: 100)).utf8.count, 180)
  }

  @MainActor
  func testRevokingMediaKeepsTheCurrentPageAndBackForwardHistory() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let fixture = "http://127.0.0.1:8765/index.html"
    for address in [fixture, fixture + "?second", fixture + "?third"] {
      browser.addressText = address
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.status.committedURL?.absoluteString == address && !browser.status.isLoading
      }
      XCTAssertTrue(loaded)
    }
    browser.goBack()
    let returned = await waitUntil {
      browser.status.committedURL?.absoluteString == fixture + "?second"
        && !browser.status.isLoading
    }
    XCTAssertTrue(returned)
    let page = try XCTUnwrap(browser.selectedPage)
    XCTAssertTrue(page.webView.canGoBack)
    XCTAssertTrue(page.webView.canGoForward)

    browser.revokePagePermissions()
    XCTAssertTrue(browser.selectedPage === page)
    XCTAssertEqual(browser.status.committedURL?.absoluteString, fixture + "?second")
    XCTAssertTrue(page.webView.canGoBack)
    XCTAssertTrue(page.webView.canGoForward)
    await browser.flush()
  }

  @MainActor
  func testMediaConsentIsBoundToAnActiveCommittedMainFrame() async throws {
    var selected = true
    let driver = PageDriver(
      dataStore: .nonPersistent(), isSelected: { selected }, publish: { _ in })
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let origin = try XCTUnwrap(WebOrigin(url))
    let foreign = try XCTUnwrap(WebOrigin(scheme: "http", host: origin.host, port: 8766))
    let beforeCommit = await driver.authorizeMedia(origin, mainFrame: true) { true }
    XCTAssertEqual(beforeCommit, .deny)
    driver.open(url)
    let loaded = await waitUntil { driver.committedURL == url }
    XCTAssertTrue(loaded)
    let rejectedFrame = await driver.authorizeMedia(origin, mainFrame: false) {
      XCTFail("A subframe must not prompt")
      return true
    }
    XCTAssertEqual(rejectedFrame, .deny)
    let rejectedOrigin = await driver.authorizeMedia(foreign, mainFrame: true) {
      XCTFail("A mismatched origin must not prompt")
      return true
    }
    XCTAssertEqual(rejectedOrigin, .deny)
    let denied = await driver.authorizeMedia(origin, mainFrame: true) { false }
    XCTAssertEqual(denied, .deny)
    let granted = await driver.authorizeMedia(origin, mainFrame: true) { true }
    XCTAssertEqual(granted, .grant)
    let revoked = await driver.authorizeMedia(origin, mainFrame: true) {
      driver.revokeMediaPermissions()
      return true
    }
    XCTAssertEqual(revoked, .deny)
    let stale = await driver.authorizeMedia(origin, mainFrame: true) {
      selected = false
      return true
    }
    XCTAssertEqual(stale, .deny)
  }

  @MainActor
  func testPinReadsDeclaredRasterOnlyFromRegularHomeOrigin() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let nonce = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    let base = "http://127.0.0.1:8765/pin-icon-test/\(nonce)/"
    let home = try XCTUnwrap(URL(string: base + "page"))
    browser.addressText = home.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.library.history.first?.title == "Icon fixture" }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(browser.selectedPage?.webView)
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMInRkKAAKKAUTzptazAAAAAElFTkSuQmCC"
    func declare(_ url: String) async throws {
      _ = try await page.callAsyncJavaScript("""
        document.querySelectorAll('link[rel~="icon" i]').forEach(link => link.remove());
        const link = document.createElement('link');
        link.rel = 'icon'; link.href = href; document.head.append(link); return true;
        """, arguments: ["href": url], in: nil, contentWorld: .defaultClient)
    }
    try await declare("data:image/png;base64," + png)
    let icon = await PinIcon.read(from: page, home: home)
    XCTAssertNotNil(icon)
    let cookie = try await page.evaluateJavaScript("document.cookie") as? String
    XCTAssertTrue(cookie?.contains("pin_fixture=yes") == true)
    try await declare(base + "icon")
    let anonymous = await PinIcon.read(from: page, home: home)
    XCTAssertNotNil(anonymous)
    for path in ["redirect", "oversize"] {
      try await declare(base + path)
      let rejected = await PinIcon.read(from: page, home: home)
      XCTAssertNil(rejected, path)
    }
    let targetCount = try await URLSession.shared.data(from: XCTUnwrap(URL(string: base + "counts"))).0
    XCTAssertEqual(String(decoding: targetCount, as: UTF8.self), "0")
    let otherHome = try XCTUnwrap(URL(string: "http://localhost:8765/"))
    let otherOrigin = await PinIcon.read(from: page, home: otherHome)
    XCTAssertNil(otherOrigin)
    try await declare("http://localhost:8765/external.png")
    let thirdParty = await PinIcon.read(from: page, home: home)
    XCTAssertNil(thirdParty)
    XCTAssertNil(PinIcon.thumbnail(Data(repeating: 0, count: 131_073)))
    XCTAssertNil(PinIcon.thumbnail(Data("untrusted".utf8)))

    browser.openPrivateTab()
    browser.addressText = home.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let privateLoaded = await waitUntil { browser.status.committedURL == home && !browser.status.isLoading }
    XCTAssertTrue(privateLoaded)
    let privatePage = try XCTUnwrap(browser.selectedPage?.webView)
    let privateIcon = await PinIcon.read(from: privatePage, home: home)
    XCTAssertNil(privateIcon)
  }

  @MainActor
  func testDismissingFindDoesNotRefocusARemovedEditorOrAnAbandonedTab() async throws {
    let view = WKWebView()
    view.loadHTMLString("<input id='draft' value='abc'><button id='next'>Next</button>", baseURL: nil)
    let loaded = await waitUntil { !view.isLoading }
    XCTAssertTrue(loaded)

    _ = try await view.evaluateJavaScript("draft.focus(); draft.setSelectionRange(1, 2); true")
    view.rememberFindEditor()
    _ = try await view.evaluateJavaScript("next.focus(); true")
    view.finishFindEditing(restore: true)
    let restored = try await view.evaluateJavaScript(
      "document.activeElement === draft && draft.selectionStart === 1 && draft.selectionEnd === 2")
    XCTAssertEqual(restored as? Bool, true)

    view.rememberFindEditor()
    _ = try await view.evaluateJavaScript("next.focus(); true")
    view.finishFindEditing(restore: false)
    view.finishFindEditing(restore: true)
    let discarded = try await view.evaluateJavaScript("document.activeElement === next")
    XCTAssertEqual(discarded as? Bool, true)

    _ = try await view.evaluateJavaScript("draft.focus(); true")
    view.rememberFindEditor()
    _ = try await view.evaluateJavaScript("draft.remove(); true")
    view.finishFindEditing(restore: true)
    let removed = try await view.evaluateJavaScript("document.activeElement === document.body")
    XCTAssertEqual(removed as? Bool, true)
  }

  @MainActor
  func testLibraryRecordsRegularVisitsOnlyAndWebKitFindAndZoomWork() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.library.history.first?.title == "First Fixture" }
    XCTAssertTrue(loaded)
    let found = await browser.find("First fixture page", backwards: false)
    let ignoresCase = await browser.find("FIRST FIXTURE PAGE", backwards: true)
    let requiresCase = await browser.find("FIRST FIXTURE PAGE", backwards: true, matchCase: true)
    let exact = await browser.find("First fixture page", backwards: false, matchCase: true)
    XCTAssertEqual(ignoresCase, .match)
    XCTAssertEqual(requiresCase, .noMatches)
    XCTAssertEqual(exact, .match)
    let missing = await browser.find("not on this page", backwards: true)
    XCTAssertEqual(found, .match)
    XCTAssertEqual(missing, .noMatches)
    browser.zoomTarget?.increasePageZoom()
    browser.zoomTarget?.increasePageZoom()
    XCTAssertEqual(try XCTUnwrap(browser.selectedPage?.webView.pageZoom), 1.2, accuracy: 0.001)
    browser.zoomTarget?.resetPageZoom()
    XCTAssertEqual(browser.selectedPage?.webView.pageZoom, 1)
    browser.bookmarkSelected()
    browser.openPrivateTab()
    browser.addressText = "http://127.0.0.1:8765/second.html"
    XCTAssertTrue(browser.submitAddress())
    let privateLoaded = await waitUntil { browser.status.committedURL?.path == "/second.html" }
    XCTAssertTrue(privateLoaded)
    browser.bookmarkSelected()
    await browser.flush()
    let stored = try await BrowsingLibraryStore(directory: directory).load()
    XCTAssertEqual(stored.history.map { $0.url.path }, ["/index.html"])
    XCTAssertEqual(stored.bookmarks.map { $0.url.path }, ["/index.html"])
  }

  @MainActor
  func testProfileAndPrivateStoresIsolateCookiesAndWorkspaces() async throws {
    let directory = temporaryDirectory()
    let suite = "Sight.Tests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: directory)
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    browser.openRegularTab()
    let originallySelected = browser.session.selectedID
    await browser.createProfile("Work")
    let workID = try XCTUnwrap(browser.profile.id)
    XCTAssertNotEqual(browser.session.selectedID, originallySelected)

    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let workStore = try XCTUnwrap(browser.selectedPage?.webView.configuration.websiteDataStore)
    XCTAssertEqual(workStore.identifier, workID)
    let workLoaded = await waitUntil { browser.status.committedURL?.path == "/index.html" }
    XCTAssertTrue(workLoaded)
    let workTab = browser.session.selectedID
    let cookie = try XCTUnwrap(
      HTTPCookie(properties: [
        .domain: "example.test", .path: "/", .name: "fixture", .value: "work",
      ]))
    await workStore.httpCookieStore.setCookie(cookie)
    let workCookies = await workStore.httpCookieStore.allCookies()
    XCTAssertTrue(workCookies.contains { $0.name == cookie.name })

    browser.openPrivateTab()
    browser.addressText = "http://127.0.0.1:8765/second.html"
    XCTAssertTrue(browser.submitAddress())
    let privateStore = try XCTUnwrap(browser.selectedPage?.webView.configuration.websiteDataStore)
    XCTAssertFalse(privateStore.isPersistent)
    let privateCookies = await privateStore.httpCookieStore.allCookies()
    XCTAssertTrue(privateCookies.isEmpty)
    await privateStore.httpCookieStore.setCookie(cookie)
    browser.closeSelected()
    XCTAssertFalse(browser.session.canReopen)
    browser.openPrivateTab()
    browser.addressText = "http://127.0.0.1:8765/second.html"
    XCTAssertTrue(browser.submitAddress())
    let freshStore = try XCTUnwrap(browser.selectedPage?.webView.configuration.websiteDataStore)
    let freshCookies = await freshStore.httpCookieStore.allCookies()
    XCTAssertFalse(freshStore === privateStore)
    XCTAssertTrue(freshCookies.isEmpty)

    await browser.selectProfile(nil)
    XCTAssertEqual(browser.session.selectedID, originallySelected)
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let regularStore = try XCTUnwrap(browser.selectedPage?.webView.configuration.websiteDataStore)
    let regularCookies = await regularStore.httpCookieStore.allCookies()
    XCTAssertTrue(regularStore.isPersistent)
    XCTAssertFalse(regularCookies.contains { $0.domain == cookie.domain && $0.name == cookie.name })
    await browser.flush()

    let reopened = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await reopened.start()
    XCTAssertTrue(reopened.profiles.contains { $0.id == workID })
    await reopened.selectProfile(workID)
    XCTAssertEqual(reopened.session.selectedID, workTab)
    XCTAssertFalse(reopened.session.tabs.contains(where: \.isPrivate))
    await reopened.selectProfile(nil)
    await workStore.httpCookieStore.delete(cookie)
  }

  func testAppTransportSecurityExceptionIsScopedToWebViews() throws {
    let settings = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Bool])
    XCTAssertEqual(settings, ["NSAllowsArbitraryLoadsInWebContent": true])
  }

  @MainActor
  func testDuplicateLoadsDormantSourceAddressAndRestoresOnlyRegularCopies() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let regular = URL(string: "http://127.0.0.1:8765/index.html")!
    let privateURL = URL(string: "http://127.0.0.1:8765/second.html?private-copy")!
    var saved = BrowserSession()
    let source = saved.open(url: regular)
    let blank = saved.open()
    try await store.save(saved)
    let browser = BrowserController(store: store, sessionDirectory: directory)
    await browser.start()
    browser.addressText = "https://draft.example.test/"
    XCTAssertFalse(browser.canDuplicateSelectedTab)
    browser.duplicateTab(blank)
    XCTAssertEqual(browser.session, saved)
    browser.duplicateTab(source)
    let copy = try XCTUnwrap(browser.session.selectedID)
    let loaded = await waitUntil { browser.status.committedURL == regular && !browser.status.isLoading }
    XCTAssertTrue(loaded)
    XCTAssertNil(browser.page(for: source))
    XCTAssertEqual(browser.session.tabs.map(\.id), [source, copy, blank])
    XCTAssertFalse(try XCTUnwrap(browser.selectedPage).canGoBack)

    browser.openPrivateTab()
    browser.openExternalLink(privateURL)
    let privateLoaded = await waitUntil { browser.status.committedURL == privateURL && !browser.status.isLoading }
    XCTAssertTrue(privateLoaded)
    let original = try XCTUnwrap(browser.selectedPage)
    browser.togglePalette()
    let palette = try XCTUnwrap(browser.palette)
    palette.query = "Duplicate Tab"
    let available = await waitUntil { palette.rows.contains { $0.id == .action(.duplicateTab) } }
    XCTAssertTrue(available)
    palette.activate(.action(.duplicateTab))
    let privateCopyLoaded = await waitUntil { browser.selectedPage !== original && browser.status.committedURL == privateURL }
    XCTAssertTrue(privateCopyLoaded)
    let duplicate = try XCTUnwrap(browser.selectedPage)
    XCTAssertTrue(browser.isPrivateSelection)
    XCTAssertTrue(duplicate.webView.configuration.websiteDataStore === original.webView.configuration.websiteDataStore)
    XCTAssertFalse(duplicate.webView.configuration.websiteDataStore.isPersistent)
    await browser.flush()
    guard case .restored(let restored) = try await store.load() else { return XCTFail("Missing regular workspace") }
    XCTAssertEqual(restored.tabs.map(\.id), [source, copy, blank])
    XCTAssertEqual(restored.tab(copy)?.url, regular)
  }

  @MainActor
  func testRestoreOnlyRealizesSelectedPageForOneTwentyAndOneHundredTabs() async throws {
    for count in [1, 20, 100] {
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let store = SessionStore(directory: directory)
      var session = BrowserSession()
      let target = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
      for _ in 0..<count { session.open(url: target) }
      try await store.save(session)

      let browser = BrowserController(store: store)
      await browser.start()
      XCTAssertEqual(browser.session, session)
      XCTAssertEqual(browser.realizedPageCount, 1)
      if count > 1 {
        browser.selectTab(try XCTUnwrap(session.tabs.first?.id))
        XCTAssertEqual(browser.realizedPageCount, 2)
        await browser.flush()
      }
    }
  }

  @MainActor
  func testDelayedDropRequiresTheCurrentProfileAndSpaceEvenWithMatchingRows() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    var workspace = BrowserSession()
    let source = WorkspaceRow.tab(workspace.open())
    let target = WorkspaceRow.tab(workspace.open())
    try await store.save(workspace)
    let browser = BrowserController(store: store, sessionDirectory: directory)
    await browser.start()
    let space = workspace.selectedSpaceID
    XCTAssertFalse(browser.reorder(source, onto: target, profileID: UUID(), spaceID: space))
    XCTAssertFalse(browser.reorder(source, onto: target, profileID: nil, spaceID: UUID()))
    XCTAssertEqual(browser.session, workspace)
    XCTAssertTrue(browser.reorder(source, onto: target, profileID: nil, spaceID: space))
    await browser.flush()
    let restored = try await store.load()
    XCTAssertEqual(restored, .restored(browser.session))
  }

  @MainActor
  func testInterruptedWorkspaceReceiveKeepsUnappliedRecordsAndLocalEditsAfterRestart() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = FileManager.default
    let root = directory.appendingPathComponent("Shared")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let stateB = directory.appendingPathComponent("Device B")
    let sender = try SharedProfileFolder(root: root, stateDirectory: directory.appendingPathComponent("Device A"))
    let receiver = try SharedProfileFolder(root: root, stateDirectory: stateB)
    let device = directory.appendingPathComponent("Browser")
    let saved = URL(string: "https://saved.example/")!
    let local = URL(string: "https://local.example/")!
    var original = BrowserSession()
    original.createSpace("Remote Space")
    var library = BrowsingLibrary()
    library.bookmark(saved, title: "Remote bookmark", isPrivate: false)
    let source = SharedProfile(id: nil, name: "Default", session: original, library: library)
    _ = try await sender.prepare(source)
    let initial = SharedProfile(id: nil, name: "Default", session: BrowserSession(), library: BrowsingLibrary())
    let received = try await receiver.prepare(initial)
    XCTAssertEqual(received, source)
    let staleReceipt = try await receiver.acknowledge(initial)
    XCTAssertFalse(staleReceipt)
    // Simulate termination after saving the library but before writing the session or receipt.
    library.bookmark(local, title: "Local edit", isPrivate: false)
    try await BrowsingLibraryStore(directory: device).save(library)
    let restarted = BrowserController(sessionDirectory: device)
    await restarted.start()
    let fresh = try SharedProfileFolder(root: root, stateDirectory: stateB)
    let unavailable = directory.appendingPathComponent("Disconnected")
    try files.moveItem(at: root, to: unavailable)
    do {
      _ = try await restarted.synchronizeProfile(with: fresh)
      XCTFail("Offline recovery should report that publication is still pending")
    } catch {}
    XCTAssertEqual(restarted.session.spaces.map(\.name), ["Personal", "Remote Space"])
    XCTAssertEqual(restarted.library.bookmarks.map(\.url), [local, saved])
    XCTAssertFalse(files.fileExists(atPath: root.path))
    try files.moveItem(at: unavailable, to: root)
    let applied = try await restarted.synchronizeProfile(with: fresh)
    XCTAssertTrue(applied)
    let writer = try DeviceProfileCheckpoint.writer(in: stateB)
    let own = root.appendingPathComponent("sight-profile-default-" + writer.uuidString + ".json")
    let bytes = try Data(contentsOf: own)
    let corrupt = Data("corrupt checkpoint".utf8)
    let file = stateB.appendingPathComponent("default.json")
    try corrupt.write(to: file)
    do {
      _ = try await restarted.synchronizeProfile(with: fresh)
      XCTFail("An unreadable checkpoint must protect both files")
    } catch {}
    XCTAssertEqual(try Data(contentsOf: file), corrupt)
    XCTAssertEqual(try Data(contentsOf: own), bytes)
    XCTAssertThrowsError(try SharedProfileFolder(root: root, stateDirectory: root.appendingPathComponent("State")))
    XCTAssertThrowsError(try SharedProfileFolder(root: stateB, stateDirectory: directory))
  }

  @MainActor
  func testImmediateUndoOfReceivedRenameSurvivesTheReceiptAndRestart() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("Shared")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let a = try SharedProfileFolder(root: root, stateDirectory: directory.appendingPathComponent("A"))
    let state = directory.appendingPathComponent("B")
    let b = try SharedProfileFolder(root: root, stateDirectory: state)
    var source = BrowserSession()
    source.renameSpace(source.selectedSpaceID, to: "Remote rename")
    _ = try await a.prepare(SharedProfile(id: nil, name: "Default", session: source, library: BrowsingLibrary()))
    let device = directory.appendingPathComponent("Browser")
    let store = SessionStore(directory: device)
    let permits = AsyncStream<Void>.makeStream()
    defer { permits.continuation.finish() }
    let started = expectation(description: "Received rename reached the local session writer")
    let browser = BrowserController(store: store, sessionDirectory: device) { snapshot in
      if snapshot.selectedSpace.name == "Remote rename" {
        started.fulfill()
        var iterator = permits.stream.makeAsyncIterator()
        _ = await iterator.next()
      }
      try await store.save(snapshot)
    }
    await browser.start()
    let sync = Task { try await browser.synchronizeProfile(with: b) }
    await fulfillment(of: [started], timeout: 5)
    browser.renameSpace(source.selectedSpaceID, to: "Personal")
    permits.continuation.yield(())
    let received = try await sync.value
    XCTAssertTrue(received)
    await browser.flush()
    let restarted = BrowserController(sessionDirectory: device)
    await restarted.start()
    let fresh = try SharedProfileFolder(root: root, stateDirectory: state)
    let done = try await restarted.synchronizeProfile(with: fresh)
    XCTAssertTrue(done)
    XCTAssertEqual(restarted.session.selectedSpace.name, "Personal")
    let remote = try await a.prepare(SharedProfile(id: nil, name: "Default", session: source, library: BrowsingLibrary()))
    XCTAssertEqual(remote.spaces[0].name, "Personal")
  }

  @MainActor
  func testFolderSyncSurvivesOfflineEditsRestartsAndConflictCopies() async throws {
    let files = FileManager.default
    let directory = temporaryDirectory()
    defer { try? files.removeItem(at: directory) }
    let root = directory.appendingPathComponent("Shared", isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let localA = directory.appendingPathComponent("Device A")
    let localB = directory.appendingPathComponent("Device B")
    let stateA = localA.appendingPathComponent("Sync")
    let stateB = localB.appendingPathComponent("Sync")
    let a = try SharedProfileFolder(root: root, stateDirectory: stateA)
    let b = try SharedProfileFolder(root: root, stateDirectory: stateB)
    let first = BrowserController(sessionDirectory: localA)
    let second = BrowserController(sessionDirectory: localB)
    await first.start()
    await second.start()
    let firstLocal = try XCTUnwrap(first.session.selectedID)
    let secondLocal = try XCTUnwrap(second.session.selectedID)
    func synchronize(_ host: BrowserController, _ folder: SharedProfileFolder) async throws {
      let acknowledged = try await host.synchronizeProfile(with: folder)
      XCTAssertTrue(acknowledged)
    }
    first.createSpace("Research")
    let space = first.session.selectedSpaceID
    try await synchronize(first, a)
    try await synchronize(second, b)
    let idA = try DeviceProfileCheckpoint.writer(in: stateA)
    let idB = try DeviceProfileCheckpoint.writer(in: stateB)
    let liveA = root.appendingPathComponent("sight-profile-default-" + idA.uuidString + ".json")
    let conflict = liveA.deletingPathExtension().appendingPathExtension("conflicted copy.json")
    try files.copyItem(at: liveA, to: conflict)
    first.renameSpace(space, to: "Projects")
    second.createSpace("Reading")
    let reading = second.session.selectedSpaceID
    let away = directory.appendingPathComponent("Unavailable")
    try files.moveItem(at: root, to: away)
    do {
      _ = try await second.synchronizeProfile(with: b)
      XCTFail("A missing workspace must surface an error")
    } catch {}
    XCTAssertFalse(files.fileExists(atPath: root.path))
    await second.flush()
    let restarted = BrowserController(sessionDirectory: localB)
    await restarted.start()
    XCTAssertEqual(restarted.session.selectedSpaceID, reading)
    try files.moveItem(at: away, to: root)
    let freshFolder = try SharedProfileFolder(root: root, stateDirectory: stateB)
    try await synchronize(first, a)
    try await synchronize(restarted, freshFolder)
    try await synchronize(first, a)
    XCTAssertEqual(first.session.spaces.map(\.name), ["Personal", "Projects", "Reading"])
    XCTAssertEqual(first.session.selectedSpaceID, space)
    XCTAssertEqual(restarted.session.selectedSpaceID, reading)
    XCTAssertNil(first.session.tab(secondLocal))
    XCTAssertNil(restarted.session.tab(firstLocal))
    XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path).count, 3)
    let date = try liveA.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    _ = try await first.synchronizeProfile(with: a)
    XCTAssertEqual(try liveA.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date)
    let before = try Data(contentsOf: liveA)
    for bad in ["invalid", "symlink", "placeholder"] {
      let name = bad == "placeholder" ? ".sight-profile-default-" + idB.uuidString + ".json.icloud" :
        "sight-profile-default-" + UUID().uuidString + ".json"
      let peer = root.appendingPathComponent(name)
      if bad == "symlink" {
        try files.createSymbolicLink(at: peer, withDestinationURL: liveA)
      } else {
        try Data("invalid".utf8).write(to: peer)
      }
      do {
        _ = try await first.synchronizeProfile(with: a)
        XCTFail("An incomplete or unreadable peer must preserve the existing writer file")
      } catch {}
      XCTAssertEqual(try Data(contentsOf: liveA), before)
      try files.removeItem(at: peer)
    }
    await first.flush()
    await restarted.flush()
  }

  @MainActor
  func testSharedProfileRoundTripKeepsAnUnopenedPinAndBothDevicesLocalPages() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let home = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let article = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/second.html"))
    var sender = BrowserSession()
    let pin = sender.open(url: home)
    sender.pinTab(pin)
    sender.update(pin, url: article, title: "Only on sender")
    let senderTab = sender.open(url: article)
    var senderLibrary = BrowsingLibrary()
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let localTab = try XCTUnwrap(browser.session.selectedID)
    browser.addressText = article.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.status.committedURL == article }
    XCTAssertTrue(loaded)
    let activePage = try XCTUnwrap(browser.selectedPage)
    browser.addressText = "unfinished address"
    let incoming = SharedProfile(id: nil, name: "Default", session: sender, library: senderLibrary)
    XCTAssertTrue(try browser.applySharedProfile(incoming))
    XCTAssertTrue(try browser.applySharedProfile(incoming))
    XCTAssertEqual(browser.addressText, "unfinished address")
    XCTAssertEqual(browser.session.selectedID, localTab)
    XCTAssertTrue(browser.selectedPage === activePage)
    XCTAssertNil(browser.displayedView(for: pin))
    XCTAssertNil(browser.session.tab(senderTab))
    browser.bookmarkSelected()
    let outgoing = SharedProfile(id: nil, name: "Default", session: browser.session, library: browser.library)
    try SharedProfile.decode(outgoing.encode()).apply(to: nil, session: &sender, library: &senderLibrary)
    XCTAssertEqual(senderLibrary.bookmarks.map(\.url), [article])
    XCTAssertNil(sender.tab(localTab))
    XCTAssertEqual(sender.tab(pin)?.url, article)
    XCTAssertEqual(sender.selectedID, senderTab)
    await browser.flush()

    let restored = BrowserController(sessionDirectory: directory)
    await restored.start()
    XCTAssertEqual(restored.session.selectedID, localTab)
    XCTAssertNil(restored.displayedView(for: pin))
    restored.selectTab(pin)
    let opened = await waitUntil { restored.status.committedURL == home }
    XCTAssertTrue(opened)
    let pinPage = try XCTUnwrap(restored.selectedPage)
    restored.addressText = article.absoluteString
    XCTAssertTrue(restored.submitAddress())
    let navigated = await waitUntil { restored.status.committedURL == article }
    XCTAssertTrue(navigated)
    sender.renameSpace(sender.selectedSpaceID, to: "Renamed")
    let renamed = SharedProfile(id: nil, name: "Default", session: sender, library: senderLibrary)
    XCTAssertTrue(try restored.applySharedProfile(renamed))
    XCTAssertTrue(restored.selectedPage === pinPage)
    XCTAssertEqual(restored.session.selectedSpace.name, "Renamed")
    XCTAssertEqual(restored.status.committedURL, article)
    await restored.flush()
  }

  @MainActor
  func testPinEditsFollowTheProfileWhileNavigationAndDraftsStayInTheirWindow() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = DeviceProfileStorage(directory: directory)
    let store = device.stores(for: nil).session
    let first = BrowserController(deviceStorage: device, windowID: nil)
    await first.start()
    let id = try await store.createWindow(from: first.session)
    let dormantID = try await store.createWindow(from: first.session)
    let other = BrowserController(deviceStorage: device, windowID: id)
    await other.start()
    let local = try XCTUnwrap(other.session.selectedID)
    let home = URL(string: "http://127.0.0.1:8765/index.html")!
    let article = URL(string: "http://127.0.0.1:8765/second.html")!
    first.addressText = home.absoluteString
    XCTAssertTrue(first.submitAddress())
    let loaded = await waitUntil { first.status.committedURL == home && !first.status.isLoading }
    XCTAssertTrue(loaded)
    let pin = try XCTUnwrap(first.session.selectedID)
    first.toggleSelectedPin()
    XCTAssertTrue(other.session.tab(pin)?.isUnopenedPin == true)
    XCTAssertEqual(other.session.selectedID, local)
    other.selectTab(pin)
    let opened = await waitUntil { other.status.committedURL == home && !other.status.isLoading }
    XCTAssertTrue(opened)
    other.addressText = article.absoluteString
    XCTAssertTrue(other.submitAddress())
    let navigated = await waitUntil { other.status.committedURL == article && !other.status.isLoading }
    XCTAssertTrue(navigated)
    let page = try XCTUnwrap(other.selectedPage)
    other.addressText = "unsent catalog fixture"
    first.createSpace("Research")
    let research = first.session.selectedSpaceID
    first.moveTab(pin, toSpace: research)
    first.createGroup("Sources", parentID: nil)
    let group = try XCTUnwrap(first.session.spaces.first { $0.id == research }?.groups.first)
    first.groupTab(pin, in: group.id)
    XCTAssertEqual(other.session.selectedSpaceID, research)
    XCTAssertEqual(other.session.tab(pin)?.pin?.groupID, group.id)
    XCTAssertEqual(other.session.tab(pin)?.pin?.home, home)
    XCTAssertTrue(other.selectedPage === page)
    XCTAssertEqual(other.addressText, "unsent catalog fixture")
    other.renameSpace(research, to: "Reference")
    XCTAssertEqual(first.session.spaces.first { $0.id == research }?.name, "Reference")
    other.toggleSelectedPin()
    XCTAssertNil(first.session.tab(pin)?.pin)
    XCTAssertEqual(first.session.tab(pin)?.url, home)
    XCTAssertEqual(other.session.selectedID, pin)
    XCTAssertEqual(other.session.tab(pin)?.url, article)
    XCTAssertNil(first.session.tab(local))
    await other.flush()
    let reopened = DeviceProfileStorage(directory: directory)
    let dormant = BrowserController(deviceStorage: reopened, windowID: dormantID)
    await dormant.start()
    XCTAssertEqual(dormant.currentSharedProfile.spaces, other.currentSharedProfile.spaces)
    XCTAssertNil(dormant.session.tab(pin))
    let primary = BrowserController(deviceStorage: reopened, windowID: nil)
    let secondary = BrowserController(deviceStorage: reopened, windowID: id)
    await primary.start()
    await secondary.start()
    XCTAssertEqual(primary.session.tab(pin)?.url, home)
    XCTAssertEqual(secondary.session.tab(pin)?.url, article)
    XCTAssertEqual(secondary.session.selectedID, pin)
    let root = directory.appendingPathComponent("Exchange")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let folder = try SharedProfileFolder(root: root, stateDirectory: directory.appendingPathComponent("Journal"))
    let received = try await secondary.synchronizeProfile(with: folder)
    XCTAssertTrue(received)
    let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    let bytes = try Data(contentsOf: XCTUnwrap(files.first))
    let journal = try ProfileJournal.decode(bytes, for: nil)
    XCTAssertEqual(try journal.resolved(), primary.currentSharedProfile)
    let text = String(decoding: bytes, as: UTF8.self)
    for windowOnly in [article.absoluteString, pin.uuidString, local.uuidString, "unsent catalog fixture"] {
      XCTAssertFalse(text.contains(windowOnly))
    }
    await primary.flush()
  }

  @MainActor
  func testSecondaryImportUpdatesClosedPrimaryAndRollsBackWhenItsCatalogCannotCommit() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = DeviceProfileStorage(directory: directory)
    let store = device.stores(for: nil).session
    var original = BrowserSession()
    let primaryTab = original.open()
    try await store.save(original)
    let window = try await store.createWindow(from: original)
    let secondary = BrowserController(deviceStorage: device, windowID: window)
    await secondary.start()
    let localTab = try XCTUnwrap(secondary.session.selectedID)
    secondary.renameSpace(secondary.session.selectedSpaceID, to: "Shared name")
    await secondary.flush()
    guard case .restored(let saved) = try await store.load() else { return XCTFail("Missing primary") }
    XCTAssertEqual(saved.selectedID, primaryTab)
    XCTAssertEqual(saved.selectedSpace.name, "Shared name")
    XCTAssertNil(saved.tab(localTab))

    var imported = BrowserSession()
    imported.open()
    imported.createSpace("Imported")
    let accepted = await secondary.importWorkspace(imported)
    XCTAssertTrue(accepted)
    let catalog = try await store.primarySpaces()
    XCTAssertEqual(catalog, SpaceCatalog(imported))
    let previousWindow = try await store.load(window: window)
    let broken = Data("damaged original".utf8)
    let primaryFile = directory.appendingPathComponent("session.json")
    try broken.write(to: primaryFile)
    imported.createSpace("Uncommitted")
    let rejected = await secondary.importWorkspace(imported)
    XCTAssertFalse(rejected)
    XCTAssertFalse(secondary.session.spaces.contains { $0.name == "Uncommitted" })
    let after = try await store.load(window: window)
    XCTAssertEqual(after, previousWindow)
    XCTAssertEqual(try Data(contentsOf: primaryFile), broken)
  }

  @MainActor
  func testWindowImportPublishesAtCommitAndCatchesUpOnFailure() async throws {
    enum FixtureFailure: Error { case save }
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = DeviceProfileStorage(directory: directory)
    let store = device.stores(for: nil).session
    var gate: AsyncStream<Void>?
    var started = false
    var reject = false
    let primary = BrowserController(deviceStorage: device, windowID: nil, saveSession: { snapshot in
      if let suspended = gate {
        gate = nil
        started = true
        for await _ in suspended {}
        if reject { throw FixtureFailure.save }
      }
      try await store.save(snapshot)
    })
    await primary.start()
    let id = try await store.createWindow(from: primary.session)
    let sibling = BrowserController(deviceStorage: device, windowID: id)
    await sibling.start()
    for fail in [false, true] {
      await primary.flush()
      let suspended = AsyncStream<Void>.makeStream()
      gate = suspended.stream
      started = false
      reject = fail
      var imported = BrowserSession()
      let original = imported.selectedSpaceID
      imported.renameSpace(original, to: "Imported")
      imported.open()
      let operation = Task { await primary.importWorkspace(imported) }
      let writing = await waitUntil { started }
      XCTAssertTrue(writing)
      sibling.openRegularTab()
      let siblingTab = try XCTUnwrap(sibling.session.selectedID)
      sibling.renameSpace(original, to: "Sibling edit")
      suspended.continuation.finish()
      let accepted = await operation.value
      XCTAssertEqual(accepted, !fail)
      await sibling.flush()
      let expected = fail ? "Sibling edit" : "Imported"
      XCTAssertEqual(primary.session.selectedSpace.name, expected)
      XCTAssertEqual(sibling.session.selectedSpace.name, expected)
      XCTAssertEqual(sibling.session.selectedID, siblingTab)
      XCTAssertNil(primary.session.tab(siblingTab))
      guard case .restored(let disk) = try await store.load(),
        case .restored(let otherDisk) = try await store.load(window: id)
      else { return XCTFail("Missing saved window") }
      XCTAssertEqual(disk, primary.session)
      XCTAssertEqual(otherDisk, sibling.session)
    }
  }

  @MainActor
  func testTwoWindowsRetainBothVisitsAndCoordinateBookmarkImportAndReadingListEdits() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = DeviceProfileStorage(directory: directory)
    let first = BrowserController(deviceStorage: device, windowID: nil)
    await first.start()
    let window = try await device.stores(for: nil).session.createWindow(from: first.session)
    let second = BrowserController(deviceStorage: device, windowID: window)
    await second.start()
    let a = URL(string: "http://127.0.0.1:8765/index.html")!
    let b = URL(string: "http://127.0.0.1:8765/second.html")!
    for (browser, url, title) in [(first, a, "First Fixture"), (second, b, "Second Fixture")] {
      browser.addressText = url.absoluteString
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.status.committedURL == url && !browser.status.isLoading
          && browser.library.history.first?.url == url && browser.library.history.first?.title == title
      }
      XCTAssertTrue(loaded)
      browser.bookmarkSelected()
    }
    XCTAssertEqual(first.library.history.map(\.url), [b, a])
    XCTAssertEqual(second.library.bookmarks.map(\.url), [b, a])
    await first.flush()
    let disk = try await device.stores(for: nil).library.load()
    XCTAssertEqual(disk, first.library)

    var file = BookmarkImport()
    file.append(address: "https://imported.test/", title: "From export", folderPath: [])
    let preview = file.preview(in: first.library)
    let gate = AsyncStream<Void>.makeStream()
    first.profileLibrary.pendingWrite = Task { for await _ in gate.stream {} }
    let importing = Task { await first.importBookmarks(preview, into: first.profile) }
    let locked = await waitUntil { second.savingBookmarkImport }
    XCTAssertTrue(locked)
    second.saveSelectedForReading()
    second.removeLibraryPage(try XCTUnwrap(second.library.history.last), from: .history)
    let overlapping = await second.importBookmarks(preview, into: second.profile)
    XCTAssertFalse(overlapping)
    gate.continuation.finish()
    let saved = await importing.value
    XCTAssertTrue(saved)
    await second.flush()
    let updated = try await device.stores(for: nil).library.load()
    XCTAssertEqual(updated.readingList.map(\.url), [b])
    XCTAssertEqual(updated.history.map(\.url), [b])
    XCTAssertEqual(updated.bookmarks.map(\.url), [b, a] + preview.additions.map(\.url))
    let undone = await second.undoBookmarkImport()
    XCTAssertTrue(undone)
    XCTAssertEqual(first.library.bookmarks.map(\.url), [b, a])
    second.openPrivateTab()
    let secret = URL(string: "http://127.0.0.1:8765/index.html?fixture=private")!
    second.addressText = secret.absoluteString
    XCTAssertTrue(second.submitAddress())
    let privateLoaded = await waitUntil { second.status.committedURL == secret }
    XCTAssertTrue(privateLoaded)
    second.bookmarkSelected()
    await second.flush()
    let reopened = BrowserController(sessionDirectory: directory)
    await reopened.start()
    XCTAssertEqual(reopened.library, first.library)
    XCTAssertFalse(reopened.library.history.contains { $0.url == secret })
    XCTAssertFalse(reopened.library.bookmarks.contains { $0.url == secret })
  }

  @MainActor
  func testFolderExchangeUsesTheWindowStillBrowsingTheOtherProfile() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.WindowLibrary." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let device = DeviceProfileStorage(directory: directory.appendingPathComponent("Device"), defaults: defaults)
    let primary = BrowserController(deviceStorage: device, windowID: nil)
    await primary.start()
    let id = try await device.stores(for: nil).session.createWindow(from: primary.session)
    let other = BrowserController(deviceStorage: device, windowID: id)
    await other.start()
    await primary.createProfile("Work")
    let named = try XCTUnwrap(primary.profile.id)
    removeProfileAfterTest(named)
    var imported = BookmarkImport()
    let url = URL(string: "https://window-bookmark.test/")!
    imported.append(address: url.absoluteString, title: "Window bookmark", folderPath: [])
    let accepted = await other.importBookmarks(imported.preview(in: other.library), into: other.profile)
    XCTAssertTrue(accepted)
    let root = directory.appendingPathComponent("Exchange")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let sender = try SharedProfileFolder(root: root, stateDirectory: directory.appendingPathComponent("Peer"))
    let folder = try SharedProfileFolder(root: root, stateDirectory: directory.appendingPathComponent("Local"))
    let sent = try await primary.synchronizeInactiveProfile(nil, with: folder, listing: folder.list())
    XCTAssertTrue(sent)
    let remote = URL(string: "https://remote-bookmark.test/")!
    let catalog = try await sender.prepare(other.currentSharedProfile)
    var session = BrowserSession()
    var library = BrowsingLibrary()
    try catalog.apply(to: nil, session: &session, library: &library)
    library.bookmark(remote, title: "Remote bookmark", isPrivate: false)
    _ = try await sender.prepare(SharedProfile(id: nil, name: "Default", session: session, library: library))
    let received = try await primary.synchronizeInactiveProfile(nil, with: folder, listing: folder.list())
    XCTAssertTrue(received)
    XCTAssertEqual(Set(other.library.bookmarks.map(\.url)), [url, remote])
    XCTAssertTrue(primary.library.bookmarks.isEmpty)
    await primary.selectProfile(nil)
    XCTAssertEqual(primary.library, other.library)
  }

  @MainActor
  func testLeavingAnUntouchedProfilePreservesItsInitialTab() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.ProfileSwitch." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    let original = try XCTUnwrap(browser.session.selectedID)
    await browser.createProfile("Research")
    let named = try XCTUnwrap(browser.profile.id)
    removeProfileAfterTest(named)
    let second = try XCTUnwrap(browser.session.selectedID)
    await browser.selectProfile(nil)
    XCTAssertEqual(browser.session.selectedID, original)
    await browser.selectProfile(named)
    XCTAssertEqual(browser.session.selectedID, second)
    await browser.selectProfile(nil)
    XCTAssertNil(browser.profile.id)
  }

  @MainActor
  func testWindowsShareProfileStorageAndRestoreTheirOwnTabsAcrossProfileSwitches() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "Sight.WindowSessions." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = directory.appendingPathComponent("Device")
    let device = DeviceProfileStorage(directory: root, defaults: defaults)
    let first = BrowserController(deviceStorage: device, windowID: nil)
    await first.start()
    first.openRegularTab()
    let defaultSelection = try XCTUnwrap(first.session.selectedID)
    await first.createProfile("Work")
    let work = first.profile
    let workID = try XCTUnwrap(work.id)
    removeProfileAfterTest(workID)
    first.createSpace("Research")
    first.openRegularTab()
    let workSpace = first.session.selectedSpaceID
    let firstSelection = try XCTUnwrap(first.session.selectedID)
    let store = device.stores(for: workID).session
    let id = try await store.createWindow(from: first.session)
    let second = BrowserController(deviceStorage: device, windowID: id, profile: work)
    await second.start()
    XCTAssertEqual(second.session.selectedSpaceID, workSpace)
    XCTAssertEqual(second.session.tabs.count, 1)
    XCTAssertNil(second.session.tab(firstSelection))
    first.openRegularTab()
    second.openRegularTab()
    first.selectTab(firstSelection)
    let secondSelection = try XCTUnwrap(second.session.selectedID)
    second.addressText = "unsent-fixture"
    async let firstWrite: Void = first.flush()
    async let secondWrite: Void = second.flush()
    _ = await (firstWrite, secondWrite)
    let shared = directory.appendingPathComponent("Exchange")
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    let folder = try SharedProfileFolder(root: shared, stateDirectory: root.appendingPathComponent("Receipts"))
    let acknowledged = try await first.synchronizeProfile(with: folder)
    XCTAssertTrue(acknowledged)
    let files = try FileManager.default.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil)
    XCTAssertEqual(files.count, 1)
    let bytes = try Data(contentsOf: XCTUnwrap(files.first))
    let journal = try ProfileJournal.decode(bytes, for: workID)
    XCTAssertEqual(try journal.resolved(), first.currentSharedProfile)
    let contents = String(decoding: bytes, as: UTF8.self)
    for tab in (first.session.spaces + second.session.spaces).flatMap(\.tabs) {
      XCTAssertFalse(contents.contains(tab.id.uuidString))
    }
    XCTAssertFalse(contents.contains(id.uuidString))
    XCTAssertFalse(contents.contains("unsent-fixture"))
    let firstBytes = try Data(contentsOf: device.directory(for: workID).appendingPathComponent("session.json"))
    await second.selectProfile(nil)
    XCTAssertNil(second.session.tab(defaultSelection))
    XCTAssertNil(second.sessionWarning)
    second.openRegularTab()
    let secondDefaultTab = try XCTUnwrap(second.session.selectedID)
    second.openPrivateTab()
    await second.selectProfile(workID)
    XCTAssertEqual(second.session.selectedID, secondSelection)
    XCTAssertEqual(first.session.selectedID, firstSelection)
    await second.flush()
    XCTAssertEqual(try Data(contentsOf: device.directory(for: workID).appendingPathComponent("session.json")), firstBytes)

    let reopened = DeviceProfileStorage(directory: root, defaults: defaults)
    let a = BrowserController(deviceStorage: reopened, windowID: nil, profile: work)
    let b = BrowserController(deviceStorage: reopened, windowID: id, profile: work)
    await a.start()
    await b.start()
    XCTAssertEqual(a.session, first.session)
    XCTAssertEqual(b.session, second.session)
    XCTAssertFalse(b.addressText.contains("unsent-fixture"))
    await a.selectProfile(nil)
    await b.selectProfile(nil)
    XCTAssertEqual(a.session.selectedID, defaultSelection)
    XCTAssertEqual(b.session.selectedID, secondDefaultTab)
    XCTAssertFalse(b.session.tabs.contains(where: \.isPrivate))
    await a.flush()
    await b.flush()
  }

  @MainActor
  func testWorkspaceRestoreKeepsOtherSpacesDormantAndRetainsPinnedHomeAfterClose() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let home = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let other = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/second.html"))
    var saved = BrowserSession()
    let personal = saved.selectedSpaceID
    let pinned = saved.open(url: home)
    saved.pinTab(pinned)
    saved.update(pinned, url: other, title: "Second Fixture")
    let work = try XCTUnwrap(saved.createSpace("Work"))
    saved.selectSpace(work)
    let workTab = saved.open(url: home)
    try await store.save(saved)

    let browser = BrowserController(store: store)
    await browser.start()
    XCTAssertEqual(browser.session.selectedID, workTab)
    XCTAssertEqual(browser.realizedPageCount, 1)
    browser.selectSpace(personal)
    XCTAssertEqual(browser.session.selectedID, pinned)
    XCTAssertEqual(browser.realizedPageCount, 2)
    browser.closeSelected()
    XCTAssertEqual(browser.session.tab(pinned)?.pin?.home, home)
    XCTAssertEqual(browser.session.tab(pinned)?.url, home)
    XCTAssertNotEqual(browser.session.selectedID, pinned)
    XCTAssertEqual(browser.realizedPageCount, 1)
    await browser.flush()
    let restored = try await store.load()
    XCTAssertEqual(restored, .restored(browser.session))
  }

  @MainActor
  func testWorkspaceImportPersistsBeforeReplacingCurrentSession() async throws {
    enum ExpectedFailure: Error { case save }
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    var imported = BrowserSession()
    imported.createSpace("Imported Space")
    let failing = BrowserController(store: store) { _ in throw ExpectedFailure.save }
    await failing.start()
    let prior = failing.session
    let failed = await failing.importWorkspace(imported)
    XCTAssertFalse(failed)
    XCTAssertEqual(failing.session, prior)

    let browser = BrowserController(store: store)
    await browser.start()
    let replaced = await browser.importWorkspace(imported)
    XCTAssertTrue(replaced)
    XCTAssertEqual(browser.session, imported)
    let restored = try await store.load()
    XCTAssertEqual(restored, .restored(imported))
  }

  @MainActor
  func testClipboardCommandsLeaveBlankTabsAndUnusableClipboardAlone() async {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let board = NSPasteboard(name: .init("SightTests-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("untouched", forType: .string)
    browser.addressText = "my draft"
    browser.copyAddress(clean: false, to: board)
    XCTAssertEqual(board.string(forType: .string), "untouched")
    for payload in ["   ", ""] {
      board.clearContents()
      board.setString(payload, forType: .string)
      browser.pasteAndGo(from: board)
      XCTAssertEqual(browser.addressText, "my draft")
    }
    board.clearContents()
    board.setData(Data([0, 1, 2]), forType: .init("com.example.sight-test"))
    browser.pasteAndGo(from: board)
    XCTAssertEqual(browser.addressText, "my draft")
    XCTAssertEqual(browser.realizedPageCount, 0)
  }

  func testSafariBookmarkExportWithoutOuterListKeepsFoldersAndRootLinks() throws {
    let html = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <HTML><META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
      <TITLE>Bookmarks</TITLE><H1>Bookmarks</H1>
      <DT><H3 FOLDED>Favorites</H3><DL><p><DT><A HREF="https://first.test/">First</A></DL><p>
      <DT><H3 FOLDED>Travel</H3><DL><p><DT><A HREF="https://second.test/">Second</A></DL><p>
      <DT><A HREF="https://root.test/">Root</A></HTML>
      """
    let preview = try BookmarkHTMLFile.parse(Data(html.utf8)).preview(in: BrowsingLibrary())
    XCTAssertEqual(preview.additions.map(\.title), ["First", "Second", "Root"])
    XCTAssertEqual(preview.additions.map(\.folderPath), [["Favorites"], ["Travel"], nil])
  }

  func testUnmarkedBookmarkHTMLNeedsExportMetadata() throws {
    let glossary = "<dl><dt><a href='https://terms.test/'>Term</a><dd>Its definition</dl>"
    XCTAssertThrowsError(try BookmarkHTMLFile.parse(Data(glossary.utf8)))
    let export = "<title>Bookmarks</title>" + glossary
    let parsed = try BookmarkHTMLFile.parse(Data(export.utf8))
    XCTAssertEqual(parsed.preview(in: BrowsingLibrary()).additions.count, 1)
  }

  @MainActor
  func testFailedBookmarkImportAndUndoCanBeRetried() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let path = directory.appendingPathComponent("library.json")
    var file = BookmarkImport()
    file.append(address: "https://example.test/", title: "Existing in export", folderPath: [])
    let preview = file.preview(in: browser.library)
    // A directory at the store path makes the next write fail deterministically.
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    let failed = await browser.importBookmarks(preview, into: browser.profile)
    XCTAssertFalse(failed)
    XCTAssertTrue(browser.library.bookmarks.isEmpty)
    XCTAssertFalse(browser.library.canUndoBookmarkImport)
    try FileManager.default.removeItem(at: path)
    let saved = await browser.importBookmarks(preview, into: browser.profile)
    XCTAssertTrue(saved)
    let disk = try Data(contentsOf: path)
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    let failedUndo = await browser.undoBookmarkImport()
    XCTAssertFalse(failedUndo)
    XCTAssertEqual(browser.library.bookmarks, preview.additions)
    XCTAssertTrue(browser.library.canUndoBookmarkImport)
    try FileManager.default.removeItem(at: path)
    try disk.write(to: path)
    let undone = await browser.undoBookmarkImport()
    XCTAssertTrue(undone)
    let result = try await BrowsingLibraryStore(directory: directory).load()
    XCTAssertTrue(result.bookmarks.isEmpty)
  }

  @MainActor
  func testBookmarkHTMLPreviewIsOfflineProfileBoundAndUndoable() async throws {
    let directory = temporaryDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let html = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <DL><p><DT><H3>Personal</H3><DL><p><DT><H3>Recipes</H3><DL>
      <DT><A HREF='https://tea.test/?a=1&amp;b=2'>茶 &amp; Café</A>
      <DD>See <a href='https://description.test/'>details</a>
      </DL></DL><DT><H3>Work</H3><DL><DT><H3>Recipes</H3><DL>
      <DT><A HREF='https://tea.test/?a=1&amp;b=2'>Another title</A>
      <DT><A HREF='https://coffee.test/'>Coffee</A><DT><A HREF='file:///local'>Skip</A>
      <DT><A>Missing URL</A><script src='http://127.0.0.1:8765/never'></script>
      """
    let file = directory.appendingPathComponent("export.html")
    try Data(html.utf8).write(to: file)
    let parsed = try BookmarkHTMLFile.read(file)
    let preview = parsed.preview(in: browser.library)
    XCTAssertEqual(preview.additions.map(\.title), ["茶 & Café", "Coffee"])
    XCTAssertEqual(preview.additions.map(\.folderPath), [["Personal", "Recipes"], ["Work", "Recipes"]])
    XCTAssertEqual(preview.duplicates, 1)
    XCTAssertEqual(preview.skipped, 2)
    XCTAssertTrue(browser.library.bookmarks.isEmpty)
    let profile = browser.profile
    browser.openPrivateTab()
    await browser.importBookmarks(preview, into: profile)
    XCTAssertTrue(browser.library.bookmarks.isEmpty)
    browser.closeSelected()
    await browser.importBookmarks(preview, into: .init(id: UUID(), name: "Other"))
    XCTAssertTrue(browser.library.bookmarks.isEmpty)
    await browser.importBookmarks(preview, into: profile)
    XCTAssertEqual(browser.library.bookmarks, preview.additions)
    XCTAssertEqual(browser.realizedPageCount, 0)
    await browser.flush()
    let reopened = BrowserController(sessionDirectory: directory)
    await reopened.start()
    XCTAssertTrue(reopened.library.canUndoBookmarkImport)
    await reopened.undoBookmarkImport()
    await reopened.flush()
    let saved = try await BrowsingLibraryStore(directory: directory).load()
    XCTAssertTrue(saved.bookmarks.isEmpty)
    XCTAssertFalse(saved.canUndoBookmarkImport)
    XCTAssertThrowsError(try BookmarkHTMLFile.parse(Data("<a href='https://example.test/'>x</a>".utf8)))
  }

  @MainActor
  func testExternalLinksDuringRestoreKeepOrderAndSavedTabsDormant() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    var restored = BrowserSession()
    let base = URL(string: "http://127.0.0.1:8765")!
    let saved = restored.open(url: base.appendingPathComponent("first-saved"))
    try await store.save(restored)
    let browser = BrowserController(store: store)
    let first = base.appendingPathComponent("index.html")
    let second = base.appendingPathComponent("second.html")
    for url in [URL(fileURLWithPath: "/unsupported"), first, second] {
      browser.openExternalLink(url)
    }
    XCTAssertEqual(browser.realizedPageCount, 0)
    await browser.start()
    let committed = await waitUntil {
      browser.session.tabs.map(\.url) == [restored.tab(saved)?.url, first, second]
    }
    XCTAssertTrue(committed)
    XCTAssertEqual(browser.status.committedURL, second)
    XCTAssertEqual(browser.realizedPageCount, 2)
    XCTAssertEqual(browser.session.tabs.first?.id, saved)
    await browser.flush()
  }

  @MainActor
  func testExternalLinksUseSelectedProfileAndPrivateStore() async throws {
    let directory = temporaryDirectory()
    let suite = "Sight.Tests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: directory)
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    await browser.createProfile("Research")
    let profile = try XCTUnwrap(browser.profile.id)
    removeProfileAfterTest(profile)
    let blank = browser.session.selectedID
    let regularURL = URL(string: "http://127.0.0.1:8765/index.html")!
    let privateURL = URL(string: "http://127.0.0.1:8765/second.html")!
    browser.openExternalLink(regularURL)
    let regular = await waitUntil { browser.status.committedURL == regularURL }
    XCTAssertTrue(regular)
    XCTAssertEqual(browser.session.selectedID, blank)
    XCTAssertEqual(browser.selectedPage?.webView.configuration.websiteDataStore.identifier, profile)
    browser.openPrivateTab()
    browser.openExternalLink(privateURL)
    let privatePage = await waitUntil { browser.status.committedURL == privateURL }
    XCTAssertTrue(privatePage)
    XCTAssertEqual(browser.selectedPage?.webView.configuration.websiteDataStore.isPersistent, false)
    XCTAssertTrue(browser.isPrivateSelection)
    browser.openExternalLink(URL(string: "https://user:pass@example.test/")!)
    XCTAssertEqual(browser.session.tabs.count, 2)
    await browser.selectProfile(nil)
    XCTAssertTrue(browser.library.history.isEmpty)
    await browser.selectProfile(profile)
    XCTAssertEqual(browser.session.tabs.compactMap(\.url), [regularURL])
    XCTAssertEqual(browser.library.history.map(\.url), [regularURL])
    await browser.selectProfile(nil)
  }

  @MainActor
  func testClipboardFollowsPrivateSelectionAndFinalRedirectAddress() async {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    let board = NSPasteboard(name: .init("SightTests-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    let base = "http://127.0.0.1:8765"
    browser.addressText = base + "/index.html?utm_source=test#public"
    XCTAssertTrue(browser.submitAddress())
    let regular = await waitUntil { browser.session.tabs.first?.title == "First Fixture" }
    XCTAssertTrue(regular)
    browser.openPrivateTab()
    XCTAssertNil(browser.addressForCopy)
    let item = NSPasteboardItem()
    item.setString("  ", forType: .string)
    item.setString(base + "/redirect", forType: .URL)
    board.clearContents()
    board.writeObjects([item])
    browser.pasteAndGo(from: board)
    let redirected = await waitUntil { browser.status.committedURL?.path == "/second.html" }
    XCTAssertTrue(redirected)
    browser.addressText = "private draft"
    browser.copyAddress(clean: false, to: board)
    XCTAssertEqual(board.string(forType: .URL), base + "/second.html")
    XCTAssertEqual(board.string(forType: .string), base + "/second.html")
    XCTAssertEqual(browser.addressText, "private draft")
    browser.closeSelected()
    browser.copyAddress(clean: true, to: board)
    XCTAssertEqual(board.string(forType: .string), base + "/index.html#public")
    XCTAssertFalse(browser.library.history.contains { $0.url.path == "/second.html" })
    await browser.flush()
  }

  @MainActor
  func testSearchProviderFollowsTheProfileAcrossWindowsAndRelaunch() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let device = DeviceProfileStorage(directory: directory)
    let browser = BrowserController(deviceStorage: device, windowID: nil)
    await browser.start()
    XCTAssertEqual(browser.sitePreferences.searchEngine, .duckDuckGo)
    let id = try await device.stores(for: nil).session.createWindow(from: browser.session)
    let peer = BrowserController(deviceStorage: device, windowID: id)
    await peer.start()
    browser.setSearchEngine(.bing)
    XCTAssertEqual(peer.addressIntent(for: "field notes"), AddressIntent(text: "field notes", searchEngine: .bing))
    await browser.createProfile("Fieldwork")
    let profile = try XCTUnwrap(browser.profile.id)
    removeProfileAfterTest(profile)
    XCTAssertEqual(browser.sitePreferences.searchEngine, .duckDuckGo)
    browser.setSearchEngine(.google)
    browser.openPrivateTab()
    browser.addressText = "unsent private query"
    XCTAssertEqual(browser.addressIntent(for: browser.addressText), AddressIntent(text: browser.addressText, searchEngine: .google))
    XCTAssertNil(browser.selectedPage)
    XCTAssertTrue(browser.library.history.isEmpty)
    let reopened = BrowserController(sessionDirectory: directory)
    await reopened.start()
    await reopened.selectProfile(profile)
    XCTAssertEqual(reopened.sitePreferences.searchEngine, .google)
    XCTAssertTrue(reopened.library.history.isEmpty)
    await reopened.selectProfile(nil)
    XCTAssertEqual(reopened.sitePreferences.searchEngine, .bing)
    await browser.selectProfile(nil)
  }

  @MainActor
  func testUncommittedAddressDoesNotStartWebKit() async {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(store: SessionStore(directory: directory))
    await browser.start()
    browser.addressText = "several search terms"
    XCTAssertEqual(browser.realizedPageCount, 0)
    XCTAssertEqual(browser.origin, "No committed page")
    browser.addressText = "mailto:alice@example.test"
    XCTAssertFalse(browser.submitAddress())
    XCTAssertEqual(browser.realizedPageCount, 0)
    XCTAssertNotNil(browser.status.error)
  }

  @MainActor
  func testReloadDoesNotSubmitAnAddressDraftInAnEmptyTab() async {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(store: SessionStore(directory: directory))
    await browser.start()
    browser.addressText = "unsubmitted search terms"

    browser.reload()
    XCTAssertFalse(browser.canReloadFromOrigin)
    browser.reloadFromOrigin()

    XCTAssertEqual(browser.realizedPageCount, 0)
    XCTAssertEqual(browser.addressText, "unsubmitted search terms")
    XCTAssertNil(browser.status.committedURL)
  }

  @MainActor
  func testOriginReloadRevalidatesSharedScriptAndPreservesPrivateTabHistory() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    browser.openPrivateTab()
    let id = try XCTUnwrap(browser.session.selectedID)
    let run = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    let root = "http://127.0.0.1:8765/reload-test/" + run + "/"

    func visit(_ name: String) async throws -> String {
      browser.addressText = root + name
      XCTAssertTrue(browser.submitAddress())
      let loaded = await waitUntil {
        browser.canReloadFromOrigin && browser.status.committedURL?.lastPathComponent == name
          && browser.selectedPage?.webView.title?.hasPrefix(name + " revision ") == true
      }
      XCTAssertTrue(loaded)
      return try XCTUnwrap(browser.selectedPage?.webView.title)
    }

    let first = try await visit("first")
    let cached = try await visit("second")
    XCTAssertEqual(first.split(separator: " ").last, cached.split(separator: " ").last)
    let page = try XCTUnwrap(browser.selectedPage)
    browser.addressText = "unsubmitted draft"
    browser.reloadFromOrigin()
    let fresh = await waitUntil {
      browser.canReloadFromOrigin && page.webView.title?.hasPrefix("second revision ") == true
        && page.webView.title != cached
    }
    XCTAssertTrue(fresh)
    XCTAssertEqual(browser.session.selectedID, id)
    XCTAssertEqual(page.webView.url?.absoluteString, root + "second")
    browser.goBack()
    let back = await waitUntil { browser.status.committedURL?.absoluteString == root + "first" }
    XCTAssertTrue(back)
    XCTAssertTrue(browser.library.history.isEmpty)
    await browser.flush()
  }

  @MainActor
  func testSameDocumentNavigationUpdatesAddressAndPersistedSession() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let browser = BrowserController(store: store)
    await browser.start()
    let origin = "http://127.0.0.1:8765"
    browser.addressText = origin + "/index.html"
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.session.tabs.first?.title == "First Fixture" }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(browser.selectedPage)

    _ = try await page.webView.evaluateJavaScript(
      "history.pushState(null, '', '/changed?mode=fixture#bookmark'); true")

    let updated = origin + "/changed?mode=fixture#bookmark"
    let changed = await waitUntil { browser.addressText == updated }
    XCTAssertTrue(changed)
    XCTAssertEqual(browser.status.committedURL?.absoluteString, updated)
    XCTAssertEqual(browser.origin, origin)
    await browser.flush()
    let persisted = try await store.load()
    XCTAssertEqual(persisted, .restored(browser.session))

    _ = try await page.webView.evaluateJavaScript("history.back(); true")

    let returned = await waitUntil { browser.addressText == origin + "/index.html" }
    XCTAssertTrue(returned)
    XCTAssertEqual(browser.status.committedURL?.absoluteString, origin + "/index.html")
    await browser.flush()
    let restored = try await store.load()
    XCTAssertEqual(restored, .restored(browser.session))
  }

  @MainActor
  func testProvisionalHistoryKeepsTheSavedPageAndRetryKeepsForwardHistory() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let browser = BrowserController(store: store)
    await browser.start()
    let origin = "http://127.0.0.1:8765"
    let slow = origin + "/slow-history?test=\(UUID())"
    let second = origin + "/second.html"

    browser.addressText = slow
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    let mainDocumentStreaming = await waitUntil {
      browser.status.committedURL?.absoluteString == slow && page.webView.isLoading
    }
    XCTAssertTrue(mainDocumentStreaming)
    browser.addressText = second
    XCTAssertTrue(browser.submitAddress())
    let moved = await waitUntil {
      browser.status.committedURL?.absoluteString == second && !page.webView.isLoading
    }
    XCTAssertTrue(moved)

    browser.goBack()
    guard await waitUntil({ page.isMainFrameProvisional }) else {
      return XCTFail("Expected history to request an uncached main document")
    }
    await browser.flush()
    XCTAssertEqual(browser.status.committedURL?.absoluteString, second)
    let saved = try await store.load()
    guard case .restored(let session) = saved else { return XCTFail("Expected a saved session") }
    XCTAssertEqual(session.tabs.first?.url?.absoluteString, second)
    browser.stop()

    browser.reload()
    let retried = await waitUntil { browser.status.committedURL?.absoluteString == slow }
    XCTAssertTrue(retried)
    XCTAssertTrue(page.webView.canGoForward)
    browser.goForward()
    let wentForward = await waitUntil { browser.status.committedURL?.absoluteString == second }
    XCTAssertTrue(wentForward)
    await browser.flush()
  }

  @MainActor
  func testDirectionalBackMatchesWebKitForAutomaticHistoryEntries() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(store: SessionStore(directory: directory))
    await browser.start()
    let first = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let automatic = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/history-without-gesture"))
    let pushedURL = try XCTUnwrap(URL(string: automatic.absoluteString + "?automatic"))
    let reference = WKWebView()
    reference.load(URLRequest(url: first))
    let referenceLoaded = await waitUntil { reference.title == "First Fixture" }
    XCTAssertTrue(referenceLoaded)
    reference.load(URLRequest(url: automatic))
    let referenceEntry = await waitUntil {
      reference.backForwardList.currentItem?.url == pushedURL && !reference.isLoading
    }
    XCTAssertTrue(referenceEntry)
    // WebKit versions differ on whether the gesture-free entry appears in the back list.
    let referenceHistory = reference.backForwardList.backList.map(\.url)
    XCTAssertEqual(referenceHistory.first, first)
    XCTAssertNotNil(reference.goBack())
    let referenceReturned = await waitUntil {
      reference.backForwardList.forwardItem != nil && !reference.isLoading
    }
    XCTAssertTrue(referenceReturned)
    let destination = try XCTUnwrap(reference.backForwardList.currentItem?.url)

    browser.addressText = first.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let firstLoaded = await waitUntil { browser.session.tabs.first?.title == "First Fixture" }
    XCTAssertTrue(firstLoaded)
    browser.addressText = automatic.absoluteString
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    let automaticEntry = await waitUntil {
      browser.status.committedURL == pushedURL && !page.webView.isLoading
    }
    XCTAssertTrue(automaticEntry)
    XCTAssertEqual(page.webView.backForwardList.backList.map(\.url), referenceHistory)

    browser.goBack()

    let returned = await waitUntil { browser.status.committedURL == destination }
    XCTAssertTrue(returned)
    await browser.flush()
  }

  @MainActor
  func testIdenticalURLHistoryTraversalDoesNotBlockTheNextPage() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let browser = BrowserController(store: store)
    await browser.start()
    let url = "http://127.0.0.1:8765/index.html"
    browser.addressText = url
    XCTAssertTrue(browser.submitAddress())
    let loaded = await waitUntil { browser.session.tabs.first?.title == "First Fixture" }
    XCTAssertTrue(loaded)
    let page = try XCTUnwrap(browser.selectedPage)
    _ = try await page.webView.evaluateJavaScript("history.pushState(1, '', location.href); true")
    let added = await waitUntil { page.webView.backForwardList.backItem?.url.absoluteString == url }
    XCTAssertTrue(added)

    browser.goBack()
    let traversed = await waitUntil {
      page.webView.backForwardList.forwardItem?.url.absoluteString == url
    }
    XCTAssertTrue(traversed)
    XCTAssertEqual(browser.addressText, url)
    _ = try await page.webView.evaluateJavaScript("document.querySelector('a').click(); true")

    let second = "http://127.0.0.1:8765/second.html"
    let navigated = await waitUntil { browser.status.committedURL?.absoluteString == second }
    XCTAssertTrue(navigated)
    await browser.flush()
    let saved = try await store.load()
    XCTAssertEqual(saved, .restored(browser.session))
  }

  @MainActor
  func testReloadAfterStoppingACompletedFragmentTraversalWithDuplicateEntries() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(store: SessionStore(directory: directory))
    await browser.start()
    let url = "http://127.0.0.1:8765/slow-with-frame"
    browser.addressText = url
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    guard await waitUntil({ browser.session.tabs.first?.title == "Slow Frame Host" }) else {
      return XCTFail("Expected the main document while its iframe loads")
    }
    _ = try await page.webView.evaluateJavaScript(
      """
      window.beforeReload = true;
      history.pushState(1, '', '#place');
      history.pushState(2, '', '#middle');
      history.pushState(3, '', '#place');
      history.pushState(4, '', '#after');
      true;
      """)
    guard await waitUntil({ browser.addressText == url + "#after" }) else {
      return XCTFail("Expected the last fragment before traversing Back")
    }
    let history = page.webView.backForwardList
    XCTAssertEqual(history.backList.filter { $0.url.absoluteString == url + "#place" }.count, 2)
    let destination = try XCTUnwrap(history.backItem)
    browser.goBack()
    guard
      await waitUntil({
        history.currentItem === destination && browser.addressText == url + "#place"
      })
    else {
      return XCTFail("Expected Back to reach the most recent duplicate")
    }
    XCTAssertTrue(browser.status.isLoading)
    XCTAssertFalse(page.isMainFrameProvisional)
    browser.stop()
    browser.reload()

    let reloading = await waitUntil { browser.status.isLoading }
    XCTAssertTrue(reloading)
    let finished = await waitUntil { !browser.status.isLoading && !page.webView.isLoading }
    XCTAssertTrue(finished)
    let replaced = try await page.webView.evaluateJavaScript("window.beforeReload === undefined")
    XCTAssertEqual(replaced as? Bool, true)
    XCTAssertEqual(browser.addressText, url + "#place")
    XCTAssertEqual(history.currentItem, destination)
    XCTAssertEqual(history.forwardItem?.url.absoluteString, url + "#after")
    await browser.flush()
  }

  @MainActor
  func testSameDocumentLinkUpdatesTheSessionWhileAnIframeLoads() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let browser = BrowserController(store: store)
    await browser.start()
    let url = "http://127.0.0.1:8765/slow-with-frame"
    browser.addressText = url
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    let iframeLoading = await waitUntil {
      browser.session.tabs.first?.title == "Slow Frame Host" && page.webView.isLoading
    }
    XCTAssertTrue(iframeLoading)

    _ = try await page.webView.evaluateJavaScript("document.querySelector('a').click(); true")

    let updated = await waitUntil { browser.addressText == url + "#place" }
    XCTAssertTrue(updated)
    XCTAssertTrue(page.webView.isLoading)
    XCTAssertFalse(page.isMainFrameProvisional)
    XCTAssertEqual(browser.status.committedURL?.absoluteString, url + "#place")
    await browser.flush()
    let saved = try await store.load()
    XCTAssertEqual(saved, .restored(browser.session))

    XCTAssertTrue(browser.status.isLoading)
    browser.goBack()
    let returned = await waitUntil { browser.addressText == url }
    XCTAssertTrue(returned)
    let finished = await waitUntil { !browser.status.isLoading }
    XCTAssertTrue(finished)
  }

  @MainActor
  func testFlushWaitsForASnapshotQueuedDuringAnEarlierWrite() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    let permits = AsyncStream<Void>.makeStream()
    let secondWriteStarted = expectation(description: "Second write started")
    let flushReturnedEarly = expectation(description: "Flush returned before the second write")
    flushReturnedEarly.isInverted = true
    let browser = BrowserController(store: store) { snapshot in
      if snapshot.tabs.count == 3 { secondWriteStarted.fulfill() }
      var iterator = permits.stream.makeAsyncIterator()
      _ = await iterator.next()
      try await store.save(snapshot)
    }
    await browser.start()
    browser.openTab()

    let enqueue = Task { @MainActor in
      browser.openTab()
      permits.continuation.yield(())
      await fulfillment(of: [secondWriteStarted], timeout: 5)
      await fulfillment(of: [flushReturnedEarly], timeout: 0.2)
      permits.continuation.yield(())
    }
    await browser.flush()
    let saved = try await store.load()
    if saved != .restored(browser.session) { flushReturnedEarly.fulfill() }
    await enqueue.value
    permits.continuation.finish()
    XCTAssertEqual(saved, .restored(browser.session))
  }

  @MainActor
  func testRetryLoadsTheProvisionalFailureWithoutReplacingTheCommittedPage() async throws {
    let first = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/index.html"))
    let untrusted = try XCTUnwrap(URL(string: "https://127.0.0.1:8766/index.html"))
    var finished = false
    var failures = 0
    let page = PageDriver(dataStore: .nonPersistent()) { change in
      if case .finished = change { finished = true }
      if case .failed = change { failures += 1 }
    }
    page.open(first)
    let loaded = await waitUntil { finished }
    XCTAssertTrue(loaded)

    page.open(untrusted)
    let failed = await waitUntil { failures == 1 }
    XCTAssertTrue(failed)
    XCTAssertEqual(page.committedURL, first)

    XCTAssertTrue(page.reload())
    let retried = await waitUntil { failures == 2 }
    XCTAssertTrue(retried)
    XCTAssertEqual(page.committedURL, first)
  }

  @MainActor
  func testReloadRetriesAFirstLoadStoppedBeforeCommit() async {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(store: SessionStore(directory: directory))
    await browser.start()
    let url = "http://127.0.0.1:8765/slow-frame"
    browser.addressText = url
    XCTAssertTrue(browser.submitAddress())
    let started = await waitUntil { browser.status.isLoading }
    XCTAssertTrue(started)
    XCTAssertNil(browser.status.committedURL)

    browser.stop()
    XCTAssertNil(browser.status.committedURL)
    browser.addressText = "this draft is not a retry destination"
    browser.reload()

    let retried = await waitUntil { browser.status.committedURL?.absoluteString == url }
    XCTAssertTrue(retried)
    XCTAssertNil(browser.status.error)
    await browser.flush()
  }

  @MainActor
  private func waitUntil(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(8)
    while !predicate() && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return predicate()
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
  }
}

private final class PrintCompletion: NSObject {
  let done = XCTestExpectation(description: "WebKit finished printing")
  private(set) var succeeded = false

  @objc func finished(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
    succeeded = success
    done.fulfill()
  }
}

extension BrowserControllerTests {
  @MainActor
  func testPaletteCapturesVisibleProseAndDiscardsStaleNavigationCallbacks() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/article.html"
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    let captured = await waitUntil { page.paletteText?.contains("Restoring the orchard") == true }
    XCTAssertTrue(captured)
    let original = try XCTUnwrap(page.paletteText)
    XCTAssertFalse(original.contains("Unpublished paragraph"))
    XCTAssertFalse(original.contains("Field notes"))
    browser.togglePalette()
    let palette = try XCTUnwrap(browser.palette)
    let tab = try XCTUnwrap(browser.session.selectedID)
    palette.query = "old trees have begun to flower"
    let bodyMatch = await waitUntil { palette.rows.contains { $0.id == .match(.tab(tab)) } }
    XCTAssertTrue(bodyMatch)
    browser.dismissPalette()

    _ = try await page.webView.evaluateJavaScript("""
      document.body.innerHTML = '<p>Current article</p><details><summary>Notes</summary>Closed passage</details>'
        + '<p contenteditable>Draft passage</p><textarea>Typed notes</textarea>'
        + '<section aria-hidden="TRUE">Hidden passage</section><iframe srcdoc="Frame passage"></iframe>';
      history.pushState(null, '', '?revised'); true
      """)
    let revised = await waitUntil { page.paletteText == "Current article Notes" }
    XCTAssertTrue(revised)
    let revisedURL = try XCTUnwrap(page.committedURL)
    var staleUpdate = false
    page.capturePaletteText(for: revisedURL) { staleUpdate = true }
    // A fresh load of the same URL also replaces the document that owns the excerpt.
    page.open(revisedURL)
    XCTAssertNil(page.paletteText)
    let replaced = await waitUntil { page.paletteText?.contains("Restoring the orchard") == true }
    XCTAssertTrue(replaced)
    XCTAssertFalse(staleUpdate)
    await browser.flush()
  }

  @MainActor
  func testPaletteExcludesHTTPFailuresAndPrivateDocuments() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let regular = try XCTUnwrap(browser.selectedPage)
    let captured = await waitUntil { regular.paletteText?.contains("First fixture page") == true }
    XCTAssertTrue(captured)
    browser.addressText = "http://127.0.0.1:8765/missing-palette-fixture.html"
    XCTAssertTrue(browser.submitAddress())
    let failedHTTP = await waitUntil {
      regular.committedURL?.path == "/missing-palette-fixture.html" && !browser.status.isLoading
    }
    XCTAssertTrue(failedHTTP)
    // Python's fixture server sends a readable HTML document for the 404.
    let body = try await regular.webView.evaluateJavaScript("document.body.innerText") as? String
    XCTAssertTrue(body?.contains("404") == true)
    XCTAssertNil(regular.paletteText)

    browser.openPrivateTab()
    browser.addressText = "http://127.0.0.1:8765/index.html"
    XCTAssertTrue(browser.submitAddress())
    let page = try XCTUnwrap(browser.selectedPage)
    let loaded = await waitUntil { page.committedURL?.path == "/index.html" && !browser.status.isLoading }
    XCTAssertTrue(loaded)
    let privateURL = try XCTUnwrap(page.committedURL)
    page.capturePaletteText(for: privateURL) { XCTFail("A private document published palette text") }
    _ = try await page.webView.evaluateJavaScript("document.readyState", in: nil, contentWorld: .defaultClient)
    XCTAssertNil(page.paletteText)
    await browser.flush()
  }

  @MainActor
  func testPaletteMatchesDormantMetadataWithoutRealizingItsPage() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    var saved = BrowserSession()
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/article.html"))
    let dormant = saved.open(url: url)
    saved.update(dormant, url: url, title: "Dormant orchard")
    _ = saved.open()
    try await store.save(saved)
    let browser = BrowserController(sessionDirectory: directory)
    await browser.start()
    XCTAssertEqual(browser.realizedPageCount, 0)
    browser.togglePalette()
    let palette = try XCTUnwrap(browser.palette)
    palette.query = "Dormant orchard"
    let found = await waitUntil { palette.rows.contains { $0.id == .match(.tab(dormant)) } }
    XCTAssertTrue(found)
    palette.query = "volunteers recorded"
    let done = await waitUntil { !palette.searching }
    XCTAssertTrue(done)
    XCTAssertFalse(palette.rows.contains { $0.id == .match(.tab(dormant)) })
    XCTAssertEqual(browser.realizedPageCount, 0)
    await browser.flush()
  }
}

extension BrowserControllerTests {
  @MainActor
  func testSharePageUsesCommittedURLFromFileActionAndNotesOrRemindersPaletteMatches() async throws {
    let browser = try await makePageCommandBrowser()
    var presented: [URL] = []
    // Returning without choosing a service models dismissing the picker. No data leaves this test.
    browser.presentPageShare = { url, _ in presented.append(url) }
    let base = "http://127.0.0.1:8765"
    let final = try XCTUnwrap(URL(string: base + "/second.html"))
    browser.addressText = base + "/redirect"
    XCTAssertTrue(browser.submitAddress())
    let settled = await waitUntil {
      browser.shareablePageURL == final && browser.library.history.first?.title == "Second Fixture"
    }
    XCTAssertTrue(settled)
    let library = browser.library
    let session = browser.session
    browser.addressText = "https://draft.example.test/unsent"
    browser.shareSelectedPage()
    XCTAssertEqual(presented, [final])
    XCTAssertEqual(browser.addressText, "https://draft.example.test/unsent")

    for query in ["Notes", "Reminders"] {
      browser.togglePalette()
      let palette = try XCTUnwrap(browser.palette)
      palette.query = query
      let searched = await waitUntil { !palette.searching }
      XCTAssertTrue(searched)
      let actions = palette.rows.compactMap { row -> CommandPalette.Action? in
        guard case .action(let action) = row.id else { return nil }
        return action
      }
      XCTAssertEqual(actions, [.sharePage])
      palette.activate(.action(.sharePage))
      XCTAssertNil(browser.palette)
    }
    XCTAssertEqual(presented, [final, final, final])
    XCTAssertEqual(browser.session, session)
    XCTAssertEqual(browser.library, library)
    XCTAssertEqual(browser.addressText, "https://draft.example.test/unsent")
    await browser.flush()
  }

  @MainActor
  func testSharePageRejectsBlankPrivateAndRetiredPaletteChoices() async throws {
    let browser = try await makePageCommandBrowser()
    var presented: [URL] = []
    browser.presentPageShare = { url, _ in presented.append(url) }
    browser.addressText = "https://unused.example.test/"
    XCTAssertNil(browser.shareablePageURL)
    browser.shareSelectedPage()
    XCTAssertTrue(presented.isEmpty)
    XCTAssertEqual(browser.realizedPageCount, 0)

    let publicTab = try XCTUnwrap(browser.session.selectedID)
    let address = "http://127.0.0.1:8765/index.html"
    browser.addressText = address
    XCTAssertTrue(browser.submitAddress())
    let available = await waitUntil { browser.shareablePageURL?.absoluteString == address }
    XCTAssertTrue(available)
    browser.togglePalette()
    let previous = try XCTUnwrap(browser.palette)
    previous.query = "Notes"
    let matched = await waitUntil { previous.rows.contains { $0.id == .action(.sharePage) } }
    XCTAssertTrue(matched)
    browser.openPrivateTab()
    browser.addressText = "http://127.0.0.1:8765/article.html"
    XCTAssertTrue(browser.submitAddress())
    let privateLoaded = await waitUntil {
      browser.status.committedURL?.path == "/article.html" && !browser.status.isLoading
    }
    XCTAssertTrue(privateLoaded)
    XCTAssertNil(browser.shareablePageURL)
    browser.shareSelectedPage()
    previous.activate(.action(.sharePage))
    browser.togglePalette()
    let privatePalette = try XCTUnwrap(browser.palette)
    privatePalette.query = "Reminders"
    let searched = await waitUntil { !privatePalette.searching }
    XCTAssertTrue(searched)
    XCTAssertFalse(privatePalette.rows.contains { $0.id == .action(.sharePage) })
    privatePalette.activate(.action(.sharePage))
    browser.selectTab(publicTab)
    previous.activate(.action(.sharePage))
    XCTAssertTrue(presented.isEmpty)
    XCTAssertEqual(browser.shareablePageURL?.absoluteString, address)
    await browser.flush()
  }

  @MainActor
  func testSharePageRejectsCredentialsAndPendingOrFailedNavigation() async throws {
    let browser = try await makePageCommandBrowser()
    var presented: [URL] = []
    browser.presentPageShare = { url, _ in presented.append(url) }
    browser.addressText = "http://fixture:fixture@127.0.0.1:8765/index.html"
    XCTAssertFalse(browser.submitAddress())
    XCTAssertNil(browser.shareablePageURL)
    browser.shareSelectedPage()
    let original = "http://127.0.0.1:8765/index.html?fixture=public#anchor"
    browser.addressText = original
    XCTAssertTrue(browser.submitAddress())
    let available = await waitUntil { browser.shareablePageURL?.absoluteString == original }
    XCTAssertTrue(available)
    browser.shareSelectedPage()
    XCTAssertEqual(presented.map(\.absoluteString), [original])
    browser.togglePalette()
    let prior = try XCTUnwrap(browser.palette)
    prior.query = "Notes"
    let found = await waitUntil { prior.rows.contains { $0.id == .action(.sharePage) } }
    XCTAssertTrue(found)
    browser.addressText = "http://127.0.0.1:8765/slow-frame"
    XCTAssertTrue(browser.submitAddress())
    let pending = await waitUntil { browser.status.isLoading }
    XCTAssertTrue(pending)
    XCTAssertNil(browser.shareablePageURL)
    browser.shareSelectedPage()
    prior.activate(.action(.sharePage))
    browser.addressText = "https://127.0.0.1:8766/index.html"
    XCTAssertTrue(browser.submitAddress())
    let failed = await waitUntil { browser.status.error != nil }
    XCTAssertTrue(failed)
    XCTAssertNil(browser.shareablePageURL)
    browser.shareSelectedPage()
    XCTAssertEqual(presented.map(\.absoluteString), [original])
    await browser.flush()
  }
}

extension XCTestCase {
  @MainActor
  func makePageCommandBrowser() async throws -> BrowserController {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "Sight.PageCommands." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    await browser.createProfile("Page command fixture")
    let id = try XCTUnwrap(browser.profile.id)
    removeProfileAfterTest(id)
    return browser
  }
}
