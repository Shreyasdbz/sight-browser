// SPDX-License-Identifier: MPL-2.0
import AppKit
import Darwin
import XCTest

final class BrowserJourneyTests: XCTestCase {
  private let first = "http://127.0.0.1:8765/index.html"
  private let second = "http://127.0.0.1:8765/second.html"
  private let bundleID = "com.sightbrowser.Sight"

  private func application(in directory: URL) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["SIGHT_TEST_SESSION_PATH"] = directory.path
    // AppKit's saved windows span fixture directories. Sight restores each fixture from its own window roster.
    app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
    return app
  }

  func testNewWindowRestoresBothPagesAndRetiresOnlyTheClosedWindow() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    func expectWindows(_ count: Int) {
      let changed = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in app.windows.count == count }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed)
    }
    func page(_ url: String) -> XCUIElement {
      app.textFields.matching(identifier: "address").matching(NSPredicate(format: "value == %@", url)).firstMatch
    }
    visit(first, in: app)
    XCTAssertTrue(page(first).waitForExistence(timeout: 8))
    app.menuBars.menuBarItems["File"].click()
    app.menuItems["New Window"].click()
    expectWindows(2)
    app.typeKey("l", modifierFlags: .command)
    app.typeText(second)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(page(second).waitForExistence(timeout: 8))
    XCTAssertTrue(page(first).exists)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    expectWindows(2)
    XCTAssertTrue(page(first).waitForExistence(timeout: 8))
    XCTAssertTrue(page(second).waitForExistence(timeout: 8))
    let frontAddress = app.windows.firstMatch.textFields["address"]
    if frontAddress.value as? String != first { app.typeKey("`", modifierFlags: .command) }
    let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", first), object: frontAddress)
    XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed)
    app.typeKey("w", modifierFlags: [.command, .shift])
    expectWindows(1)
    XCTAssertTrue(page(second).exists)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    XCTAssertTrue(page(second).waitForExistence(timeout: 8))
    expectWindows(1)
  }

  func testPeekRestoresTheScrollAndCaretAndPromotesAPrivateLink() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    let source = "http://127.0.0.1:8765/peek.html"
    visit(source, in: app)
    let draft = app.webViews.textFields["Draft"]
    let link = app.webViews.links["Field reference"]
    let close = app.buttons["close-peek"]
    let promote = app.buttons["promote-peek"]
    XCTAssertTrue(draft.waitForExistence(timeout: 8))
    draft.click()
    app.typeText("ac")
    app.typeKey(.leftArrow, modifierFlags: [])
    let position = app.webViews.staticTexts["Scroll 650"]
    XCTAssertTrue(position.exists)
    for (index, character) in ["b", "d"].enumerated() {
      XCUIElement.perform(withKeyModifiers: .shift) { link.click() }
      XCTAssertTrue(close.waitForExistence(timeout: 6))
      XCTAssertTrue(app.webViews.staticTexts["Second fixture page"].waitForExistence(timeout: 8))
      if index == 0 { app.typeKey(.escape, modifierFlags: []) } else { close.click() }
      XCTAssertTrue(close.waitForNonExistence(timeout: 5))
      app.typeText(character)
      XCTAssertEqual(draft.value as? String, index == 0 ? "abc" : "abdc")
      XCTAssertTrue(position.exists)
      XCTAssertFalse(app.buttons["tab-1"].exists)
    }
    app.typeKey("n", modifierFlags: [.shift, .command])
    visit(source, in: app)
    XCTAssertTrue(draft.waitForExistence(timeout: 8))
    draft.click()
    app.typeKey(.tab, modifierFlags: .option)
    app.typeKey(.return, modifierFlags: .shift)
    XCTAssertTrue(app.staticTexts["Private Peek"].waitForExistence(timeout: 6))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    app.typeKey(.return, modifierFlags: .shift)
    XCTAssertTrue(close.waitForExistence(timeout: 6))
    XCTAssertTrue(app.webViews.staticTexts["Second fixture page"].waitForExistence(timeout: 8))
    promote.click()
    assertTab("Private tab: Second Fixture", at: 2, in: app)
    assertAddress(second, in: app)
  }

  func testModifiedLinksPreserveSourceSelectionAndPrivateMode() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    visit(first, in: app)
    let link = app.webViews.links["Second page"]
    XCTAssertTrue(link.waitForExistence(timeout: 8))
    XCUIElement.perform(withKeyModifiers: .command) { link.click() }
    assertTab("Second Fixture", at: 1, in: app)
    assertAddress(first, in: app)
    app.buttons["tab-1"].click()
    assertAddress(second, in: app)
    app.typeKey("n", modifierFlags: [.command, .shift])
    visit(first, in: app)
    let newWindowLink = app.webViews.links["Second page in a new window"]
    XCTAssertTrue(newWindowLink.waitForExistence(timeout: 8))
    XCUIElement.perform(withKeyModifiers: [.command, .shift]) { newWindowLink.click() }
    assertTab("Private tab: Second Fixture", at: 3, in: app)
    assertAddress(second, in: app)
    app.typeKey("w", modifierFlags: .command)
    assertAddress(first, in: app)
  }

  func testOpenWebArchiveShowsTrustedOfflineIdentityAndKeepsMarkdownCommandsScoped() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("Field survey.webarchive")
    let main: [String: Any] = [
      "WebResourceURL": "https://survey.invalid/index.html",
      "WebResourceMIMEType": "text/html",
      "WebResourceTextEncodingName": "UTF-8",
      "WebResourceData": Data("<!doctype html><h1>Archived field survey</h1>".utf8),
    ]
    let bytes = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": main], format: .binary, options: 0)
    try bytes.write(to: file)
    let app = application(in: directory.appendingPathComponent("profile"))
    app.open(file)
    defer { if app.state != .notRunning { app.terminate() } }

    let offline = app.descendants(matching: .any)["offline-archive"].firstMatch
    XCTAssertTrue(offline.waitForExistence(timeout: 8))
    let identity = app.staticTexts["committed-origin"]
    XCTAssertTrue(identity.label == "Local file · Field survey.webarchive" || identity.value as? String == "Local file · Field survey.webarchive")
    XCTAssertTrue(app.webViews.staticTexts["Archived field survey"].waitForExistence(timeout: 8))
    app.menuBars.menuBarItems["Browser"].click()
    XCTAssertFalse(app.menuItems["Next Document Heading"].exists)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  func testWebArchiveAndPDFOfferPrivateFilenamesOnlyAfterAPageLoads() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    XCTAssertTrue(app.textFields["address"].waitForExistence(timeout: 8))
    app.menuBars.menuBarItems["File"].click()
    XCTAssertFalse(app.menuItems["Save Page As…"].isEnabled)
    XCTAssertFalse(app.menuItems["Export as PDF…"].isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("n", modifierFlags: [.command, .shift])
    visit(first, in: app)
    assertTab("Private tab: First Fixture", at: 1, in: app)
    XCTAssertTrue(app.buttons["reload"].waitForExistence(timeout: 5))
    app.typeKey("s", modifierFlags: .command)
    let sheet = app.sheets.firstMatch
    let filename = sheet.textFields.matching(NSPredicate(format: "value IN %@", ["Private Page", "Private Page.webarchive"])).firstMatch
    XCTAssertTrue(filename.waitForExistence(timeout: 8))
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    app.menuBars.menuBarItems["File"].click()
    app.menuItems["Export as PDF…"].click()
    let pdfName = sheet.textFields.matching(NSPredicate(format: "value IN %@", ["Private Page", "Private Page.pdf"])).firstMatch
    XCTAssertTrue(pdfName.waitForExistence(timeout: 8))
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    assertTab("Private tab: First Fixture", at: 1, in: app)
  }

  func testOpenMarkdownFromFileMenuAndNavigateItsHeadings() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let document = directory.appendingPathComponent("Field Notes.md")
    try "# Field notebook\n\nFirst entry.\n\n## Closing notes\n\nLast entry."
      .write(to: document, atomically: true, encoding: .utf8)
    let app = application(in: directory.appendingPathComponent("profile"))
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    app.menuBars.menuBarItems["File"].click()
    app.menuItems["Open File…"].click()
    app.typeKey("g", modifierFlags: [.command, .shift])
    app.typeText(document.path)
    app.typeKey(.return, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])

    let identity = app.staticTexts["committed-origin"]
    let trustedName = NSPredicate(format: "label == %@ OR value == %@", "Local file · Field Notes.md", "Local file · Field Notes.md")
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: trustedName, object: identity)], timeout: 8), .completed)
    XCTAssertTrue(app.webViews.staticTexts["Field notebook"].waitForExistence(timeout: 8))
    app.typeKey(.downArrow, modifierFlags: [.command, .control])
    app.typeKey("f", modifierFlags: .command)
    XCTAssertTrue(app.textFields["find-in-page"].waitForExistence(timeout: 3))
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("o", modifierFlags: .command)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(identity.exists)
  }

  func testTabCommandsFollowFocusBetweenBrowserAndSettings() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    XCTAssertTrue(app.buttons["tab-0"].waitForExistence(timeout: 8))

    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["Sight Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 5))
    app.typeKey("t", modifierFlags: .command)
    app.typeKey("n", modifierFlags: [.command, .shift])
    app.typeKey("l", modifierFlags: .command)
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["tab-0"].exists)
    XCTAssertFalse(app.buttons["tab-1"].exists)

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(app.buttons["tab-1"].waitForExistence(timeout: 5))
    app.typeKey("l", modifierFlags: .command)
    app.typeText("window-command-fixture")
    XCTAssertEqual(app.textFields["address"].value as? String, "window-command-fixture")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(app.buttons["tab-1"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["tab-0"].exists)
  }

  func testTrackingProtectionSettingsKeepTheSiteChoiceAndCloseWithoutClosingItsTab() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)

    app.menuBars.menuBarItems["Browser"].click()
    app.menuItems["Tracking Protection Settings…"].click()
    let settings = app.windows["Sight Settings"]
    let global = settings.descendants(matching: .any)["tracker-protection"].firstMatch
    let site = settings.descendants(matching: .any)["tracker-site-exception"].firstMatch
    XCTAssertTrue(site.waitForExistence(timeout: 8))
    XCTAssertEqual(String(describing: global.value ?? ""), "1")
    XCTAssertEqual(site.label, "Allow trackers on 127.0.0.1")
    XCTAssertEqual(String(describing: site.value ?? ""), "0")
    site.click()
    XCTAssertEqual(String(describing: site.value ?? ""), "1")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(site.waitForExistence(timeout: 5))
    XCTAssertEqual(String(describing: site.value ?? ""), "1")
    site.click()
    XCTAssertEqual(String(describing: site.value ?? ""), "0")

    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
    app.typeKey("n", modifierFlags: [.command, .shift])
    visit(first, in: app)
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(settings.staticTexts["tracker-private-site-scope"].waitForExistence(timeout: 5))
    XCTAssertFalse(site.exists)
    XCTAssertEqual(String(describing: global.value ?? ""), "1")
    global.click()
    XCTAssertEqual(String(describing: global.value ?? ""), "0")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
    app.typeKey("w", modifierFlags: .command)
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(site.waitForExistence(timeout: 5))
    XCTAssertEqual(String(describing: global.value ?? ""), "1")
  }

  func testDragTabsIntoSplitAndMoveTheFocusedPaneWithoutClosingTabs() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let space = UUID(), ids = (0..<4).map { _ in UUID() }
    let archive = """
      {"version":3,"session":{"selectedSpaceID":"\(space)","closed":[],"spaces":[
        {"id":"\(space)","name":"Personal","selectedID":"\(ids[0])","groups":[],"tabs":[
          {"metadata":{"id":"\(ids[0])","title":"First Fixture","url":"\(first)"}},
          {"metadata":{"id":"\(ids[1])","title":"Second Fixture","url":"\(second)"}},
          {"metadata":{"id":"\(ids[2])","title":"Article","url":"http://127.0.0.1:8765/article.html"}},
          {"metadata":{"id":"\(ids[3])","title":"Print","url":"http://127.0.0.1:8765/print.html"}}
        ]}]}}
      """
    try Data(archive.utf8).write(to: directory.appendingPathComponent("session.json"))
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    func drag(_ tab: Int, to target: XCUIElement, at x: CGFloat) {
      XCTAssertTrue(target.waitForExistence(timeout: 8))
      app.buttons["tab-\(tab)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .click(forDuration: 0.4, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)))
    }
    drag(1, to: app.webViews.firstMatch, at: 0.8)
    drag(2, to: app.buttons["focus-right-pane"], at: 0.2)
    drag(3, to: app.buttons["focus-pane-3"], at: 0.8)
    XCTAssertTrue(app.descendants(matching: .splitter)["split-divider-3"].waitForExistence(timeout: 8))
    drag(3, to: app.buttons["focus-pane-1"], at: 0.2)
    app.buttons["focus-pane-1"].click()
    assertAddress("http://127.0.0.1:8765/print.html", in: app)
    app.typeKey(.rightArrow, modifierFlags: [.control, .command, .shift])
    app.typeKey(.leftArrow, modifierFlags: [.control, .command])
    assertAddress(first, in: app)
    app.menuBars.menuBarItems["Browser"].click()
    app.menuItems["Remove Pane from Split"].click()
    XCTAssertTrue(app.buttons["tab-0"].exists)
    XCTAssertTrue(app.buttons["tab-3"].exists)
  }

  func testSplitRoutesTheFirstPageClickAndKeyboardNavigationToTheFocusedTab() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)
    app.buttons["tab-0"].rightClick()
    app.menuItems["Split With Selected Tab"].click()
    let divider = app.descendants(matching: .splitter)["split-divider"]
    XCTAssertTrue(divider.waitForExistence(timeout: 5))
    assertAddress(second, in: app)
    app.typeKey("1", modifierFlags: .command)
    assertAddress(first, in: app)
    app.typeKey("8", modifierFlags: .command)
    assertAddress(first, in: app)
    app.typeKey("9", modifierFlags: .command)
    assertAddress(second, in: app)
    XCTAssertTrue(divider.exists)
    let link = app.webViews.links["Second page"]
    XCTAssertTrue(link.waitForExistence(timeout: 8))
    link.click()
    assertTab("Second Fixture", at: 0, in: app)
    app.buttons["go-back"].click()
    assertAddress(first, in: app)
    assertTab("First Fixture", at: 0, in: app)

    app.buttons["tab-1"].click()
    app.typeKey("l", modifierFlags: .command)
    assertAddress(second, in: app)
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(.rightArrow, modifierFlags: [.control, .command])
    assertAddress(first, in: app)
    app.typeKey(.leftArrow, modifierFlags: [.control, .command])
    assertAddress(second, in: app)
    app.typeKey("f", modifierFlags: .command)
    let find = app.textFields["find-in-page"]
    find.typeText("SECOND FIXTURE PAGE")
    let found = app.staticTexts["find-result"]
    func expectFeedback(_ message: String) {
      let feedback = NSPredicate(format: "label == %@ OR value == %@", message, message)
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: feedback, object: found)], timeout: 8), .completed)
    }
    expectFeedback("Match found")
    let matchCase = app.checkBoxes["find-match-case"]
    matchCase.click()
    expectFeedback("No matches")
    app.typeKey("c", modifierFlags: [.option, .command])
    expectFeedback("Match found")
    app.typeKey("f", modifierFlags: .command)
    find.typeKey("a", modifierFlags: .command)
    find.typeText("missing")
    expectFeedback("No matches")
    find.typeKey(.escape, modifierFlags: [])
    app.menuBars.menuBarItems["Browser"].click()
    app.menuItems["Separate Split Tabs"].click()
    XCTAssertTrue(divider.waitForNonExistence(timeout: 5))
    assertTab("First Fixture", at: 0, in: app)
    assertTab("Second Fixture", at: 1, in: app)
  }

  func testFloatingVideoReturnsToItsSourceAndClosesWithTheTab() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    let source = "http://127.0.0.1:8765/floating-video.html"
    visit(source, in: app)
    assertTab("Floating Video Fixture", at: 0, in: app)
    let play = app.webViews.buttons["Play fixture video"]
    XCTAssertTrue(play.waitForExistence(timeout: 10))
    play.click()
    func float() {
      app.menuBars.menuBarItems["Browser"].click()
      app.menuItems["Float Video"].click()
    }
    float()
    let panel = app.descendants(matching: .any)["floating-video"].firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 10))
    let returnToTab = panel.buttons["return-to-video-tab"]
    XCTAssertTrue(returnToTab.exists)
    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)
    XCTAssertTrue(panel.exists)
    returnToTab.click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    assertAddress(source, in: app)
    XCTAssertTrue(play.waitForExistence(timeout: 8))

    float()
    XCTAssertTrue(panel.waitForExistence(timeout: 8))
    panel.buttons["close-floating-video"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    assertAddress(source, in: app)
    float()
    XCTAssertTrue(panel.waitForExistence(timeout: 8))
    app.buttons["close-tab"].click()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 8))
    assertAddress(second, in: app)
  }

  func testFileMenuOffersShareAlongsidePrintOnlyForARegularPage() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    let file = app.menuBars.menuBarItems["File"]
    file.click()
    let share = app.menuItems["Share Page…"]
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    XCTAssertTrue(share.isEnabled)
    XCTAssertTrue(app.menuItems["Print…"].isEnabled)
    app.typeKey(.escape, modifierFlags: [])

    app.typeKey("n", modifierFlags: [.command, .shift])
    visit(second, in: app)
    assertTab("Private tab: Second Fixture", at: 1, in: app)
    file.click()
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    XCTAssertFalse(share.isEnabled)
    XCTAssertTrue(app.menuItems["Print…"].isEnabled)
    app.typeKey(.escape, modifierFlags: [])
  }

  func testBackgroundRowMenuReleasesOnlyAfterConfirmation() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    let row = app.buttons["tab-0"]
    let action = app.menuItems["Put Tab to Sleep…"]
    let sheet = app.sheets.firstMatch
    for button in ["Cancel", "Put Tab to Sleep"] {
      row.rightClick()
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      XCTAssertTrue(action.isEnabled)
      action.click()
      XCTAssertTrue(sheet.buttons["Put Tab to Sleep"].waitForExistence(timeout: 5))
      sheet.buttons[button].click()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
      assertAddress(second, in: app)
    }
    row.rightClick()
    XCTAssertTrue(action.waitForExistence(timeout: 5))
    XCTAssertFalse(action.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
    row.click()
    assertAddress(first, in: app)
  }

  func testMemoryReviewReleasesOnlyChosenTabAndReopensItsPage() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)
    app.menuBars.menuBarItems["Browser"].click()
    app.menuItems["Manage Tab Memory…"].click()
    let sheet = app.sheets.firstMatch
    let eligible = sheet.checkBoxes["Release First Fixture in Personal"]
    XCTAssertTrue(eligible.waitForExistence(timeout: 10))
    XCTAssertFalse(sheet.checkBoxes["Release Second Fixture in Personal"].exists)
    let review = sheet.buttons["Review Selection…"]
    XCTAssertFalse(review.isEnabled)
    eligible.click()
    review.click()
    let release = sheet.buttons["Release Selected Tabs"]
    XCTAssertTrue(release.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(eligible.waitForExistence(timeout: 5))
    review.click()
    release.click()
    XCTAssertTrue(sheet.staticTexts["memory-feedback"].waitForExistence(timeout: 10))
    XCTAssertFalse(eligible.exists)
    XCTAssertFalse(review.isEnabled)
    sheet.buttons["Done"].click()

    assertAddress(second, in: app)
    app.buttons["tab-0"].click()
    assertAddress(first, in: app)
    XCTAssertTrue(app.webViews.links["Second page"].waitForExistence(timeout: 8))
  }

  func testWebsiteDataPreviewsClearsInNamedProfileAndDisablesInPrivate() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    let profiles = app.descendants(matching: .any)["profile-switcher"].firstMatch
    XCTAssertTrue(profiles.waitForExistence(timeout: 10))
    profiles.click()
    app.menuItems["New Profile…"].click()
    let prompt = app.sheets.firstMatch
    prompt.textFields["Name"].typeText("Storage fixture")
    prompt.buttons["Create Profile"].click()
    let namedProfile = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@ OR title == %@", "Profiles: Storage fixture", "Storage fixture"), object: profiles)
    XCTAssertEqual(XCTWaiter.wait(for: [namedProfile], timeout: 8), .completed)
    visit("http://127.0.0.1:8765/download-auth", in: app)
    assertTab("Download Fixture", at: 0, in: app)

    let browser = app.menuBars.menuBarItems["Browser"]
    let manage = app.menuItems["Manage Website Data…"]
    browser.click()
    manage.click()
    let sheet = app.sheets.firstMatch
    let cookie = sheet.checkBoxes["Cookies for 127.0.0.1"]
    XCTAssertTrue(cookie.waitForExistence(timeout: 10))
    let review = sheet.buttons["Review Selection…"]
    XCTAssertFalse(review.isEnabled)
    cookie.click()
    review.click()
    let clear = sheet.buttons["Clear Selected Data"]
    XCTAssertTrue(clear.waitForExistence(timeout: 5))
    sheet.buttons["Cancel"].click()
    XCTAssertTrue(cookie.exists)
    XCTAssertTrue(review.isEnabled)
    review.click()
    clear.click()
    XCTAssertTrue(cookie.waitForNonExistence(timeout: 10))
    XCTAssertTrue(sheet.staticTexts["disk-feedback"].waitForExistence(timeout: 10))
    XCTAssertFalse(review.isEnabled)

    sheet.buttons["Done"].click()
    app.typeKey("n", modifierFlags: [.command, .shift])
    XCTAssertTrue(app.descendants(matching: .any)["private-browsing"].firstMatch.waitForExistence(timeout: 5))
    browser.click()
    XCTAssertFalse(manage.isEnabled)
    app.typeKey(.escape, modifierFlags: [])
  }

  func testPaletteSearchSwitchesTabsAndLeavesAddressEditingOnCommandL() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("t", modifierFlags: .command)
    visit(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)
    app.typeKey("k", modifierFlags: .command)
    let query = app.textFields["palette-query"]
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    app.typeText("First Fixture")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    assertAddress(first, in: app)
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    app.typeText("Add to Reading List")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    app.menuBars.menuBarItems["Library"].click()
    app.menuItems["Reading List"].click()
    let savedPage = app.sheets.buttons.matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "First Fixture", first)).firstMatch
    XCTAssertTrue(savedPage.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    app.typeKey("l", modifierFlags: .command)
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    assertAddress(first, in: app)
  }

  func testPaletteCopiesCalculationWithoutLeavingThePage() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let board = NSPasteboard(name: .init("SightTests-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    let app = application(in: directory)
    app.launchEnvironment["SIGHT_TEST_PASTEBOARD"] = board.name.rawValue
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    let matchingPage = "http://127.0.0.1:8765/palette-calculation.html"
    app.typeKey("t", modifierFlags: .command)
    visit(matchingPage, in: app)
    assertTab("2+3*4", at: 1, in: app)
    app.typeKey("1", modifierFlags: .command)
    assertAddress(first, in: app)

    let query = app.textFields["palette-query"]
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.typeText("2+3*4")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    XCTAssertEqual(board.string(forType: .string), "14")
    assertAddress(first, in: app)

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.typeText("=1/0")
    XCTAssertTrue(app.staticTexts["Enter a valid calculation"].waitForExistence(timeout: 5))
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(query.exists)
    XCTAssertEqual(board.string(forType: .string), "14")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    assertAddress(first, in: app)

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.typeText("2+3*4")
    let results = app.buttons.matching(identifier: "palette-result")
    XCTAssertTrue(results.element(boundBy: 2).waitForExistence(timeout: 5))
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    assertAddress(matchingPage, in: app)
  }

  func testFocusedPageReceivesCommandKOnlyWhenItsOriginIsExcluded() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    let origin = "http://127.0.0.1:8765"
    let path = "/palette-shortcut.html"
    let query = app.textFields["palette-query"]
    func pressInPage() {
      let button = app.webViews.buttons["Focus page"]
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.click()
      app.typeKey("k", modifierFlags: .command)
    }
    visit(origin + path, in: app)
    pressInPage()
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows.containing(.any, identifier: "palette-site-exception").firstMatch
    let toggle = settings.descendants(matching: .any)["palette-site-exception"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    let expectedLabel = "Let " + origin + " use ⌘K"
    XCTAssertTrue(toggle.label == expectedLabel || toggle.title == expectedLabel || settings.staticTexts[expectedLabel].exists)
    toggle.click()
    settings.buttons[XCUIIdentifierCloseWindow].click()
    pressInPage()
    assertTab("Page shortcut 1", at: 0, in: app)
    XCTAssertFalse(query.exists)
    visit("http://localhost:8765" + path, in: app)
    pressInPage()
    XCTAssertTrue(query.waitForExistence(timeout: 5))
  }

  func testLayoutSwitchesKeepTheTabAndFullVerticalAddressIsExplicit() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    func chooseLayout(_ name: String) {
      app.menuBars.menuBarItems["View"].click()
      app.menuItems["Browser Layout"].hover()
      app.menuItems[name].click()
    }
    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("d", modifierFlags: .command)
    let bookmark = app.buttons["bookmark-link"].firstMatch
    XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
    app.typeKey("d", modifierFlags: [.command, .shift])
    XCTAssertTrue(bookmark.waitForNonExistence(timeout: 5))
    app.typeKey("d", modifierFlags: [.command, .shift])
    chooseLayout("Horizontal")
    XCTAssertTrue(app.buttons["open-workspace"].waitForExistence(timeout: 5))
    XCTAssertTrue(bookmark.exists)
    assertTab("First Fixture", at: 0, in: app)
    chooseLayout("Full Vertical")
    let compact = app.buttons["compact-address"]
    XCTAssertTrue(compact.waitForExistence(timeout: 5))
    XCTAssertFalse(app.textFields["address"].exists)
    app.typeKey("l", modifierFlags: .command)
    let address = app.textFields["address"]
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    address.typeKey("a", modifierFlags: .command)
    address.typeText(second)
    address.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(address.waitForNonExistence(timeout: 5))
    assertTab("First Fixture", at: 0, in: app)
    compact.click()
    assertAddress(first, in: app)
    app.buttons["close-address-overlay"].click()
    app.typeKey("b", modifierFlags: .command)
    let reveal = app.buttons["reveal-rail"]
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    XCTAssertFalse(compact.exists)
    app.typeKey("b", modifierFlags: [.option, .command])
    XCTAssertTrue(app.buttons["hide-rail"].waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    app.typeKey("l", modifierFlags: .command)
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    address.typeKey(.escape, modifierFlags: [])
    app.typeKey("b", modifierFlags: .command)
    XCTAssertTrue(compact.waitForExistence(timeout: 5))
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    XCTAssertTrue(compact.waitForExistence(timeout: 8))
    assertTab("First Fixture", at: 0, in: app)
  }

  func testClosingFindResumesTypingInTheDraft() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    visit("http://127.0.0.1:8765/vertical-page-controls.html", in: app)
    let draft = app.webViews.textFields["Page draft"]
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    draft.click()
    app.typeText("ac")
    app.typeKey(.leftArrow, modifierFlags: [])
    let find = app.textFields["find-in-page"]
    for (key, expected) in [("b", "abc"), ("x", "abxc")] {
      app.typeKey("f", modifierFlags: .command)
      XCTAssertTrue(find.waitForExistence(timeout: 5))
      find.typeText("Top edge fixture")
      let matched = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "label == %@ OR value == %@", "Match found", "Match found"),
        object: app.staticTexts["find-result"])
      XCTAssertEqual(XCTWaiter.wait(for: [matched], timeout: 8), .completed)
      if key == "b" {
        app.typeKey(.escape, modifierFlags: [])
      } else {
        app.buttons["close-find"].click()
      }
      app.typeKey(key, modifierFlags: [])
      XCTAssertEqual(draft.value as? String, expected)
    }
  }

  func testFullVerticalPageControlsStayClickableAndFocusedAcrossLayouts() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    func chooseLayout(_ name: String) {
      app.menuBars.menuBarItems["View"].click()
      app.menuItems["Browser Layout"].hover()
      app.menuItems[name].click()
    }
    visit("http://127.0.0.1:8765/vertical-page-controls.html", in: app)
    chooseLayout("Full Vertical")
    let control = app.webViews.buttons["Top edge control"]
    XCTAssertTrue(control.waitForExistence(timeout: 8))
    let topInset = control.frame.minY - app.windows.firstMatch.frame.minY
    XCTAssertGreaterThanOrEqual(topInset, 5)
    XCTAssertLessThan(topInset, 24)
    control.click()
    XCTAssertTrue(app.webViews.buttons["Top control activated"].waitForExistence(timeout: 5))
    let field = app.webViews.textFields["Page draft"]
    field.click()
    field.typeText("a")
    chooseLayout("Horizontal")
    app.typeText("b")
    XCTAssertEqual(field.value as? String, "ab")
    chooseLayout("Vertical Tabs")
    app.typeText("c")
    XCTAssertEqual(field.value as? String, "abc")
    chooseLayout("Full Vertical")
    app.typeText("d")
    XCTAssertEqual(field.value as? String, "abcd")
  }

  func testZenWindowControlsLeaveThePageButtonClickable() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    let origin = "http://127.0.0.1:8765"
    visit("\(origin)/vertical-page-controls.html", in: app)
    app.menuBars.menuBarItems["View"].click()
    app.menuItems["Browser Layout"].hover()
    app.menuItems["Full Vertical"].click()
    app.typeKey("b", modifierFlags: .command)
    let reveal = app.buttons["reveal-rail"]
    guard reveal.waitForExistence(timeout: 5) else {
      return XCTFail("Expected the hidden Zen rail")
    }

    let control = app.webViews.buttons["Top edge control"]
    guard control.waitForExistence(timeout: 8) else {
      return XCTFail("Expected the fixture button")
    }
    let frame = control.frame
    XCTAssertGreaterThanOrEqual(frame.minY - app.windows.firstMatch.frame.minY, 30)
    control.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.15)).click()
    let activated = app.webViews.buttons["Top control activated"]
    XCTAssertTrue(activated.waitForExistence(timeout: 5))

    let field = app.webViews.textFields["Page draft"]
    field.click()
    field.typeText("a")
    app.typeKey("b", modifierFlags: [.option, .command])
    XCTAssertTrue(app.buttons["hide-rail"].waitForExistence(timeout: 5))
    assertCommittedOrigin(origin, in: app)
    XCTAssertEqual(activated.frame.minX, frame.minX, accuracy: 1)
    XCTAssertEqual(activated.frame.minY, frame.minY, accuracy: 1)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    app.typeText("b")
    XCTAssertEqual(field.value as? String, "ab")
    app.typeKey("b", modifierFlags: .command)
    XCTAssertTrue(app.buttons["compact-address"].waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "ab")
  }

  func testReaderShortcutReturnsToTheSourceAndKeepsItsAddress() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    let article = "http://127.0.0.1:8765/article.html"
    visit(article, in: app)
    assertTab("Field report | Journal", at: 0, in: app)
    let original = app.webViews.links["Journal navigation"]
    XCTAssertTrue(original.waitForExistence(timeout: 8))
    app.typeKey("r", modifierFlags: [.command, .shift])
    XCTAssertTrue(original.waitForNonExistence(timeout: 8))
    XCTAssertTrue(app.webViews.links["second field report"].exists)
    assertAddress(article, in: app)
    app.buttons["toggle-reader"].click()
    XCTAssertTrue(original.waitForExistence(timeout: 8))
    assertAddress(article, in: app)
  }

  func testClipboardCommandsUseCommittedPageAndExplicitNavigation() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let board = NSPasteboard(name: .init("SightTests-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    let app = application(in: directory)
    app.launchEnvironment["SIGHT_TEST_PASTEBOARD"] = board.name.rawValue
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }

    let committed = first + "?utm_source=test&keep=a%2Fb#part"
    visit(committed, in: app)
    assertTab("First Fixture", at: 0, in: app)
    let field = app.textFields["address"]
    field.click()
    field.typeKey("a", modifierFlags: .command)
    field.typeText("unsubmitted draft")
    app.typeKey("c", modifierFlags: [.command, .shift])
    XCTAssertEqual(board.string(forType: .string), committed)
    XCTAssertEqual(board.string(forType: .URL), committed)
    assertAddress("unsubmitted draft", in: app)
    app.menuBars.menuBarItems["Browser"].click()
    app.menuItems["Copy Clean Link"].click()
    XCTAssertEqual(board.string(forType: .string), first + "?keep=a%2Fb#part")

    board.clearContents()
    board.setString("file:///rejected", forType: .string)
    app.typeKey(.return, modifierFlags: [.command, .option])
    XCTAssertTrue(app.staticTexts["page-error"].waitForExistence(timeout: 5))
    app.typeKey("c", modifierFlags: [.command, .shift])
    XCTAssertEqual(board.string(forType: .string), committed)

    board.clearContents()
    let item = NSPasteboardItem()
    item.setString(" ", forType: .string)
    item.setString(second, forType: .URL)
    board.writeObjects([item])
    app.typeKey(.return, modifierFlags: [.command, .option])
    assertTab("Second Fixture", at: 0, in: app)
    assertAddress(second, in: app)
    app.typeKey("c", modifierFlags: [.command, .shift])
    XCTAssertEqual(board.string(forType: .string), second)
  }

  func testChoosingASearchEngineUpdatesTheAddressAndPaletteBeforeSubmitting() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    app.typeKey(",", modifierFlags: .command)
    let settings = app.windows["Sight Settings"]
    let picker = settings.descendants(matching: .any)["search-engine"].firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 6))
    picker.click()
    app.menuItems["Google"].click()
    settings.buttons[XCUIIdentifierCloseWindow].click()
    app.typeKey("l", modifierFlags: .command)
    app.typeText("field notebook")
    let action = app.buttons["address-search-action"]
    XCTAssertTrue(action.waitForExistence(timeout: 5))
    XCTAssertTrue(action.label.contains("Google") || action.title.contains("Google"))
    XCTAssertFalse(app.webViews.firstMatch.exists)
    app.typeKey(.escape, modifierFlags: [])
    app.typeKey("k", modifierFlags: .command)
    let query = app.textFields["palette-query"]
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.typeText("field notebook")
    let row = app.buttons.matching(identifier: "palette-result").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    let provider = NSPredicate { _, _ in
      row.label.contains("Search with Google") || row.title.contains("Search with Google")
        || row.staticTexts["Search with Google"].exists
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: provider, object: row)], timeout: 5), .completed)
    XCTAssertFalse(app.webViews.firstMatch.exists)
  }

  func testAddressSuggestionsSwitchToAnOpenTabAndIdentifySavedBookmarksInBothLayouts() throws {
    for layout in ["mixed", "vertical"] {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let seed = """
        {"version":1,"library":{"history":[],"bookmarks":[{"url":"\(second)","title":"Atlas bookmark"}]}}
        """
      try Data(seed.utf8).write(to: directory.appendingPathComponent("library.json"))
      let app = application(in: directory)
      app.launchArguments += ["-browser-layout", layout]
      app.launch()
      defer { if app.state != .notRunning { app.terminate() } }
      let row = app.buttons.matching(identifier: "address-suggestion").firstMatch
      app.typeKey("l", modifierFlags: .command)
      app.typeText("Atlas book")
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertTrue((row.label + row.title).contains("Bookmark"))
      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(row.waitForNonExistence(timeout: 5))
      app.typeKey("l", modifierFlags: .command)
      app.typeKey("a", modifierFlags: .command)
      app.typeText(first)
      app.typeKey(.return, modifierFlags: [])
      assertTab("First Fixture", at: 0, in: app)
      app.typeKey("t", modifierFlags: .command)
      app.typeKey("l", modifierFlags: .command)
      app.typeText("First fixt")
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertTrue((row.label + row.title).contains("Switch to tab"))
      app.typeKey(.downArrow, modifierFlags: [])
      app.typeKey(.return, modifierFlags: [])
      XCTAssertTrue(row.waitForNonExistence(timeout: 5))
      XCTAssertTrue(app.webViews.staticTexts["First fixture page"].waitForExistence(timeout: 5))
      app.typeKey("w", modifierFlags: .command)
      XCTAssertTrue(app.webViews.staticTexts["First fixture page"].waitForNonExistence(timeout: 5))
      XCTAssertTrue(app.buttons["tab-0"].exists)
      XCTAssertFalse(app.buttons["tab-1"].exists)
      app.terminate()
    }
  }

  func testAddressCompletionWaitsForCommitAndStaysOutOfPrivateTabs() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let token = UUID().uuidString
    let url = "http://127.0.0.1:8765/address-candidate?\(token)"
    let counter = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/address-visited?\(token)"))
    let seed = """
      {"version":1,"library":{"history":[{"url":"\(url)","title":"Local candidate"}],"bookmarks":[]}}
      """
    try Data(seed.utf8).write(to: directory.appendingPathComponent("library.json"))
    let app = application(in: directory)
    app.launch()
    app.activate()
    defer { if app.state != .notRunning { app.terminate() } }
    let field = app.textFields["address"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.click()
    field.typeText("127.0.0.1:8765/address-ca")
    let suggestion = app.buttons["address-suggestion"].firstMatch
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    field.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5))
    field.typeText("n")
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    field.typeKey(.downArrow, modifierFlags: [])
    XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "no")
    field.typeKey(.return, modifierFlags: [])
    assertAddress(url, in: app)
    assertTab("Address candidate", at: 0, in: app)
    XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "yes")
    app.typeKey("t", modifierFlags: .command)
    field.click()
    field.typeText("Address cand")
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    suggestion.click()
    assertAddress(url, in: app)
    app.typeKey("n", modifierFlags: [.command, .shift])
    let privateBadge = app.descendants(matching: .any)["private-browsing"]
    XCTAssertTrue(privateBadge.waitForExistence(timeout: 5))
    field.click()
    field.typeText("Address cand")
    XCTAssertFalse(suggestion.exists)

    app.descendants(matching: .any)["profile-switcher"].firstMatch.click()
    app.menuItems["New Profile…"].click()
    let prompt = app.sheets.firstMatch
    prompt.textFields["Name"].typeText("Other")
    prompt.buttons["Create Profile"].click()
    let other = app.descendants(matching: .any)["profile-switcher"].firstMatch
    XCTAssertTrue(privateBadge.waitForNonExistence(timeout: 8))
    other.click()
    XCTAssertTrue(app.menuItems["Other"].exists)
    app.typeKey(.escape, modifierFlags: [])
    field.click()
    field.typeText("Address cand")
    XCTAssertFalse(suggestion.exists)
  }

  func testSidebarResizesWithPointerAndKeyboardAndRestores() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }

    let handle = app.descendants(matching: .splitter)["sidebar-width"]
    XCTAssertTrue(handle.waitForExistence(timeout: 5))
    XCTAssertEqual(handle.label, "Sidebar width")
    func drag(_ offset: CGFloat) {
      let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.click(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: offset, dy: 0)))
    }
    let initial = handle.frame.midX
    drag(-65)
    XCTAssertEqual(handle.frame.midX, initial - 32, accuracy: 1)
    for id in ["new-space", "new-pinned-group", "new-tab"] {
      XCTAssertTrue(app.buttons[id].isHittable)
    }
    handle.click()
    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertEqual(handle.frame.midX, initial - 16, accuracy: 1)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    XCTAssertTrue(handle.waitForExistence(timeout: 5))
    XCTAssertEqual(handle.frame.midX, initial - 16, accuracy: 1)
    handle.doubleClick()
    XCTAssertEqual(handle.frame.midX, initial, accuracy: 1)
  }

  func testDropReordersTabsAndSiblingGroupsAndPreservesSelection() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let space = UUID(), parent = UUID(), one = UUID(), two = UUID()
    let pin = UUID(), alpha = UUID(), beta = UUID()
    let archive = """
      {"version":2,"session":{"selectedSpaceID":"\(space)","closed":[],"spaces":[
        {"id":"\(space)","name":"Personal","selectedID":"\(pin)","groups":[
          {"id":"\(parent)","name":"Projects"},
          {"id":"\(one)","name":"Reading","parentID":"\(parent)"},
          {"id":"\(two)","name":"Writing","parentID":"\(parent)"}
        ],"tabs":[
          {"metadata":{"id":"\(pin)","url":"\(first)"},"home":"\(first)","groupID":"\(one)"},
          {"metadata":{"id":"\(alpha)","title":"Alpha"}},
          {"metadata":{"id":"\(beta)","title":"Beta"}}
        ]}]}}
      """
    try Data(archive.utf8).write(to: directory.appendingPathComponent("session.json"))
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }
    assertAddress(first, in: app)
    func drag(_ from: XCUIElement, _ to: XCUIElement) {
      let middle = CGVector(dx: 0.5, dy: 0.5)
      from.coordinate(withNormalizedOffset: middle)
        .click(forDuration: 0.4, thenDragTo: to.coordinate(withNormalizedOffset: middle))
    }
    let a = app.buttons["tab-1"], b = app.buttons["tab-2"]
    drag(a, app.buttons["tab-0"])
    assertTab("Alpha", at: 1, in: app)
    drag(b, a)
    assertTab("Beta", at: 1, in: app)
    let reading = app.descendants(matching: .any)["pinned-group-\(one)"].firstMatch
    let writing = app.descendants(matching: .any)["pinned-group-\(two)"].firstMatch
    XCTAssertLessThan(reading.frame.midY, writing.frame.midY)
    drag(writing, reading)
    let reordered = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in writing.frame.midY < reading.frame.midY }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 5), .completed)
    assertAddress(first, in: app)
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    assertAddress(first, in: app)
    assertTab("Beta", at: 1, in: app)
    XCTAssertLessThan(writing.frame.midY, reading.frame.midY)
  }

  func testPrintCommandOpensAndCancelsTheSystemSheetForTheSelectedPage() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }

    let url = "http://127.0.0.1:8765/print.html"
    for isPrivate in [false, true] {
      if isPrivate { app.typeKey("n", modifierFlags: [.command, .shift]) }
      visit(url, in: app)
      assertTab(isPrivate ? "Private tab: Print fixture" : "Print fixture", at: isPrivate ? 1 : 0, in: app)
      app.typeKey("p", modifierFlags: .command)
      let sheet = app.sheets.firstMatch
      XCTAssertTrue(sheet.buttons["Cancel"].waitForExistence(timeout: 10))
      sheet.buttons["Cancel"].click()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
      assertAddress(url, in: app)
    }
  }

  func testPrivateTabIsLabeledAndDoesNotRestore() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
    app.launch()
    defer { if app.state != .notRunning { app.terminate() } }

    visit(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey("n", modifierFlags: [.command, .shift])
    let indicator = app.descendants(matching: .any)["private-browsing"]
    XCTAssertTrue(indicator.waitForExistence(timeout: 5))
    visit(second, in: app)
    assertTab("Private tab: Second Fixture", at: 1, in: app)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    app.launch()
    assertAddress(first, in: app)
    XCTAssertFalse(app.buttons["tab-1"].exists)
    XCTAssertFalse(indicator.exists)
  }

  func testKeyboardTabsAndRecoveryAfterWindowCloseForcedExitAndQuit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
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
    let app = application(in: directory)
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
    app.typeKey("h", modifierFlags: [.command, .shift])
    assertAddress(first, in: app)
    assertTab("First Fixture", at: 0, in: app)
    app.typeKey(.downArrow, modifierFlags: [.command, .option])
    assertAddress(research, in: app)
  }

  func testFullVerticalScrollsKeyboardSelectionIntoView() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let space = UUID().uuidString
    let firstID = UUID().uuidString
    let tabs = (0..<48).map { index in
      ["metadata": ["id": index == 0 ? firstID : UUID().uuidString, "url": index == 47 ? second : first]]
    }
    let archive: [String: Any] = ["version": 2, "session": [
      "selectedSpaceID": space, "closed": [], "spaces": [[
        "id": space, "name": "Research", "selectedID": firstID,
        "groups": [], "tabs": tabs
      ]]
    ]]
    try JSONSerialization.data(withJSONObject: archive)
      .write(to: directory.appendingPathComponent("session.json"))

    let app = application(in: directory)
    app.launchArguments += ["-browser-layout", "vertical", "-auto-hide-tab-rail", "NO"]
    app.launch()
    defer { app.terminate() }

    let firstRow = app.buttons["tab-0"]
    let lastRow = app.buttons["tab-47"]
    XCTAssertTrue(firstRow.waitForExistence(timeout: 8))
    XCTAssertTrue(firstRow.isHittable)
    XCTAssertFalse(lastRow.isHittable)
    app.typeKey("9", modifierFlags: .command)
    XCTAssertTrue(app.webViews.staticTexts["Second fixture page"].waitForExistence(timeout: 8))
    XCTAssertTrue(lastRow.isHittable)
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(app.webViews.staticTexts["First fixture page"].waitForExistence(timeout: 8))
    XCTAssertTrue(firstRow.isHittable)
  }

  func testRestoreAndNextTabRevealSelectedPinsInNestedGroups() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let space = UUID()
    let parent = UUID()
    let child = UUID()
    let tab = UUID()
    let sibling = UUID()
    let archive = """
      {"version":2,"session":{"selectedSpaceID":"\(space)","closed":[],"spaces":[
        {"id":"\(space)","name":"Research","selectedID":"\(tab)","groups":[
          {"id":"\(parent)","name":"Projects"},
          {"id":"\(child)","name":"Reading","parentID":"\(parent)"}
        ],"tabs":[
          {"metadata":{"id":"\(tab)","url":"\(first)"},"home":"\(first)","groupID":"\(child)"},
          {"metadata":{"id":"\(sibling)","url":"\(second)"},"home":"\(second)","groupID":"\(child)"}
        ]}
      ]}}
      """
    try Data(archive.utf8).write(to: directory.appendingPathComponent("session.json"))
    let app = application(in: directory)
    app.launch()
    defer { app.terminate() }

    assertTab("First Fixture", at: 0, in: app)
    let parentActions = app.descendants(matching: .any)["pinned-group-actions-\(parent)"]
    let childActions = app.descendants(matching: .any)["pinned-group-actions-\(child)"]
    XCTAssertTrue(parentActions.exists)
    XCTAssertTrue(childActions.exists)
    let parentLabel = app.disclosureTriangles["pinned-group-\(parent)"]
    let childLabel = app.disclosureTriangles["pinned-group-\(child)"]
    XCTAssertTrue(parentLabel.exists)
    XCTAssertTrue(childLabel.exists)
    XCTAssertGreaterThan(childLabel.frame.minX, parentLabel.frame.minX)
    let tabActions = app.descendants(matching: .any)["selected-tab-actions"]
    XCTAssertTrue(tabActions.exists)
    XCTAssertTrue([tabActions.label, tabActions.title].contains("Selected Tab Actions"))

    let siblingRow = app.buttons["tab-1"]
    XCTAssertTrue(siblingRow.exists)
    // The disclosure's accessibility frame can extend left of the window.
    // The root chevron sits just inside the sidebar's 10-point leading inset.
    let window = app.windows.firstMatch
    let disclosure = window.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 14, dy: parentLabel.frame.midY - window.frame.minY))
    disclosure.click()
    let hidden = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        !siblingRow.exists
      }, object: nil)
    guard XCTWaiter.wait(for: [hidden], timeout: 5) == .completed else {
      XCTFail("Collapsing the parent did not hide the sibling row: \(parentLabel.debugDescription)")
      return
    }
    assertAddress(first, in: app)
    app.typeKey(.rightArrow, modifierFlags: [.command, .option])
    assertAddress(second, in: app)
    assertTab("Second Fixture", at: 1, in: app)

    app.menuBars.menuBarItems["View"].click()
    app.menuItems["Browser Layout"].hover()
    app.menuItems["Full Vertical"].click()
    guard app.buttons["compact-address"].waitForExistence(timeout: 5), parentLabel.exists else {
      return XCTFail("Expected the selected pin's group in Full Vertical")
    }
    let verticalDisclosure = window.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 24, dy: parentLabel.frame.midY - window.frame.minY))
    verticalDisclosure.click()
    XCTAssertTrue(siblingRow.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.webViews.staticTexts["Second fixture page"].exists)
    app.typeKey(.leftArrow, modifierFlags: [.command, .option])
    assertTab("First Fixture", at: 0, in: app)
    XCTAssertTrue(app.webViews.staticTexts["First fixture page"].waitForExistence(timeout: 5))
  }

  func testNavigationHistoryAndBlockedSchemeKeepCommittedOrigin() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = application(in: directory)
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
    let app = application(in: directory)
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
