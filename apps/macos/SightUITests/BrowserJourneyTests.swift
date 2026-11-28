// SPDX-License-Identifier: MPL-2.0
import AppKit
import Darwin
import XCTest

final class BrowserJourneyTests: XCTestCase {
  private let first = "http://127.0.0.1:8765/index.html"
  private let second = "http://127.0.0.1:8765/second.html"
  private let bundleID = "com.sightbrowser.Sight"

  func testKeyboardTabsAndRecoveryAfterWindowCloseForcedExitAndQuit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = XCUIApplication()
    app.launchEnvironment["SIGHT_TEST_SESSION_PATH"] = directory.path
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }

    let field = app.textFields["address"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)

    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)
    app.typeKey(.leftArrow, modifierFlags: [.command, .shift])
    assertTab("Second Fixture", at: 0, in: app)
    app.typeKey("w", modifierFlags: .command)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("t", modifierFlags: [.command, .shift])
    assertTab("Second Fixture", at: 0, in: app)
    assertAddress(second, in: app)

    let close = app.windows.firstMatch.buttons[XCUIIdentifierCloseWindow]
    XCTAssertTrue(close.exists)
    close.click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    assertAddress(second, in: app)
    assertTab("Second Fixture", at: 0, in: app)
    assertTab("First Fixture", at: 1, in: app)

    app.typeKey(.rightArrow, modifierFlags: [.command, .option])
    assertAddress(first, in: app)
    let primary = directory.appendingPathComponent("session.json")
    let saved = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard let data = try? Data(contentsOf: primary),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let session = root["session"] as? [String: Any],
          let spaces = session["spaces"] as? [[String: Any]],
          let activeID = session["selectedSpaceID"] as? String,
          let space = spaces.first(where: { $0["id"] as? String == activeID }),
          let tabs = space["tabs"] as? [[String: Any]],
          let last = tabs.last?["metadata"] as? [String: Any]
        else { return false }
        return space["selectedID"] as? String == last["id"] as? String
      }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed)
    let running = try XCTUnwrap(
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first)
    XCTAssertEqual(kill(running.processIdentifier, SIGKILL), 0)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))

    app.launch()
    assertAddress(first, in: app)
    assertTab("Second Fixture", at: 0, in: app)
    assertTab("First Fixture", at: 1, in: app)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))

    app.launch()
    assertAddress(first, in: app)
    assertTab("Second Fixture", at: 0, in: app)
    assertTab("First Fixture", at: 1, in: app)
  }

  func testKeyboardSwitchesSpacesAndPinnedHomeSurvivesRelaunch() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = XCUIApplication()
    app.launchEnvironment["SIGHT_TEST_SESSION_PATH"] = directory.path
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }

    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("p", modifierFlags: [.command, .shift])
    visit(second, in: app)
    assertTab("Second Fixture", at: 0, in: app)

    let newSpace = app.buttons["new-space"]
    XCTAssertTrue(newSpace.waitForExistence(timeout: 5))
    newSpace.click()
    let prompt = app.windows.firstMatch.sheets.firstMatch
    let nameField = prompt.textFields["Name"]
    XCTAssertTrue(nameField.waitForExistence(timeout: 5))
    nameField.click()
    nameField.typeText("Research")
    prompt.buttons["Create Space"].click()
    let research = first + "?space=research"
    visit(research, in: app)
    assertTab("First Fixture", at: 0, in: app)

    app.typeKey(.upArrow, modifierFlags: [.command, .option])
    assertAddress(second, in: app)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    assertAddress(second, in: app)
    app.typeKey("h", modifierFlags: [.command, .option])
    assertAddress(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey(.downArrow, modifierFlags: [.command, .option])
    assertAddress(research, in: app)
  }

  func testNavigationHistoryAndBlockedSchemeKeepCommittedOrigin() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = XCUIApplication()
    app.launchEnvironment["SIGHT_TEST_SESSION_PATH"] = directory.path
    app.launch()
    defer { app.terminate() }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    visit(second, in: app)
    assertTab("Second Fixture", at: 0, in: app)
    app.buttons["go-back"].click()
    assertAddress(first, in: app)
    app.buttons["go-forward"].click()
    assertAddress(second, in: app)
    visit("file:///etc/hosts", in: app)
    XCTAssertTrue(app.staticTexts["page-error"].waitForExistence(timeout: 5))
    assertCommittedOrigin("http://127.0.0.1:8765", in: app)
  }

  func testRedirectCommitsFinalAddressAndUntrustedTLSDoesNotReplaceIt() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = XCUIApplication()
    app.launchEnvironment["SIGHT_TEST_SESSION_PATH"] = directory.path
    app.launch()
    defer { app.terminate() }
    visit("http://127.0.0.1:8765/redirect", in: app)
    assertAddress(second, in: app)
    assertTab("Second Fixture", at: 0, in: app)
    visit("https://127.0.0.1:8766/index.html", in: app)
    XCTAssertTrue(app.staticTexts["page-error"].waitForExistence(timeout: 8))
    assertCommittedOrigin("http://127.0.0.1:8765", in: app)
  }

  private func visit(_ destination: String, in app: XCUIApplication) {
    let address = app.textFields["address"]
    XCTAssertTrue(address.waitForExistence(timeout: 10))
    address.click()
    address.typeKey("a", modifierFlags: .command)
    address.typeText(destination)
    address.typeKey(.return, modifierFlags: [])
  }

  private func assertTab(
    _ label: String, at index: Int, in app: XCUIApplication, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let tab = app.buttons["tab-\(index)"]
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        tab.exists && (tab.label == label || tab.value as? String == label)
      }, object: nil
    )
    let result = XCTWaiter.wait(for: [expectation], timeout: 10)
    XCTAssertEqual(
      result, .completed, "Expected \(label) at tab \(index): \(tab.debugDescription)",
      file: file, line: line
    )
  }

  private func assertCommittedOrigin(
    _ expected: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    let origin = app.staticTexts["committed-origin"]
    let accessibleOrigin = "Committed origin: \(expected)"
    XCTAssertTrue(
      origin.exists
        && (origin.label == accessibleOrigin || origin.value as? String == accessibleOrigin),
      "Expected committed origin \(expected): \(origin.debugDescription)", file: file, line: line
    )
  }

  private func assertAddress(_ expected: String, in app: XCUIApplication) {
    let field = app.textFields["address"]
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", expected), object: field
    )
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
  }
}
