// SPDX-License-Identifier: MPL-2.0
import WebKit
import XCTest

@testable import Sight

@MainActor
final class PageReleaseSafetyTests: XCTestCase {
  private let first = URL(string: "http://127.0.0.1:8765/index.html")!

  private func regularStore() -> WKWebsiteDataStore {
    let id = UUID()
    addTeardownBlock {
      for attempt in 0...20 {
        do { try await WKWebsiteDataStore.remove(forIdentifier: id); return }
        catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
    return WKWebsiteDataStore(forIdentifier: id)
  }

  private func load(_ url: URL, store: WKWebsiteDataStore? = nil) async throws -> PageDriver {
    let finished = expectation(description: "Fixture finished")
    var observed = false
    let page = PageDriver(dataStore: store ?? regularStore()) { change in
      if case .finished = change, !observed { observed = true; finished.fulfill() }
    }
    page.open(url)
    await fulfillment(of: [finished], timeout: 8)
    XCTAssertEqual(page.committedURL, url)
    return page
  }

  func testCleanPageAndEditsThatSurviveRemovalOfTheControl() async throws {
    let page = try await load(first)
    let clean = await page.releaseBlocker()
    XCTAssertNil(clean)
    _ = try await page.webView.evaluateJavaScript("""
      const area = document.createElement('textarea'); document.body.append(area);
      area.value = 'synthetic draft'; true
      """)
    let programmatic = await page.releaseBlocker()
    XCTAssertEqual(programmatic, "Page may contain unsaved edits")
    _ = try await page.webView.evaluateJavaScript("""
      area.dispatchEvent(new Event('input', {bubbles: true})); area.remove(); true
      """)
    let removed = await page.releaseBlocker()
    XCTAssertEqual(removed, "Page may contain unsaved edits")
  }

  func testPrivateEmbeddedAndPendingPagesRemainProtected() async throws {
    let privatePage = try await load(first, store: .nonPersistent())
    let privateReason = await privatePage.releaseBlocker()
    XCTAssertEqual(privateReason, "Private tab")
    let page = try await load(first)
    _ = try await page.webView.callAsyncJavaScript("""
      const frame = document.createElement('iframe');
      const loaded = new Promise(resolve => frame.onload = resolve);
      frame.srcdoc = '<form><input></form>'; document.body.append(frame);
      await loaded; return true;
      """, contentWorld: .page)
    let embedded = await page.releaseBlocker()
    XCTAssertEqual(embedded, "Embedded content cannot be checked")
    let generation = page.documentGeneration
    page.open(first)
    XCTAssertNotEqual(generation, page.documentGeneration)
    XCTAssertNotNil(page.immediateReleaseBlocker)
  }

  func testInteractionRetargetedFromAClosedShadowTreeIsProtected() async throws {
    let page = try await load(first)
    _ = try await page.webView.evaluateJavaScript("""
      const host = document.createElement('div'); document.body.append(host);
      const root = host.attachShadow({mode: 'closed'});
      const button = document.createElement('button'); root.append(button);
      button.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true, composed: true})); true
      """)
    let reason = await page.releaseBlocker()
    XCTAssertEqual(reason, "Page may contain interactive work")
  }

  func testPlaybackIsProtectedWithoutExportingPageMedia() async throws {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = regularStore()
    config.mediaTypesRequiringUserActionForPlayback = []
    PageReleaseSafety.install(in: config)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 320),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = WKWebView(frame: window.frame, configuration: config)
    window.contentView = view
    window.orderFront(nil)
    view.load(URLRequest(url: first))
    let limit = ContinuousClock.now + .seconds(6)
    while (view.url != first || view.isLoading) && ContinuousClock.now < limit {
      try await Task.sleep(for: .milliseconds(20))
    }
    let started = expectation(description: "WebKit started fixture playback")
    var playing = false
    view.callAsyncJavaScript("""
      const audio = document.createElement('audio');
      const pcm = new Uint8Array(44 + 8000);
      const header = new DataView(pcm.buffer);
      const word = (at, text) => { for (let i=0; i<text.length; i++) pcm[at+i]=text.charCodeAt(i); };
      word(0,'RIFF'); header.setUint32(4,8036,true); word(8,'WAVE'); word(12,'fmt ');
      header.setUint32(16,16,true); header.setUint16(20,1,true); header.setUint16(22,1,true);
      header.setUint32(24,8000,true); header.setUint32(28,8000,true); header.setUint16(32,1,true);
      header.setUint16(34,8,true); word(36,'data'); header.setUint32(40,8000,true); pcm.fill(128,44);
      audio.src = URL.createObjectURL(new Blob([pcm], {type:'audio/wav'}));
      audio.loop = true; audio.muted = true; document.body.append(audio); await audio.play();
      return !audio.paused;
      """, arguments: [:], in: nil, in: .page) { result in
        playing = (try? result.get()) as? Bool == true
        started.fulfill()
      }
    await fulfillment(of: [started], timeout: 5)
    guard playing else { return XCTFail("Fixture media did not enter playback") }
    switch await PageReleaseSafety.inspect(view, url: first) {
    case .blocked(let reason): XCTAssertEqual(reason, "Media playback is active")
    case .clean: XCTFail("Playing media was eligible for release")
    }
  }

  func testUnusableHistoryFallsBackToARestoringNavigation() async throws {
    let finished = expectation(description: "Fallback finished")
    var restoring: [Bool] = []
    let page = PageDriver(dataStore: regularStore()) { change in
      if case .committed(_, _, let restored) = change { restoring.append(restored) }
      if case .finished = change { finished.fulfill() }
    }
    page.wake(state: Data(), url: first)
    await fulfillment(of: [finished], timeout: 8)
    XCTAssertEqual(page.committedURL, first)
    XCTAssertEqual(restoring, [true])
  }

  func testReturningToSameURLDoesNotRestartWakeScrollReplay() async throws {
    let article = first.deletingLastPathComponent().appendingPathComponent("article.html")
    let store = regularStore()
    let source = try await load(article, store: store)
    let state = try XCTUnwrap(source.webView.interactionState)
    let finished = expectation(description: "Restored article finished")
    let page = PageDriver(dataStore: store) { change in
      if case .finished = change { finished.fulfill() }
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = page.webView
    window.orderFront(nil)
    page.wake(state: state, url: article, scrollPosition: CGPoint(x: 0, y: 640))
    await fulfillment(of: [finished], timeout: 8)

    let location = try await page.webView.callAsyncJavaScript("""
      history.scrollRestoration = 'manual';
      history.pushState(null, '', '?draft');
      history.scrollRestoration = 'manual';
      const returned = new Promise(resolve => addEventListener('popstate', () => {
        scrollTo(0, 0); resolve(location.href);
      }, {once: true}));
      history.back();
      return await Promise.race([returned, new Promise(resolve => setTimeout(() => resolve('timeout'), 2000))]);
      """, contentWorld: .page)
    XCTAssertEqual(location as? String, article.absoluteString)
    try await Task.sleep(for: .milliseconds(900))
    let y = try await page.webView.evaluateJavaScript("scrollY")
    XCTAssertEqual(y as? Int, 0)
  }

  func testResponseToPOSTIsNeverReleasedForAutomaticReplay() async throws {
    let finished = expectation(description: "POST response displayed")
    let page = PageDriver(dataStore: regularStore()) { change in
      if case .finished = change { finished.fulfill() }
    }
    var request = URLRequest(url: first)
    request.httpMethod = "POST"
    request.httpBody = Data("fixture=sample".utf8)
    page.webView.load(request)
    await fulfillment(of: [finished], timeout: 8)
    XCTAssertEqual(page.committedURL, first)
    XCTAssertEqual(page.immediateReleaseBlocker, "Page was opened by a form submission")
  }
}
