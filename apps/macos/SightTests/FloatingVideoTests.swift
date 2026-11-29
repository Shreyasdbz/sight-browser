// SPDX-License-Identifier: MPL-2.0
import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import Sight

@MainActor
final class FloatingVideoTests: XCTestCase {
  func testPlayingElementAndAudioSurviveSwitchAndReturnToSource() async throws {
    try await withBrowser { browser, window in
      let (source, view) = try await loadVideo(in: browser)
      _ = try await view.evaluateJavaScript("""
        globalThis.fixturePlayer = document.querySelector('#player');
        fixturePlayer.currentTime = 3;
        document.querySelector('#play').click(); true
        """)
      try await waitFor { try await self.playbackTime(in: view) > 3.1 }
      let before = try await self.playbackTime(in: view)
      _ = try await view.evaluateJavaScript("""
        globalThis.fixtureRestarts = 0;
        for (const event of ['emptied', 'loadstart', 'seeking'])
          fixturePlayer.addEventListener(event, () => fixtureRestarts++);
        true
        """)
      await browser.floatVideo()
      XCTAssertEqual(browser.floatingVideoTabID, source)
      let panel = try XCTUnwrap(view.window as? NSPanel)
      XCTAssertEqual(panel.identifier?.rawValue, "floating-video")
      XCTAssertTrue(panel.isFloatingPanel)
      XCTAssertNotNil(browser.pageExportSource(.webArchive))
      XCTAssertTrue(browser.pageActionAnchor?.window === window)
      var shared = false
      browser.presentPageShare = { url, anchor in
        XCTAssertEqual(url, view.url)
        XCTAssertTrue(anchor === window.contentView)
        XCTAssertTrue(anchor.window === window)
        shared = true
      }
      browser.shareSelectedPage()
      XCTAssertTrue(shared)
      browser.openRegularTab()
      let foreground = try XCTUnwrap(browser.session.selectedID)
      XCTAssertNotEqual(foreground, source)
      XCTAssertTrue(view.window === panel)
      XCTAssertEqual(browser.realizedPageCount, 1)
      try await self.waitFor { try await self.playbackTime(in: view) > before + 0.25 }
      let floating = try await self.playbackTime(in: view)
      let inPopover = try await view.evaluateJavaScript("fixturePlayer.matches(':popover-open')") as? Bool
      XCTAssertEqual(inPopover, true)

      browser.endFloatingVideo(returnToSource: true)
      XCTAssertEqual(browser.session.selectedID, source)
      XCTAssertNil(browser.floatingVideoTabID)
      try await self.waitFor { browser.selectedPage?.webView === view && view.window === window }
      try await self.waitFor { try await self.playbackTime(in: view) > floating + 0.15 }
      let restored = try await view.evaluateJavaScript("fixturePlayer.matches(':popover-open')") as? Bool
      XCTAssertEqual(restored, false)
      let restarts = try await view.evaluateJavaScript("fixtureRestarts") as? Int
      XCTAssertEqual(restarts, 0, "Floating and returning must preserve the original playback timeline")
      XCTAssertFalse(panel.isVisible)
    }
  }

  func testClosingPanelLeavesForegroundSelectedAndClosingSourceRetiresPanel() async throws {
    try await withBrowser { browser, window in
      let (source, view) = try await loadVideo(in: browser)
      try await self.waitFor { view.window === window }
      await browser.floatVideo()
      let panel = try XCTUnwrap(view.window as? NSPanel)
      browser.openRegularTab()
      let foreground = try XCTUnwrap(browser.session.selectedID)
      panel.performClose(nil)
      try await self.waitFor { browser.floatingVideoTabID == nil && !panel.isVisible }
      XCTAssertEqual(browser.session.selectedID, foreground)
      browser.selectTab(source)
      try await self.waitFor { view.window != nil && view.window !== panel }
      XCTAssertTrue(browser.selectedPage?.webView === view)

      await browser.floatVideo()
      let reopened = try XCTUnwrap(view.window as? NSPanel)
      browser.selectTab(foreground)
      browser.closeTab(source)
      XCTAssertNil(browser.session.tab(source))
      XCTAssertNil(browser.floatingVideoTabID)
      XCTAssertFalse(reopened.isVisible)
      XCTAssertEqual(browser.session.selectedID, foreground)
    }
  }

  func testNewlyAttachedViewWaitsForItsFirstNonzeroViewport() async throws {
    try await withBrowser { browser, window in
      let (source, view) = try await self.loadVideo(in: browser)
      try await self.waitFor { view.window === window && view.frame.width > 0 }
      let size = view.frame.size
      view.autoresizingMask = []
      view.setFrameSize(.zero)
      try await self.waitFor {
        try await view.evaluateJavaScript("innerWidth === 0 && innerHeight === 0") as? Bool == true
      }
      // Reproduce the brief zero-sized WebKit viewport after SwiftUI mounts a fresh page host.
      let layout = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(80))
        view.setFrameSize(size)
      }
      await browser.floatVideo()
      try await layout.value
      XCTAssertEqual(browser.floatingVideoTabID, source)
      XCTAssertEqual(view.window?.identifier?.rawValue, "floating-video")
    }
  }

  func testPendingEntryCannotMoveVideoAfterSelectionOrProfileChanges() async throws {
    try await withBrowser { browser, _ in
      let (source, view) = try await loadVideo(in: browser)
      // Both operations start on the main actor. The queued tab switch runs while WebKit
      // prepares the source element, before the controller receives the result.
      let switchMode = Task { @MainActor in
        XCTAssertNil(browser.floatingVideoTabID)
        browser.openPrivateTab()
      }
      await browser.floatVideo()
      await switchMode.value
      XCTAssertTrue(browser.isPrivateSelection)
      XCTAssertNil(browser.floatingVideoTabID)
      XCTAssertNil(browser.floatingVideoMessage)
      browser.selectTab(source)
      try await self.waitFor {
        try await view.evaluateJavaScript("!document.querySelector('#player').matches(':popover-open')") as? Bool == true
      }

      let switchProfile = Task { @MainActor in
        XCTAssertNil(browser.floatingVideoTabID)
        await browser.selectProfile(nil)
      }
      await browser.floatVideo()
      await switchProfile.value
      XCTAssertNil(browser.profile.id)
      XCTAssertNil(browser.floatingVideoTabID)
      XCTAssertNil(browser.session.tab(source))
      XCTAssertNil(browser.floatingVideoMessage)
    }
  }

  func testPrivateFloatingVideoEndsOnModeSwitchWithoutRecordingPage() async throws {
    try await withBrowser { browser, _ in
      let regular = try XCTUnwrap(browser.session.selectedID)
      browser.openPrivateTab()
      let (source, view) = try await loadVideo(in: browser)
      await browser.floatVideo()
      let panel = try XCTUnwrap(view.window as? NSPanel)
      XCTAssertEqual(panel.title, "Floating Video")
      XCTAssertEqual(browser.floatingVideoTabID, source)
      browser.openPrivateTab()
      XCTAssertTrue(panel.isVisible)
      browser.selectTab(regular)
      XCTAssertNil(browser.floatingVideoTabID)
      XCTAssertFalse(panel.isVisible)
      XCTAssertTrue(browser.library.history.isEmpty)
    }
  }

  func testRemovedVideoAndProfileSwitchDismissOnlyTheirOwnedPanel() async throws {
    try await withBrowser { browser, window in
      let (source, view) = try await loadVideo(in: browser)
      await browser.floatVideo()
      let panel = try XCTUnwrap(view.window as? NSPanel)
      _ = try await view.evaluateJavaScript("document.querySelector('#player').remove(); true")
      try await self.waitFor { !panel.isVisible && browser.floatingVideoTabID == nil }
      XCTAssertEqual(browser.session.selectedID, source)
      try await self.waitFor { view.window === window }
      let (_, reloaded) = try await self.loadVideo(in: browser)
      await browser.floatVideo()
      let replacement = try XCTUnwrap(reloaded.window as? NSPanel)
      await browser.selectProfile(nil)
      XCTAssertNil(browser.floatingVideoTabID)
      XCTAssertNil(browser.session.tab(source))
      XCTAssertFalse(replacement.isVisible)
    }
  }

  private func loadVideo(in browser: BrowserController) async throws -> (UUID, WKWebView) {
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/floating-video.html"))
    browser.addressText = url.absoluteString
    XCTAssertTrue(browser.submitAddress())
    try await waitFor { browser.status.committedURL == url && !browser.status.isLoading }
    let view = try XCTUnwrap(browser.selectedPage?.webView)
    try await waitFor {
      try await view.evaluateJavaScript("document.querySelector('#player')?.readyState >= 2") as? Bool == true
    }
    return (try XCTUnwrap(browser.session.selectedID), view)
  }

  /// A position from the same playing A/V element with its single audio track enabled.
  private func playbackTime(in view: WKWebView) async throws -> Double {
    let value = try await view.evaluateJavaScript("""
      (() => {
        const v = globalThis.fixturePlayer;
        return v === document.querySelector('#player') && document.querySelectorAll('video, audio').length === 1
          && v.audioTracks.length === 1 && v.audioTracks[0].enabled && !v.paused && !v.muted && v.volume > 0
          && !v.seeking ? v.currentTime : -1;
      })()
      """)
    return try XCTUnwrap(value as? Double)
  }

  private func withBrowser(_ run: (BrowserController, NSWindow) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "Sight.FloatingVideoTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: directory)
    }
    let browser = BrowserController(sessionDirectory: directory, profileDefaults: defaults)
    await browser.start()
    await browser.createProfile("Video fixture")
    let profile = try XCTUnwrap(browser.profile.id)
    addTeardownBlock {
      for attempt in 0...20 {
        do {
          try await WKWebsiteDataStore.remove(forIdentifier: profile)
          return
        } catch {
          if attempt == 20 { throw error }
          try await Task.sleep(for: .milliseconds(200))
        }
      }
    }
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowSize.standard),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: BrowserView(browser: browser))
    window.orderBack(nil)
    defer {
      browser.endFloatingVideo()
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }
    try await run(browser, window)
    await browser.flush()
  }

  private func waitFor(_ predicate: () async throws -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
    let end = ContinuousClock.now + .seconds(8)
    while ContinuousClock.now < end {
      if try await predicate() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    let ready = try await predicate()
    _ = try XCTUnwrap(ready ? true : nil, "Timed out waiting for video state", file: file, line: line)
  }
}
