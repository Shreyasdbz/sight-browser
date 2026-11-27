// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import XCTest

@testable import Sight

final class BrowserControllerTests: XCTestCase {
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

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
  }
}
