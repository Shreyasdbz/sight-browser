// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import WebKit
import XCTest

@testable import Sight

final class BrowserControllerTests: XCTestCase {
  func testAppTransportSecurityExceptionIsScopedToWebViews() throws {
    let settings = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Bool])
    XCTAssertEqual(settings, ["NSAllowsArbitraryLoadsInWebContent": true])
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

    XCTAssertEqual(browser.realizedPageCount, 0)
    XCTAssertEqual(browser.addressText, "unsubmitted search terms")
    XCTAssertNil(browser.status.committedURL)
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
    let page = PageDriver { change in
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

    XCTAssertTrue(page.retryProvisionalNavigation())
    let retried = await waitUntil { failures == 2 }
    XCTAssertTrue(retried)
    XCTAssertEqual(page.committedURL, first)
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
