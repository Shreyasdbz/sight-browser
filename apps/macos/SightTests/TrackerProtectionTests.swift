// SPDX-License-Identifier: MPL-2.0
import Foundation
import WebKit
import XCTest

@testable import Sight

@MainActor
final class TrackerProtectionTests: XCTestCase {
  func testFirstRequestsFollowTheDestinationAcrossTabsSiteLinksAndRedirects() async throws {
    let environment = try makeEnvironment()
    let browser = try await makeBrowser(in: environment)
    let initial = Probe()
    try await visit(initial, on: .a, in: browser)
    try await initial.assertCounts(loads: 1, listed: 0)
    XCTAssertTrue(browser.trackerProtectionEnabled)
    XCTAssertFalse(browser.trackerProtectionUnavailable)
    let firstTab = try XCTUnwrap(browser.session.selectedID)

    browser.openRegularTab()
    let firstParty = Probe()
    try await visit(firstParty, on: .listed, in: browser)
    // The same listed URL is first-party when the page itself is on localhost.
    try await firstParty.assertCounts(loads: 1, listed: 1)
    browser.selectTab(firstTab)
    XCTAssertEqual(browser.trackerSiteHost, "127.0.0.1")
    browser.setTrackerSiteExcepted(true)
    XCTAssertTrue(browser.trackerSiteExcepted)
    let excepted = Probe()
    try await visit(excepted, on: .a, in: browser)
    try await excepted.assertCounts(loads: 1, listed: 1)

    try await Probe().checkDynamicImage(in: try XCTUnwrap(browser.selectedPage), allowed: true)
    try await verifyTransitions(in: browser, exceptsSiteA: true)
    browser.setTrackerSiteExcepted(false)
    try await Probe().checkDynamicImage(in: try XCTUnwrap(browser.selectedPage), allowed: false)
    let restored = Probe()
    try await visit(restored, on: .a, in: browser)
    try await restored.assertCounts(loads: 1, listed: 0)
    browser.setTrackerSiteExcepted(true)
    browser.setTrackerSiteExcepted(false)
    browser.setTrackerSiteExcepted(true)
    let latest = Probe()
    try await visit(latest, on: .a, in: browser)
    try await latest.assertCounts(loads: 1, listed: 1)
    browser.setTrackerSiteExcepted(false)

    browser.setTrackerProtectionEnabled(false)
    let disabled = Probe()
    try await visit(disabled, on: .b, in: browser)
    try await disabled.assertCounts(loads: 1, listed: 1)
    browser.setTrackerProtectionEnabled(true)
    browser.setTrackerProtectionEnabled(false)
    browser.setTrackerProtectionEnabled(true)
    let enabled = Probe()
    try await visit(enabled, on: .b, in: browser)
    try await enabled.assertCounts(loads: 1, listed: 0)
    let listedDocument = Probe()
    let currentPage = try XCTUnwrap(browser.selectedPage)
    _ = try await currentPage.webView.callAsyncJavaScript(
      "location.assign(target); return true", arguments: ["target": listedDocument.url(.listed).absoluteString],
      in: nil, contentWorld: .page)
    try await waitForPage(listedDocument.url(.listed), in: browser)
    try await listedDocument.assertCounts(loads: 1, listed: 1)
    await browser.flush()
  }

  func testSiblingWebViewsEnforceRegularEditsWhilePrivateSettingsStayInTheirWindow() async throws {
    let environment = try makeEnvironment()
    let first = try await makeBrowser(in: environment)
    let device = first.deviceStorage
    let id = try await device.stores(for: first.profile.id).session.createWindow(from: first.session)
    let second = BrowserController(deviceStorage: device, windowID: id, profile: first.profile)
    await second.start()
    try await visit(Probe(), on: .a, in: first)
    try await visit(Probe(), on: .a, in: second)
    let page = try XCTUnwrap(second.selectedPage)
    let origin = try XCTUnwrap(first.paletteOrigin)
    let selected = second.session.selectedID
    second.addressText = "unfinished address"
    first.setPaletteException(true, origin: origin)
    XCTAssertTrue(second.siteUsesPaletteKey)
    first.setTrackerSiteExcepted(true)
    XCTAssertTrue(second.trackerSiteExcepted)
    await second.flush()
    try await Probe().checkDynamicImage(in: page, allowed: true)
    second.setTrackerSiteExcepted(false)
    first.setTrackerSiteExcepted(true)
    second.setTrackerSiteExcepted(false)
    try await Probe().checkDynamicImage(in: page, allowed: false)
    await first.flush()
    try await Probe().checkDynamicImage(in: try XCTUnwrap(first.selectedPage), allowed: false)
    second.setTrackerProtectionEnabled(false)
    try await Probe().checkDynamicImage(in: try XCTUnwrap(first.selectedPage), allowed: true)
    first.setTrackerProtectionEnabled(true)
    try await Probe().checkDynamicImage(in: page, allowed: false)
    XCTAssertEqual(second.addressText, "unfinished address")
    XCTAssertEqual(second.session.selectedID, selected)
    XCTAssertTrue(second.selectedPage === page)

    first.openPrivateTab()
    second.openPrivateTab()
    try await visit(Probe(), on: .b, in: first)
    try await visit(Probe(), on: .b, in: second)
    let privateOrigin = try XCTUnwrap(first.paletteOrigin)
    first.setPaletteException(true, origin: privateOrigin)
    first.setTrackerProtectionEnabled(false)
    XCTAssertFalse(second.siteUsesPaletteKey)
    XCTAssertTrue(second.trackerProtectionEnabled)
    try await Probe().checkDynamicImage(in: try XCTUnwrap(second.selectedPage), allowed: false)
    try await Probe().checkDynamicImage(in: try XCTUnwrap(first.selectedPage), allowed: true)
    second.closeSelected()
    XCTAssertTrue(second.siteUsesPaletteKey)
    second.setPaletteException(false, origin: origin)
    XCTAssertTrue(first.siteUsesPaletteKey)
    first.closeSelected()
    XCTAssertFalse(first.siteUsesPaletteKey)
    first.openPrivateTab()
    XCTAssertTrue(first.trackerProtectionEnabled)
    XCTAssertTrue(first.paletteExceptions.isEmpty)
    first.closeSelected()
    let bytes = try PropertyListSerialization.data(
      fromPropertyList: environment.defaults.persistentDomain(forName: environment.suite) ?? [:],
      format: .xml, options: 0)
    XCTAssertNil(bytes.range(of: Data(privateOrigin.utf8)))
    await second.selectProfile(nil)
    let outside = try XCTUnwrap(second.session.selectedID)
    first.setPaletteException(true, origin: origin)
    first.setTrackerSiteExcepted(true)
    XCTAssertTrue(second.paletteExceptions.isEmpty)
    try await visit(Probe(), on: .a, in: second)
    try await Probe().checkDynamicImage(in: try XCTUnwrap(second.selectedPage), allowed: false)
    XCTAssertEqual(second.session.selectedID, outside)
    await second.selectProfile(first.profile.id)
    try await waitForPage(try XCTUnwrap(second.session.selectedID.flatMap(second.session.tab)?.url), in: second)
    XCTAssertTrue(second.siteUsesPaletteKey)
    XCTAssertTrue(second.trackerSiteExcepted)
    await first.flush()
    await second.flush()
  }

  func testPrivateSessionsProtectBothSitesAcrossLinksAndRedirectsUntilExplicitlyDisabled() async throws {
    let environment = try makeEnvironment()
    let browser = try await makeBrowser(in: environment)
    try await visit(Probe(), on: .a, in: browser)
    browser.setTrackerSiteExcepted(true)
    let regular = Probe()
    try await visit(regular, on: .a, in: browser)
    try await regular.assertCounts(loads: 1, listed: 1)

    browser.openPrivateTab()
    let initial = Probe()
    try await visit(initial, on: .a, in: browser)
    try await initial.assertCounts(loads: 1, listed: 0)
    XCTAssertNil(browser.trackerSiteHost)
    browser.setTrackerSiteExcepted(true)
    XCTAssertFalse(browser.trackerSiteExcepted)
    try await verifyTransitions(in: browser, exceptsSiteA: false)
    browser.setTrackerProtectionEnabled(false)
    browser.openPrivateTab()
    XCTAssertFalse(browser.trackerProtectionEnabled)
    let otherPrivateTab = Probe()
    try await visit(otherPrivateTab, on: .a, in: browser)
    try await otherPrivateTab.assertCounts(loads: 1, listed: 1)
    await browser.flush()
  }

  private func verifyTransitions(in browser: BrowserController, exceptsSiteA: Bool) async throws {
    let listedOnA = exceptsSiteA ? 1 : 0
    let linked = Probe()
    try await visit(linked, on: .b, in: browser)
    try await linked.assertCounts(loads: 1, listed: 0)
    XCTAssertFalse(browser.trackerSiteExcepted)
    let page = try XCTUnwrap(browser.selectedPage)
    let protectedExit = Probe()
    try await protectedExit.recordExit(of: page)
    _ = try await page.webView.evaluateJavaScript("document.getElementById('site-a').click(); true")
    try await waitForPage(linked.url(.a), in: browser)
    try await linked.assertCounts(loads: 2, listed: listedOnA)
    XCTAssertEqual(browser.trackerSiteExcepted, exceptsSiteA)

    // Exercise the positive outgoing beacon using the site's exception or the private-session switch.
    if !exceptsSiteA { browser.setTrackerProtectionEnabled(false) }
    let exceptedExit = Probe()
    try await exceptedExit.recordExit(of: page)
    let sameSite = Probe()
    try await visit(sameSite, on: .a, in: browser)
    try await sameSite.assertCounts(loads: 1, listed: 1)
    let deadline = ContinuousClock.now + .seconds(5)
    while try await exceptedExit.counts()["exit"] == 0 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    let allowedBeacons = try await exceptedExit.counts()["exit"]
    let blockedBeacons = try await protectedExit.counts()["exit"]
    XCTAssertEqual(allowedBeacons, 1)
    XCTAssertEqual(blockedBeacons, 0, "The old protected page must keep its rules until it leaves")
    if !exceptsSiteA { browser.setTrackerProtectionEnabled(true) }

    let redirectToProtected = Probe()
    try await visit(redirectToProtected, on: .a, in: browser, action: "redirect-b", destination: .b)
    try await redirectToProtected.assertCounts(loads: 1, listed: 0)
    let protectedRedirectExit = Probe()
    try await protectedRedirectExit.recordExit(of: page)
    let redirectToExcepted = Probe()
    try await visit(redirectToExcepted, on: .b, in: browser, action: "redirect-a", destination: .a)
    try await redirectToExcepted.assertCounts(loads: 1, listed: listedOnA)
    let redirectBeacons = try await protectedRedirectExit.counts()["exit"]
    XCTAssertEqual(redirectBeacons, 0, "Redirecting to an exception must keep the outgoing protected page covered")
  }

  func testProfileExceptionsAndProtectionSurviveRestoreAndPrivateChangesExpire() async throws {
    let environment = try makeEnvironment()
    let browser = try await makeBrowser(in: environment)
    let profile = try XCTUnwrap(browser.profile.id)
    let excepted = Probe()
    try await visit(excepted, on: .a, in: browser)
    browser.setTrackerSiteExcepted(true)
    let dormantTab = try XCTUnwrap(browser.session.selectedID)
    browser.openRegularTab()
    let restored = Probe()
    try await visit(restored, on: .b, in: browser)
    try await restored.assertCounts(loads: 1, listed: 0)
    await browser.flush()

    await browser.createProfile("Other tracker fixture")
    let other = try XCTUnwrap(browser.profile.id)
    removeStoreOnTeardown(other)
    let otherProbe = Probe()
    try await visit(otherProbe, on: .a, in: browser)
    XCTAssertFalse(browser.trackerSiteExcepted)
    try await otherProbe.assertCounts(loads: 1, listed: 0)
    browser.setTrackerProtectionEnabled(false)
    let regularTab = try XCTUnwrap(browser.session.selectedID)
    let ruleStore = try XCTUnwrap(WKContentRuleListStore(url: environment.ruleDirectory))
    let regularIdentifiers = await ruleStore.availableIdentifiers() ?? []
    XCTAssertGreaterThanOrEqual(regularIdentifiers.count, 2, "Baseline and profile-specific compiled rules are present")
    let regularRules = try ruleFiles(in: environment)
    XCTAssertFalse(regularRules.isEmpty)

    browser.openPrivateTab()
    let privateTab = try XCTUnwrap(browser.session.selectedID)
    let ephemeral = Probe()
    try await visit(ephemeral, on: .b, in: browser)
    XCTAssertTrue(browser.trackerProtectionEnabled)
    XCTAssertFalse(browser.trackerSiteExcepted)
    try await ephemeral.assertCounts(loads: 1, listed: 0)
    XCTAssertNil(browser.trackerSiteHost)
    browser.setTrackerSiteExcepted(true)
    XCTAssertFalse(browser.trackerSiteExcepted)
    browser.setTrackerProtectionEnabled(false)
    let ephemeralOptOut = Probe()
    try await visit(ephemeralOptOut, on: .b, in: browser)
    try await ephemeralOptOut.assertCounts(loads: 1, listed: 1)
    XCTAssertTrue(try ruleFiles(in: environment) == regularRules, "Private settings altered the compiled rule store")
    browser.selectTab(regularTab)
    XCTAssertFalse(browser.trackerProtectionEnabled)
    XCTAssertFalse(browser.trackerSiteExcepted)
    browser.setTrackerProtectionEnabled(true)
    browser.selectTab(privateTab)
    XCTAssertFalse(browser.trackerProtectionEnabled)
    browser.setTrackerProtectionEnabled(true)
    browser.setTrackerProtectionEnabled(false)
    browser.selectTab(regularTab)
    XCTAssertTrue(browser.trackerProtectionEnabled)
    browser.setTrackerProtectionEnabled(false)
    browser.closeTab(privateTab)
    browser.openPrivateTab()
    let freshPrivateTab = try XCTUnwrap(browser.session.selectedID)
    let freshPrivate = Probe()
    try await visit(freshPrivate, on: .b, in: browser)
    XCTAssertTrue(browser.trackerProtectionEnabled)
    XCTAssertFalse(browser.trackerSiteExcepted)
    try await freshPrivate.assertCounts(loads: 1, listed: 0)
    browser.closeTab(freshPrivateTab)
    await browser.flush()
    XCTAssertTrue(try ruleFiles(in: environment) == regularRules, "Private teardown altered the compiled rule store")

    let sessionFiles = try FileManager.default.subpathsOfDirectory(atPath: environment.directory.path)
    for path in sessionFiles where path.hasSuffix(".json") {
      let data = try Data(contentsOf: environment.directory.appendingPathComponent(path))
      for probe in [ephemeral, ephemeralOptOut, freshPrivate] {
        XCTAssertNil(data.range(of: Data(probe.token.utf8)), "Private fixture appeared in a saved profile file")
      }
    }
    let preferences = try PropertyListSerialization.data(
      fromPropertyList: environment.defaults.persistentDomain(forName: environment.suite) ?? [:],
      format: .binary, options: 0)
    XCTAssertNil(preferences.range(of: Data("::1".utf8)), "Private hostname appeared in persistent preferences")

    let reopened = try await makeBrowser(in: environment, createProfile: false)
    await reopened.selectProfile(profile)
    try await waitForPage(restored.url(.b), in: reopened)
    try await restored.assertCounts(loads: 2, listed: 0)
    XCTAssertEqual(reopened.realizedPageCount, 1)
    XCTAssertTrue(reopened.trackerProtectionEnabled)
    reopened.selectTab(dormantTab)
    try await waitForPage(excepted.url(.a), in: reopened)
    XCTAssertTrue(reopened.trackerSiteExcepted)
    try await excepted.assertCounts(loads: 2, listed: 1)
    await reopened.selectProfile(other)
    try await waitForPage(otherProbe.url(.a), in: reopened)
    XCTAssertFalse(reopened.trackerProtectionEnabled)
    try await otherProbe.assertCounts(loads: 2, listed: 1)
    await reopened.flush()
  }

  func testFailedExceptionCompilationFallsBackToBundledRulesAndCanRecover() async throws {
    let environment = try makeEnvironment()
    let browser = try await makeBrowser(in: environment)
    let initial = Probe()
    try await visit(initial, on: .a, in: browser)
    try await initial.assertCounts(loads: 1, listed: 0)
    let files = FileManager.default
    let path = environment.ruleDirectory.path
    let permissions = try XCTUnwrap(files.attributesOfItem(atPath: path)[.posixPermissions])
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
    defer { try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }

    browser.setTrackerSiteExcepted(true)
    let failed = Probe()
    try await visit(failed, on: .a, in: browser)
    try await failed.assertCounts(loads: 1, listed: 0)
    XCTAssertTrue(browser.trackerExceptionsUnavailable)
    XCTAssertFalse(browser.trackerProtectionUnavailable, "The compiled baseline still protects this profile")
    try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
    browser.setTrackerSiteExcepted(false)
    browser.setTrackerSiteExcepted(true)
    let recovered = Probe()
    try await visit(recovered, on: .a, in: browser)
    try await recovered.assertCounts(loads: 1, listed: 1)
    XCTAssertFalse(browser.trackerExceptionsUnavailable)
    await browser.flush()
  }

  func testUnavailableRulesLeaveBrowsingAndControlsUsable() async throws {
    let environment = try makeEnvironment()
    let browser = try await makeBrowser(in: environment, unavailable: true)
    let unprotected = Probe()
    try await visit(unprotected, on: .a, in: browser)
    try await unprotected.assertCounts(loads: 1, listed: 1)
    XCTAssertTrue(browser.trackerProtectionUnavailable)
    browser.setTrackerProtectionEnabled(false)
    XCTAssertFalse(browser.trackerProtectionEnabled)
    browser.setTrackerProtectionEnabled(true)
    XCTAssertTrue(browser.trackerProtectionEnabled)
    await browser.flush()
  }

  private enum Site: String {
    case a = "127.0.0.1"
    case b = "[::1]"
    case listed = "localhost"
  }

  private struct Probe {
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    func url(_ site: Site, _ action: String = "page") -> URL {
      URL(string: "http://\(site.rawValue):8765/tracker-test/\(token)/\(action)")!
    }

    @MainActor
    func recordExit(of page: PageDriver) async throws {
      _ = try await page.webView.callAsyncJavaScript("""
        window.addEventListener('pagehide', () => navigator.sendBeacon(counter), {once: true});
        return true;
        """, arguments: ["counter": url(.listed, "exit").absoluteString], in: nil, contentWorld: .page)
    }

    @MainActor
    func checkDynamicImage(in page: PageDriver, allowed: Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
      let loaded = try await page.webView.callAsyncJavaScript("""
        return await new Promise(resolve => {
          const image = new Image();
          image.onload = () => resolve(true); image.onerror = () => resolve(false);
          image.src = target;
        });
        """, arguments: ["target": url(.listed, "listed").absoluteString], in: nil, contentWorld: .page)
      XCTAssertEqual(loaded as? Bool, allowed, file: file, line: line)
      let snapshot = try await counts()
      XCTAssertEqual(snapshot["listed"], allowed ? 1 : 0, file: file, line: line)
    }

    func counts() async throws -> [String: Int] {
      var request = URLRequest(url: url(.a, "counts"))
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.timeoutInterval = 5
      let (bytes, response) = try await URLSession.shared.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
      return try JSONDecoder().decode([String: Int].self, from: bytes)
    }

    func assertCounts(loads: Int, listed: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
      let counts = try await counts()
      XCTAssertEqual(counts, ["page": loads, "first": loads, "unlisted": loads, "listed": listed, "script": listed, "exit": 0],
                     file: file, line: line)
    }
  }

  private func visit(_ probe: Probe, on site: Site, in browser: BrowserController,
                     action: String = "page", destination: Site? = nil) async throws {
    browser.addressText = probe.url(site, action).absoluteString
    XCTAssertTrue(browser.submitAddress())
    try await waitForPage(probe.url(destination ?? site), in: browser)
  }

  private func waitForPage(_ url: URL, in browser: BrowserController,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if browser.status.committedURL == url && !browser.status.isLoading && browser.status.error == nil { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("Timed out waiting for local tracker fixture on \(url.host ?? "loopback")", file: file, line: line)
    throw FixtureError.timeout
  }

  private struct Environment {
    let directory: URL
    let defaults: UserDefaults
    let suite: String
    var ruleDirectory: URL { directory.appendingPathComponent("RuleStore", isDirectory: true) }
  }

  private func ruleFiles(in environment: Environment) throws -> [String: Data] {
    let directory = environment.ruleDirectory
    let paths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
    var files: [String: Data] = [:]
    for path in paths {
      let url = directory.appendingPathComponent(path)
      if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        files[path] = try Data(contentsOf: url)
      }
    }
    return files
  }

  private func makeEnvironment() throws -> Environment {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "Sight.TrackerProtectionTests." + UUID().uuidString
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock {
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
      try FileManager.default.removeItem(at: directory)
    }
    return Environment(directory: directory, defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), suite: suite)
  }

  private func makeBrowser(in environment: Environment, createProfile: Bool = true,
                           unavailable: Bool = false) async throws -> BrowserController {
    let directory = environment.ruleDirectory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = unavailable ? nil : try XCTUnwrap(WKContentRuleListStore(url: directory))
    let browser = BrowserController(sessionDirectory: environment.directory, profileDefaults: environment.defaults,
                                    trackerProtection: TrackerProtection(store: store, domains: ["localhost"]))
    await browser.start()
    if createProfile {
      await browser.createProfile("Tracker fixture")
      removeStoreOnTeardown(try XCTUnwrap(browser.profile.id))
    }
    return browser
  }

  private func removeStoreOnTeardown(_ id: UUID) {
    addTeardownBlock {
      for attempt in 0...20 {
        do {
          try await WKWebsiteDataStore.remove(forIdentifier: id)
          return
        } catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
  }

  private enum FixtureError: Error { case timeout }
}
