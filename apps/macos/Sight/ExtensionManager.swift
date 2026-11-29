// SPDX-License-Identifier: MPL-2.0
import AppKit
import Observation
import SightCore
import WebKit

/// Owns one regular profile's WebKit contexts, install review, and persisted grants.
@MainActor
@Observable
final class ExtensionManager: NSObject, WKWebExtensionControllerDelegate, WKWebExtensionWindow {
  struct Item: Codable, Identifiable {
    let id: String
    let name: String
    let version: String
    let permissions: [String]
    let requestedHosts: [String]
    let developer: Bool
    var enabled = true
    var sites: Set<String> = []
    var keyHash: Data?
    var packageID: UUID?
    var previous: Package?
    var grantedCapabilities: [String]?
    var packageVersion: String?

    fileprivate var grantsActiveTab: Bool {
      (grantedCapabilities ?? permissions).contains("activeTab")
    }
  }

  struct Package: Codable {
    let name: String
    let version: String
    let permissions: [String]
    let requestedHosts: [String]
    let keyHash: Data
    let packageID: UUID?
    let packageVersion: String?

    init?(_ item: Item) {
      guard let keyHash = item.keyHash else { return nil }
      name = item.name
      version = item.version
      permissions = item.permissions
      requestedHosts = item.requestedHosts
      self.keyHash = keyHash
      packageID = item.packageID
      packageVersion = item.packageVersion
    }
  }

  struct Review {
    var item: Item
    let hosts: [String]
    fileprivate let webExtension: WKWebExtension
    fileprivate let directory: URL?
    fileprivate(set) var replacingVersion: String?
    fileprivate(set) var offeredVersion: String?
    fileprivate(set) var additions: [String] = []
    fileprivate(set) var reenrolling = false
  }

  private enum Failure: Error {
    case inactive, unsupportedManifest, noPopup, tabUnavailable, downgrade
  }

  let controller: WKWebExtensionController
  private let profileNamespace: UUID
  private let directory: URL
  private let files = FileManager.default
  private weak var browser: BrowserController?
  private var contexts: [String: WKWebExtensionContext] = [:]
  private var developerExtensions: [String: WKWebExtension] = [:]
  private var tabs: [UUID: ExtensionTab] = [:]
  private var activeTab: ExtensionTab?
  private var running = true
  private var updateCheck: (id: String, token: UUID, download: Task<VerifiedCRX, Error>)?
  private weak var popupAnchor: NSView?
  private weak var popup: NSPopover?
  private var popupRequest: (id: String, tab: UUID, time: Date)?
  var needsPopupAnchor: Bool { popupRequest != nil || popup != nil }
  private(set) var items: [Item] = []
  private(set) var review: Review?
  private(set) var busy = false
  private(set) var error: String?
  private(set) var updateStatus: String?
  var isCheckingUpdate: Bool { updateCheck != nil }

  init(directory: URL, profileID: UUID?, dataStore: WKWebsiteDataStore, browser: BrowserController)
  {
    self.directory = directory
    self.browser = browser
    let defaultID = UUID(uuid: (98, 184, 111, 224, 58, 12, 72, 11, 139, 1, 10, 38, 93, 80, 4, 2))
    profileNamespace = profileID ?? defaultID
    let configuration = WKWebExtensionController.Configuration(identifier: profileNamespace)
    let webViewConfiguration = WKWebViewConfiguration()
    webViewConfiguration.applicationNameForUserAgent = BrowserUserAgent.applicationName
    // Supplying a WebView configuration also requires supplying its profile store.
    webViewConfiguration.websiteDataStore = dataStore
    configuration.webViewConfiguration = webViewConfiguration
    configuration.defaultWebsiteDataStore = dataStore
    controller = WKWebExtensionController(configuration: configuration)
    super.init()
    controller.delegate = self
  }

  func restore() async {
    guard files.fileExists(atPath: directory.path) else { return }
    do {
      for child in try files.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      {
        do {
          let data = try Data(contentsOf: child.appendingPathComponent("install.json"))
          var item = try JSONDecoder().decode(Item.self, from: data)
          guard item.id == child.lastPathComponent, !item.developer,
            let url = URL(string: "https://chromewebstore.google.com/detail/\(item.id)"),
            ChromeWebStoreListing(url: url)?.id == item.id
          else { throw Failure.unsupportedManifest }
          if item.packageVersion == nil || item.keyHash == nil,
            let manifest = try? manifest(at: resources(for: item))
          {
            let keyHash =
              item.keyHash
              ?? manifest.key.flatMap {
                VerifiedCRX.developerKeyHash(manifestKey: $0, extensionID: item.id)
              }
            if item.packageVersion == nil || keyHash != item.keyHash {
              item.packageVersion = item.packageVersion ?? manifest.version
              item.keyHash = keyHash
              do { try write(item, to: child) } catch {
                self.error = "Sight could not save this extension’s package details."
              }
            }
          }
          prunePackages(for: item)
          items.append(item)
          if item.enabled { try await loadInstalled(item) }
        } catch {
          self.error = "An installed extension could not be opened. Check its status in Extensions."
        }
      }
      items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    } catch {
      self.error = "Sight could not read this profile’s extensions."
    }
  }

  func stop() {
    running = false
    cancelUpdateCheck()
    discardReview()
    closePopup()
    for context in contexts.values { try? controller.unload(context) }
    contexts.removeAll()
    for tab in tabs.values { tab.retire() }
    tabs.removeAll()
    activeTab = nil
  }

  func prepareStoreInstall(_ text: String) async {
    guard running, !busy, updateCheck == nil, review == nil, browser?.isPrivateSelection == false
    else { return }
    guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      let listing = ChromeWebStoreListing(url: url)
    else {
      error = "Enter an HTTPS Chrome Web Store listing URL."
      return
    }
    guard !items.contains(where: { $0.id == listing.id }) else {
      error = "This extension is already installed in this profile."
      return
    }
    busy = true
    error = nil
    defer { busy = false }
    let staging = directory.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
    do {
      let package = try await ChromeStoreFetcher().fetch(listing)
      try Task.checkCancellation()
      guard running, browser?.isPrivateSelection == false else { throw Failure.inactive }
      try files.createDirectory(
        at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let resources = staging.appendingPathComponent("Resources", isDirectory: true)
      try await Task.detached(priority: .userInitiated) { try package.extract(to: resources) }.value
      var candidate = try await inspect(resources, id: listing.id, staging: staging)
      candidate.item.keyHash = package.developerKeyHash
      try Task.checkCancellation()
      guard running, browser?.isPrivateSelection == false else { throw Failure.inactive }
      review = candidate
    } catch ChromeStoreFetcher.Failure.noPackageAvailable {
      if running {
        error = "Chrome Web Store did not offer an installable package for this listing."
      }
    } catch {
      try? files.removeItem(at: staging)
      if running { self.error = "Sight could not download, verify, or read this extension." }
    }
  }

  #if DEBUG
    func prepareDeveloperInstall() async {
      guard running, !busy, updateCheck == nil, review == nil, browser?.isPrivateSelection == false
      else { return }
      let picker = NSOpenPanel()
      picker.canChooseDirectories = true
      picker.canChooseFiles = false
      picker.prompt = "Review Unpacked Extension"
      guard picker.runModal() == .OK, let folder = picker.url else { return }
      await prepareDeveloperInstall(from: folder)
    }

    func prepareDeveloperInstall(from folder: URL) async {
      guard running, !busy, updateCheck == nil, review == nil, browser?.isPrivateSelection == false
      else { return }
      busy = true
      error = nil
      defer { busy = false }
      do {
        let candidate = try await inspect(folder, id: UUID().uuidString, staging: nil)
        try Task.checkCancellation()
        guard running, browser?.isPrivateSelection == false else { return }
        review = candidate
      } catch {
        self.error = "Sight could not read this unpacked Manifest V3 extension."
      }
    }
  #endif

  func discardReview() {
    if let folder = review?.directory { try? files.removeItem(at: folder) }
    review = nil
  }

  /// Checks one Store installation on request, without replacing the live package.
  func checkForUpdate(
    _ id: String,
    fetch:
      @escaping @MainActor @Sendable (ChromeWebStoreListing, Data?) async throws -> VerifiedCRX = {
        try await ChromeStoreFetcher().fetch($0, developerKeyHash: $1)
      }
  ) async {
    guard running, !busy, updateCheck == nil, review == nil, browser?.isPrivateSelection == false,
      let item = items.first(where: { $0.id == id && !$0.developer && $0.enabled }),
      let url = URL(string: "https://chromewebstore.google.com/detail/\(id)"),
      let listing = ChromeWebStoreListing(url: url)
    else { return }
    let token = UUID()
    let download = Task { try await fetch(listing, item.keyHash) }
    updateCheck = (id, token, download)
    error = nil
    updateStatus = nil
    let packageID = UUID()
    let staged = packageFolder(packageID, for: item)
    var keep = false
    defer {
      download.cancel()
      if !keep { try? files.removeItem(at: staged) }
      if updateCheck?.token == token { updateCheck = nil }
    }
    do {
      let installed = try manifest(at: resources(for: item))
      let package = try await withTaskCancellationHandler {
        try await download.value
      } onCancel: {
        download.cancel()
      }
      try validateCheck(token)
      guard item.keyHash == nil || item.keyHash == package.developerKeyHash else {
        throw VerifiedCRX.Rejection.identityMismatch
      }
      try files.createDirectory(
        at: staged, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      let resources = staged.appendingPathComponent("Resources", isDirectory: true)
      try await Task.detached(priority: .userInitiated) { try package.extract(to: resources) }.value
      try validateCheck(token)
      let offered = try manifest(at: resources)
      guard let order = ExtensionUpdateManifest.compare(offered.version, to: installed.version)
      else { throw Failure.unsupportedManifest }
      if order == .orderedAscending { throw Failure.downgrade }
      if order == .orderedSame, item.keyHash != nil {
        updateStatus = "This extension is already up to date."
        return
      }
      var candidate = try await inspect(resources, id: id, staging: staged)
      try validateCheck(token)
      candidate.item.keyHash = package.developerKeyHash
      candidate.item.packageID = packageID
      candidate.replacingVersion = installed.version
      candidate.offeredVersion = offered.version
      candidate.additions = offered.additions(over: installed)
      if let grants = item.grantedCapabilities {
        let restoredGrants = Set(candidate.item.permissions).intersection(item.permissions)
          .subtracting(grants)
        candidate.additions += restoredGrants.sorted().map { "Restore capability: \($0)" }
      }
      candidate.reenrolling = item.keyHash == nil
      review = candidate
      keep = true
    } catch  where updateCheck?.token != token || Task.isCancelled {
      return
    } catch ChromeStoreFetcher.Failure.noPackageAvailable {
      updateStatus = "The Chrome Web Store did not offer a package."
    } catch Failure.downgrade {
      error = "Sight rejected an older extension version."
    } catch {
      self.error = "Sight could not verify or read this extension update."
    }
  }

  /// Restores the single previously approved package without restoring old grants.
  func rollBack(_ id: String) async {
    guard running, !busy, updateCheck == nil, review == nil, browser?.isPrivateSelection == false,
      let index = items.firstIndex(where: { $0.id == id && $0.enabled }),
      let previous = items[index].previous, previous.keyHash == items[index].keyHash
    else { return }
    let current = items[index]
    busy = true
    error = nil
    updateStatus = nil
    defer { busy = false }
    do {
      var replacement = Item(
        id: id, name: previous.name, version: previous.version, permissions: previous.permissions,
        requestedHosts: previous.requestedHosts, developer: false, keyHash: previous.keyHash,
        packageID: previous.packageID, packageVersion: previous.packageVersion)
      let webExtension = try await readInstalled(replacement)
      guard running, browser?.isPrivateSelection == false else { return }
      if replacement.packageVersion == nil { replacement.packageVersion = webExtension.version }
      let currentGrants = current.grantedCapabilities ?? current.permissions
      replacement.grantedCapabilities = previous.permissions.filter(currentGrants.contains)
      replacement.sites = retainedSites(from: current, for: replacement, in: webExtension)
      try activate(replacement, using: webExtension, at: index)
      prunePackages(for: replacement)
    } catch {
      if running { self.error = "Sight could not restore the previous extension version." }
    }
  }

  private func validateCheck(_ token: UUID) throws {
    try Task.checkCancellation()
    guard running, updateCheck?.token == token, browser?.isPrivateSelection == false else {
      throw Failure.inactive
    }
  }

  private func cancelUpdateCheck() {
    updateCheck?.download.cancel()
    updateCheck = nil
  }

  private func invalidateUpdate(for id: String) {
    if updateCheck?.id == id { cancelUpdateCheck() }
    if review?.replacingVersion != nil, review?.item.id == id { discardReview() }
  }

  private func activate(_ replacement: Item, using webExtension: WKWebExtension, at index: Int)
    throws
  {
    let id = replacement.id
    closePopup()
    let old = contexts[id]
    if let old { try controller.unload(old) }
    contexts[id] = nil
    do {
      try load(replacement, using: webExtension)
      try write(replacement, to: installedFolder(replacement))
    } catch {
      if let context = contexts.removeValue(forKey: id) { try? controller.unload(context) }
      if let old {
        do {
          try controller.load(old)
          contexts[id] = old
        } catch {
          browser?.refreshExtensionPages()
        }
      }
      throw error
    }
    items[index] = replacement
    browser?.refreshExtensionPages()
  }

  func approve() async {
    guard running, !busy, browser?.isPrivateSelection == false, let candidate = review else {
      return
    }
    busy = true
    review = nil
    error = nil
    defer { busy = false }
    let item = candidate.item
    if candidate.replacingVersion != nil {
      defer {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
          prunePackages(for: items[index])
        }
      }
      do {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
          throw Failure.inactive
        }
        let current = items[index]
        var replacement = item
        replacement.enabled = current.enabled
        replacement.sites =
          candidate.reenrolling
          ? [] : retainedSites(from: current, for: replacement, in: candidate.webExtension)
        if !candidate.reenrolling, contexts[current.id] != nil {
          replacement.previous = Package(current)
        }
        try activate(replacement, using: candidate.webExtension, at: index)
      } catch {
        self.error = "Sight could not activate the update. The previous version was kept."
      }
      return
    }
    if let staging = candidate.directory {
      let destination = installedFolder(item)
      var moved = false
      do {
        try write(item, to: staging)
        try files.moveItem(at: staging, to: destination)
        moved = true
        try await loadInstalled(item)
        items.append(item)
      } catch {
        try? files.removeItem(at: moved ? destination : staging)
        if running { self.error = "Sight could not activate this verified extension." }
      }
      return
    }
    do {
      try load(item, using: candidate.webExtension)
      developerExtensions[item.id] = candidate.webExtension
      items.append(item)
    } catch {
      self.error = "Sight could not activate this unpacked extension."
    }
  }

  func setEnabled(_ enabled: Bool, for id: String) async {
    guard running, !busy, browser?.ready == true, browser?.isPrivateSelection == false,
      let index = items.firstIndex(where: { $0.id == id && $0.enabled != enabled })
    else { return }
    invalidateUpdate(for: id)
    busy = true
    error = nil
    defer { busy = false }
    var item = items[index]
    item.enabled = enabled
    do {
      if enabled {
        if item.developer {
          guard let webExtension = developerExtensions[id] else {
            throw Failure.unsupportedManifest
          }
          try load(item, using: webExtension)
        } else {
          try await loadInstalled(item)
          do { try write(item, to: installedFolder(item)) } catch {
            if let context = contexts.removeValue(forKey: id) { try? controller.unload(context) }
            throw error
          }
        }
      } else {
        closePopup()
        let context = contexts[id]
        if let context { try controller.unload(context) }
        do {
          if !item.developer { try write(item, to: installedFolder(item)) }
        } catch {
          if let context { try? controller.load(context) }
          throw error
        }
        contexts[id] = nil
      }
      items[index] = item
      browser?.refreshExtensionPages()
    } catch {
      if running { self.error = "Sight could not change this extension’s enabled state." }
    }
  }

  func remove(_ id: String) async {
    guard running, !busy, browser?.isPrivateSelection == false else { return }
    invalidateUpdate(for: id)
    await setEnabled(false, for: id)
    guard running, browser?.isPrivateSelection == false,
      let index = items.firstIndex(where: { $0.id == id && !$0.enabled })
    else {
      return
    }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let item = items[index]
      let webExtension: WKWebExtension?
      if let developer = developerExtensions[id] {
        webExtension = developer
      } else {
        webExtension = try? await readInstalled(item)
      }
      if let webExtension {
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = item.id
        let types = WKWebExtensionController.allExtensionDataTypes
        if let record = await controller.dataRecord(ofTypes: types, for: context) {
          await controller.removeData(ofTypes: types, from: [record])
        }
      }
      guard running else { return }
      if !item.developer { try files.removeItem(at: installedFolder(item)) }
      items.remove(at: index)
      developerExtensions[id] = nil
      browser?.discardUninstalledExtensionPages(host: extensionPageHost(for: id))
    } catch {
      self.error = "Sight disabled the extension but could not remove its files."
    }
  }

  func canAllow(_ id: String, on url: URL?) -> Bool {
    guard let context = contexts[id], let url, let key = addressKey(url) else { return false }
    let activeTab = context.grantedPermissions.keys.contains { $0.rawValue == "activeTab" }
    return sitePattern(key, in: context.webExtension, activeTab: activeTab) != nil
  }

  func siteIsAllowed(_ item: Item, on url: URL?) -> Bool {
    guard let url, let key = addressKey(url), item.sites.contains(key) else { return false }
    return canAllow(item.id, on: url)
  }

  func setSite(_ allowed: Bool, for id: String, url: URL?) {
    guard running, !busy, browser?.isPrivateSelection == false,
      let index = items.firstIndex(where: { $0.id == id }),
      let url, let key = addressKey(url),
      !allowed
        || (browser?.status.isLoading == false
          && browser?.status.committedURL.flatMap(addressKey) == key
          && canAllow(id, on: browser?.status.committedURL))
    else { return }
    if !allowed { invalidateUpdate(for: id) }
    var item = items[index]
    if allowed { item.sites.insert(key) } else { item.sites.remove(key) }
    do {
      if !item.developer { try write(item, to: installedFolder(item)) }
      if let context = contexts[id] {
        context.grantedPermissionMatchPatterns = siteGrants(item, in: context.webExtension)
      }
      items[index] = item
      if !allowed { closePopup() }
    } catch {
      self.error = "Sight could not save this site permission."
    }
  }

  func hasAction(_ id: String) -> Bool {
    contexts[id]?.action(for: activeTab) != nil
  }

  func runAction(_ id: String, anchoredAt view: NSView) {
    guard running, let tab = activeTab, let context = contexts[id],
      browser?.isPrivateSelection == false
    else { return }
    closePopup()
    popupAnchor = view
    let issued = Date.now
    popupRequest = (id, tab.id, issued)
    context.performAction(for: tab)
    // An action may handle the click without asking WebKit for a popup.
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(5))
      guard let self, self.popupRequest?.time == issued else { return }
      self.closePopup()
    }
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
    for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void
  ) {
    guard running, let request = popupRequest, activeTab?.id == request.tab,
      contexts[request.id] === context, Date().timeIntervalSince(request.time) < 5,
      let anchor = popupAnchor, anchor.window != nil, let popover = action.popupPopover
    else {
      completionHandler(Failure.noPopup)
      return
    }
    popupRequest = nil
    popup = popover
    NotificationCenter.default.addObserver(
      self, selector: #selector(popupDidClose(_:)), name: NSPopover.didCloseNotification, object: popover)
    popover.behavior = .transient
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    completionHandler(nil)
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext
  ) -> [any WKWebExtensionWindow] { running ? [self] : [] }

  func webExtensionController(
    _ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext
  ) -> (any WKWebExtensionWindow)? { running ? self : nil }

  func webExtensionController(
    _ controller: WKWebExtensionController,
    openNewTabUsing configuration: WKWebExtension.TabConfiguration,
    for context: WKWebExtensionContext,
    completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void
  ) {
    guard configuration.window == nil || configuration.window === self,
      let tab = openTab(configuration.url, active: configuration.shouldBeActive, for: context)
    else {
      completionHandler(nil, Failure.tabUnavailable)
      return
    }
    completionHandler(tab, nil)
  }

  func webExtensionController(
    _ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext,
    completionHandler: @escaping (Error?) -> Void
  ) {
    guard let url = context.optionsPageURL, self.controller.extensionContext(for: url) === context,
      openTab(url, active: true, for: context) != nil
    else {
      completionHandler(Failure.tabUnavailable)
      return
    }
    completionHandler(nil)
  }

  private func openTab(
    _ url: URL?, active: Bool, for context: WKWebExtensionContext
  ) -> ExtensionTab? {
    guard running, contexts.values.contains(where: { $0 === context }), let browser else {
      return nil
    }
    let pageContext: WKWebExtensionContext?
    if let url, !AddressIntent.allowsNavigation(to: url) {
      guard self.pageContext(for: url) === context
      else { return nil }
      pageContext = context
    } else {
      pageContext = nil
    }
    guard let id = browser.openExtensionTab(url: url, active: active, context: pageContext) else {
      return nil
    }
    return tabs[id]
  }

  func pageContext(for url: URL) -> WKWebExtensionContext? {
    guard url.user == nil, url.password == nil,
      let context = controller.extensionContext(for: url), context.isLoaded,
      contexts.values.contains(where: { $0 === context })
    else { return nil }
    let base = context.baseURL
    return url.scheme == base.scheme && url.host == base.host && url.port == base.port
      ? context : nil
  }

  func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
    regularTabs.compactMap { tabs[$0.id] }
  }

  func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }

  func syncTabs() {
    guard running, let browser else { return }
    let ids = Set(regularTabs.map(\.id))
    for id in tabs.keys.filter({ !ids.contains($0) }) {
      if let tab = tabs.removeValue(forKey: id) {
        tab.retire()
        controller.didCloseTab(tab, windowIsClosing: false)
      }
    }
    for id in ids where tabs[id] == nil {
      let tab = ExtensionTab(id: id, browser: browser, window: self)
      tabs[id] = tab
      controller.didOpenTab(tab)
    }
    let selected = browser.session.selectedID.flatMap { tabs[$0] }
    if browser.isPrivateSelection {
      cancelUpdateCheck()
      if review?.replacingVersion != nil { discardReview() }
    }
    if activeTab !== selected {
      closePopup()
      if browser.isPrivateSelection { discardReview() }
      let previous = activeTab
      activeTab = selected
      if let selected { controller.didActivateTab(selected, previousActiveTab: previous) }
    }
  }

  private var regularTabs: [BrowserTab] {
    browser?.session.spaces.flatMap(\.tabs).filter { !$0.isPrivate && !$0.isLocalDocument } ?? []
  }

  @objc private func popupDidClose(_ notice: Notification) {
    guard let closed = notice.object as? NSPopover, closed === popup else { return }
    NotificationCenter.default.removeObserver(self, name: NSPopover.didCloseNotification, object: closed)
    popup = nil
    popupAnchor = nil
  }

  private func closePopup() {
    if let popup {
      NotificationCenter.default.removeObserver(self, name: NSPopover.didCloseNotification, object: popup)
      popup.close()
    }
    popup = nil
    popupRequest = nil
    popupAnchor = nil
  }

  private func addressKey(_ url: URL) -> String? {
    guard AddressIntent.allowsNavigation(to: url), let scheme = url.scheme, let host = url.host
    else { return nil }
    var components = URLComponents()
    components.scheme = scheme.lowercased()
    components.host = host.lowercased()
    return components.string
  }

  /// WebKit can treat a content-script grant as host-wide. Issue only grants that
  /// the package and the user both authorize for the entire scheme and host.
  private func sitePattern(_ key: String, in webExtension: WKWebExtension, activeTab: Bool)
    -> WKWebExtension.MatchPattern?
  {
    guard let url = URL(string: key), addressKey(url) == key,
      let scheme = url.scheme, let host = url.host, !host.contains("*")
    else { return nil }
    let requested = webExtension.requestedPermissionMatchPatterns
      .union(webExtension.optionalPermissionMatchPatterns)
      .filter { $0.matches(url, options: [.ignorePaths]) }
    guard
      requested.contains(where: { $0.matchesAllURLs || $0.path == "/*" })
        || (requested.isEmpty && activeTab)
    else { return nil }
    return try? WKWebExtension.MatchPattern(scheme: scheme, host: host, path: "/*")
  }

  private func siteGrants(_ item: Item, in webExtension: WKWebExtension)
    -> [WKWebExtension.MatchPattern: Date]
  {
    Dictionary(
      item.sites.compactMap { site in
        sitePattern(site, in: webExtension, activeTab: item.grantsActiveTab).map {
          ($0, Date.distantFuture)
        }
      }, uniquingKeysWith: { first, _ in first })
  }

  private func inspect(_ resources: URL, id: String, staging: URL?) async throws -> Review {
    let webExtension = try await WKWebExtension(resourceBaseURL: resources)
    guard webExtension.manifestVersion == 3,
      let name = webExtension.displayName, let version = webExtension.displayVersion,
      let packageVersion = webExtension.version
    else { throw Failure.unsupportedManifest }
    let permissions = webExtension.requestedPermissions.map(\.rawValue).sorted()
    let hosts = requestedHosts(webExtension)
    let item = Item(
      id: id, name: name, version: version, permissions: permissions,
      requestedHosts: hosts, developer: staging == nil, packageVersion: packageVersion)
    return Review(item: item, hosts: hosts, webExtension: webExtension, directory: staging)
  }

  private func installedFolder(_ item: Item) -> URL {
    directory.appendingPathComponent(item.id, isDirectory: true)
  }

  private func packageFolder(_ id: UUID, for item: Item) -> URL {
    installedFolder(item).appendingPathComponent(".package-\(id.uuidString)", isDirectory: true)
  }

  private func resources(for item: Item) -> URL {
    let root = item.packageID.map { packageFolder($0, for: item) } ?? installedFolder(item)
    return root.appendingPathComponent("Resources", isDirectory: true)
  }

  private func manifest(at resources: URL) throws -> ExtensionUpdateManifest {
    try JSONDecoder().decode(
      ExtensionUpdateManifest.self,
      from: Data(contentsOf: resources.appendingPathComponent("manifest.json")))
  }

  private func prunePackages(for item: Item) {
    let folders = [item.packageID, item.previous?.packageID].compactMap { $0 }.map {
      packageFolder($0, for: item).lastPathComponent
    }
    let legacy = item.packageID == nil || (item.previous != nil && item.previous?.packageID == nil)
    let children = try? files.contentsOfDirectory(
      at: installedFolder(item), includingPropertiesForKeys: nil)
    for child in children ?? [] {
      let name = child.lastPathComponent
      if (name.hasPrefix(".package-") && !folders.contains(name))
        || (name == "Resources" && !legacy)
      {
        try? files.removeItem(at: child)
      }
    }
  }

  private func retainedSites(
    from current: Item, for replacement: Item, in webExtension: WKWebExtension
  ) -> Set<String> {
    guard let currentExtension = contexts[current.id]?.webExtension else { return [] }
    return current.sites.filter { site in
      guard sitePattern(site, in: currentExtension, activeTab: current.grantsActiveTab) != nil
      else { return false }
      // A removed host declaration cannot turn into a permanent activeTab grant.
      let keepActiveTabFallback =
        current.grantsActiveTab && replacement.grantsActiveTab
        && sitePattern(site, in: currentExtension, activeTab: false) == nil
      return sitePattern(site, in: webExtension, activeTab: keepActiveTabFallback) != nil
    }
  }

  private func requestedHosts(_ webExtension: WKWebExtension) -> [String] {
    webExtension.requestedPermissionMatchPatterns
      .union(webExtension.optionalPermissionMatchPatterns).map(\.string).sorted()
  }

  private func write(_ item: Item, to folder: URL) throws {
    try JSONEncoder().encode(item).write(
      to: folder.appendingPathComponent("install.json"),
      options: .atomic)
  }

  private func loadInstalled(_ item: Item) async throws {
    try load(item, using: await readInstalled(item))
  }

  private func readInstalled(_ item: Item) async throws -> WKWebExtension {
    try await WKWebExtension(resourceBaseURL: resources(for: item))
  }

  private func load(_ item: Item, using webExtension: WKWebExtension) throws {
    guard running, contexts[item.id] == nil, webExtension.manifestVersion == 3,
      webExtension.displayVersion == item.version,
      webExtension.version == item.packageVersion,
      webExtension.requestedPermissions.map(\.rawValue).sorted() == item.permissions,
      requestedHosts(webExtension) == item.requestedHosts
    else { throw Failure.unsupportedManifest }
    let context = WKWebExtensionContext(for: webExtension)
    context.uniqueIdentifier = item.id
    let host = extensionPageHost(for: item.id)
    guard let baseURL = URL(string: "webkit-extension://\(host)/") else {
      throw Failure.unsupportedManifest
    }
    context.baseURL = baseURL
    context.hasAccessToPrivateData = false
    context.grantedPermissionMatchPatterns = siteGrants(item, in: webExtension)
    context.grantedPermissions = Dictionary(
      uniqueKeysWithValues: (item.grantedCapabilities ?? item.permissions)
        .filter(item.permissions.contains)
        .map { (WKWebExtension.Permission(rawValue: $0), Date.distantFuture) })
    try controller.load(context)
    contexts[item.id] = context
  }

  private func extensionPageHost(for id: String) -> String {
    "\(id.lowercased()).\(profileNamespace.uuidString.lowercased())"
  }
}

@MainActor
private final class ExtensionTab: NSObject, WKWebExtensionTab {
  let id: UUID
  private weak var browser: BrowserController?
  private weak var owner: ExtensionManager?

  init(id: UUID, browser: BrowserController, window: ExtensionManager) {
    self.id = id
    self.browser = browser
    owner = window
  }

  /// A retired wrapper must not resolve metadata through an ID reused for a local document.
  func retire() {
    browser = nil
    owner = nil
  }

  func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
  func webView(for context: WKWebExtensionContext) -> WKWebView? { browser?.extensionPage(id) }
  func url(for context: WKWebExtensionContext) -> URL? { browser?.session.tab(id)?.url }
  func title(for context: WKWebExtensionContext) -> String? { browser?.session.tab(id)?.title }
  func isSelected(for context: WKWebExtensionContext) -> Bool { browser?.session.selectedID == id }
  func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { false }
}
