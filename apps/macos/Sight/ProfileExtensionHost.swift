// SPDX-License-Identifier: MPL-2.0
import AppKit
import Observation
import WebKit

/// One WebKit controller, installed package catalog and grant authority per open regular profile.
/// Each attached window supplies its own tab objects, user-initiated reviews and popup anchor.
@MainActor @Observable
final class ProfileExtensionHost: NSObject, WKWebExtensionControllerDelegate {
  let controller: WKWebExtensionController
  let namespace: UUID
  private struct WindowReference {
    weak var window: ExtensionManager?
  }

  private var orderedWindows: [WindowReference] = []
  var windows: [ExtensionManager] { orderedWindows.compactMap(\.window) }
  private weak var device: DeviceProfileStorage?
  var items: [ExtensionManager.Item] = []
  var contexts: [String: WKWebExtensionContext] = [:]
  var developerExtensions: [String: WKWebExtension] = [:]
  private(set) var retired = false
  private var restoration: Task<Void, Never>?
  private var restored = false
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  var busy = false {
    didSet {
      if !busy {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
      }
    }
  }

  init(profile: UUID?, dataStore: WKWebsiteDataStore, device: DeviceProfileStorage) {
    self.device = device
    namespace = profile ?? UUID(uuid: (98, 184, 111, 224, 58, 12, 72, 11, 139, 1, 10, 38, 93, 80, 4, 2))
    let configuration = WKWebExtensionController.Configuration(identifier: namespace)
    let pages = WKWebViewConfiguration()
    pages.applicationNameForUserAgent = BrowserUserAgent.applicationName
    pages.websiteDataStore = dataStore
    configuration.webViewConfiguration = pages
    configuration.defaultWebsiteDataStore = dataStore
    controller = WKWebExtensionController(configuration: configuration)
    super.init()
    controller.delegate = self
  }

  /// WebKit enumerates existing windows synchronously during load.
  func load(_ context: WKWebExtensionContext, for id: String) throws {
    contexts[id] = context
    do { try controller.load(context) } catch {
      contexts[id] = nil
      throw error
    }
  }

  func restoreOnce(_ read: @escaping @MainActor () async -> Void) async {
    if let restoration { await restoration.value; return }
    guard !restored, !retired else { return }
    busy = true
    let task = Task {
      await read()
      restored = true
      restoration = nil
      busy = false
    }
    restoration = task
    await task.value
  }

  func waitUntilIdle() async {
    if busy { await withCheckedContinuation { idleWaiters.append($0) } }
  }

  var hasPendingReview: Bool {
    windows.contains { $0.review != nil || $0.isCheckingUpdate }
  }

  func attach(_ window: ExtensionManager) {
    orderedWindows.removeAll { $0.window == nil }
    orderedWindows.append(WindowReference(window: window))
    controller.didOpenWindow(window)
    controller.didFocusWindow(focused)
  }

  func didFocus(_ window: ExtensionManager) {
    orderedWindows.removeAll { $0.window == nil || $0.window === window }
    orderedWindows.insert(WindowReference(window: window), at: 0)
    controller.didFocusWindow(window)
  }

  func detach(_ window: ExtensionManager) {
    orderedWindows.removeAll { $0.window == nil || $0.window === window }
    controller.didCloseWindow(window)
    guard windows.isEmpty else { return }
    retired = true
    for context in contexts.values { try? controller.unload(context) }
    contexts.removeAll()
    developerExtensions.removeAll()
    items.removeAll()
  }

  private func recognizes(_ context: WKWebExtensionContext) -> Bool {
    !retired && contexts.values.contains { $0 === context }
  }

  private var focused: ExtensionManager? {
    if let browser = device?.lastKeyBrowser {
      return windows.first { $0.browser === browser }
    }
    let attached = windows
    return attached.count == 1 ? attached.first : nil
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext
  ) -> [any WKWebExtensionWindow] {
    guard recognizes(context) else { return [] }
    let attached = windows
    guard let focused else { return attached }
    return [focused] + attached.filter { $0 !== focused }
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext
  ) -> (any WKWebExtensionWindow)? { recognizes(context) ? focused : nil }

  func webExtensionController(
    _ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
    for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void
  ) {
    let target: ExtensionManager?
    if let requested = configuration.window {
      target = windows.first { $0 === requested }
    } else {
      target = focused
    }
    guard let tab = target?.openTab(configuration.url, active: configuration.shouldBeActive, for: context)
    else { completionHandler(nil, ExtensionManager.Failure.tabUnavailable); return }
    completionHandler(tab, nil)
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext,
    completionHandler: @escaping (Error?) -> Void
  ) {
    guard let url = context.optionsPageURL, focused?.openTab(url, active: true, for: context) != nil
    else { completionHandler(ExtensionManager.Failure.tabUnavailable); return }
    completionHandler(nil)
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
    for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void
  ) {
    guard recognizes(context), let target = focused, action.associatedTab == nil || action.associatedTab === target.activeTab(for: context)
    else { completionHandler(ExtensionManager.Failure.noPopup); return }
    target.presentPopup(action, for: context, completionHandler: completionHandler)
  }
}
