// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation
import SightCore
import WebKit
import os
#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF
#endif

/// Coordinates one window. The selected page is realized on demand, not while decoding a session.
@MainActor
@Observable
final class BrowserController {
  struct Profile: Codable, Identifiable {
    let id: UUID?
    let name: String
  }

  enum LibraryPanel: String, Identifiable {
    case history = "History"
    case bookmarks = "Bookmarks"
    case readingList = "Reading List"

    var id: Self { self }
  }

  struct PageState {
    var committedURL: URL?
    var isLoading = false
    var error: String?
    var extensionPageUnavailable = false
    // A layout transition can require a fresh mount even when this tab stayed selected.
    var attachmentRevision = 0
  }

  private static let signposter = OSSignposter(
    subsystem: "com.sightbrowser.Sight", category: "Session")
  var sessionDirectory: URL { deviceStorage.directory }
  let deviceStorage: DeviceProfileStorage
  let windowID: UUID?
  @ObservationIgnored var initialDragFrame: NSRect?
  weak var windowRoster: BrowserWindows?
  weak var browserWindow: NSWindow?
  private var paletteTextRevision = 0
  var didRestoreProfile: (() -> Void)?
  private var switchingProfile: Task<Void, Never>?
  var workspaceDidChange: ((_ checkOtherProfiles: Bool) -> Void)?
  var appearance: BrowserAppearance { deviceStorage.appearance }
  private(set) var sitePreferences: ProfileSitePreferences
  private var trackerRules: WKContentRuleList?
  private var privateTrackerEnabled = true
  private var privatePaletteExceptions: Set<String> = []
  var trackerProtectionUnavailable: Bool { ready && trackerRules == nil }
  var trackerExceptionsUnavailable: Bool {
    ready && !isPrivateSelection && trackerRules != nil && sitePreferences.rules == nil && sitePreferences.pendingRules == nil
  }
  private(set) var palette: CommandPalette?
  @ObservationIgnored private var recentIDsByProfile: [UUID?: [UUID]] = [:]
  private var recentTabIDs: [UUID] {
    get { recentIDsByProfile[profile.id] ?? [] }
    set { recentIDsByProfile[profile.id] = newValue }
  }
  private(set) var recentTabGesture: RecentTabGesture?
  var profileDefaults: UserDefaults { deviceStorage.defaults }
  private var profileGeneration = 0
  private var store: SessionStore
  private let saveOverride: ((BrowserSession) async throws -> Void)?
  private let enableExtensions: Bool
  private let extensionControllerForProfile: ((UUID?) -> WKWebExtensionController?)?
  private var regularDataStore: WKWebsiteDataStore = .default()
  private var regularExtensionController: WKWebExtensionController?
  let downloads: DownloadCenter
  private(set) var extensions: ExtensionManager?
  private var synchronizingProfile = false
  var profiles: [Profile] { deviceStorage.profiles }
  private var selectedProfile: Profile
  var profile: Profile { profiles.first { $0.id == selectedProfile.id } ?? selectedProfile }
  private(set) var profileLibrary: ProfileLibrary
  var library: BrowsingLibrary { profileLibrary.pages }
  var libraryWarning: String? { profileLibrary.warning }
  var libraryPanel: LibraryPanel?
  private(set) var diskCleanup: DiskCleanup?
  private(set) var memoryCleanup: MemoryCleanup?
  private(set) var floatingVideoTabID: UUID?
  private(set) var floatingVideoMessage: String?
  private var preparingVideoIn: UUID?
  private var videoRequestValid = false
  private(set) var peek: LinkPeek?
  private var videoPanel: FloatingVideoPanel?
  private weak var videoSourceWindow: NSWindow?
  @ObservationIgnored private weak var pendingPaneFocus: NSView?
  // Only released regular tabs have a snapshot. Switching profiles discards it.
  private var releasedPages: [UUID: (state: Any, zoom: CGFloat, scroll: CGPoint?, url: URL)] = [:]
  var showsDownloads = false
  private(set) var findRequest = 0
  private(set) var findDocumentRevision = 0
  @ObservationIgnored private weak var findOwner: (any PageFinding)?
  @ObservationIgnored private var findSequence = 0
  private(set) var session = BrowserSession()
  private(set) var ready = false
  private(set) var sessionWarning: String?
  private(set) var focusRequest = 0
  private(set) var addressSubmission = 0
  var addressText = ""
  var addressIsFocused = false {
    didSet { if addressIsFocused { pendingPaneFocus = nil } }
  }
  private var allowsWrites = true
  private(set) var profileSessions: ProfileWindowSessions
  private var pendingWrite: Task<Void, Never>? {
    get { profileSessions.pendingWrite }
    set { profileSessions.pendingWrite = newValue }
  }
  private var pendingDataRemoval: Task<Void, Never>?
  var savingBookmarkImport: Bool { profileLibrary.importing }
  @ObservationIgnored private var transferEvents: [(PageOwner, NavigationChange)]?
  @ObservationIgnored private(set) var transferring: Task<Bool, Never>?
  private var pages: [UUID: any NavigationPage] = [:]
  #if DEBUG && SIGHT_CHROMIUM_STUDY
  private var chromiumRegularContext: SightCEFContext?
  private var chromiumPrivateContext: SightCEFContext?
  #endif
  private var documents: [UUID: any LocalDocument] = [:]
  private var documentReads: [UUID: Task<LocalDocumentFile.Contents, Error>] = [:]
  var documentOpenError: String?
  private var pageState: [UUID: PageState] = [:]
  private var privateDataStore: WKWebsiteDataStore?
  private var pendingExternalLinks: [(url: URL, isPrivate: Bool)] = []

  convenience init(
    store: SessionStore? = nil, sessionDirectory: URL? = nil,
    profileDefaults: UserDefaults? = nil, downloads: DownloadCenter? = nil,
    extensionControllerForProfile: ((UUID?) -> WKWebExtensionController?)? = nil,
    enableExtensions: Bool = false,
    trackerProtection: TrackerProtection? = nil,
    saveSession: ((BrowserSession) async throws -> Void)? = nil
  ) {
    let storage = DeviceProfileStorage(directory: sessionDirectory ?? Self.defaultSessionDirectory(),
                                       defaultSession: store, defaults: profileDefaults, trackerProtection: trackerProtection)
    self.init(deviceStorage: storage, windowID: nil, downloads: downloads,
              extensionControllerForProfile: extensionControllerForProfile, enableExtensions: enableExtensions,
              saveSession: saveSession)
  }

  init(
    deviceStorage: DeviceProfileStorage, windowID: UUID?, profile: Profile = Profile(id: nil, name: "Default"),
    downloads: DownloadCenter? = nil,
    extensionControllerForProfile: ((UUID?) -> WKWebExtensionController?)? = nil,
    enableExtensions: Bool = false,
    saveSession: ((BrowserSession) async throws -> Void)? = nil
  ) {
    self.deviceStorage = deviceStorage
    self.windowID = windowID
    self.selectedProfile = profile
    sitePreferences = deviceStorage.openSitePreferences(for: profile.id)
    let local = deviceStorage.stores(for: profile.id)
    self.store = local.session
    self.downloads = downloads ?? DownloadCenter()
    self.profileSessions = deviceStorage.openSessions(for: profile.id)
    self.profileLibrary = deviceStorage.openLibrary(for: profile.id)
    saveOverride = saveSession
    self.extensionControllerForProfile = extensionControllerForProfile
    self.enableExtensions = enableExtensions
    regularExtensionController = extensionControllerForProfile?(profile.id)
    if let id = profile.id { regularDataStore = WKWebsiteDataStore(forIdentifier: id) }
    deviceStorage.windows.add(self)
  }

  func page(for id: UUID) -> PageDriver? { pages[id] as? PageDriver }
  func audioControl(for id: UUID) -> (any PageAudioMuting)? {
    guard ready, documents[id] == nil else { return nil }
    return pages[id] as? any PageAudioMuting
  }
  func document(for id: UUID) -> (any LocalDocument)? { documents[id] }
  func displayedView(for id: UUID) -> NSView? { documents[id]?.webView ?? pages[id]?.contentView }
  var selectedDisplayedView: NSView? { session.selectedID.flatMap(displayedView(for:)) }
  var canFind: Bool { selectedDisplayedView is any PageFinding }
  var zoomTarget: (any PageZooming)? { selectedDisplayedView as? any PageZooming }
  func status(for id: UUID) -> PageState { pageState[id] ?? PageState() }

  var selectedNavigationPage: (any NavigationPage)? { session.selectedID.flatMap { pages[$0] } }
  var selectedPage: PageDriver? { selectedNavigationPage as? PageDriver }
  var isPrivateSelection: Bool { session.selectedID.flatMap(session.tab)?.isPrivate == true }
  var status: PageState { session.selectedID.flatMap { pageState[$0] } ?? PageState() }
  var canPrint: Bool {
    ready && (session.selectedID.flatMap(document(for:)) != nil || (selectedPage != nil && status.committedURL != nil))
  }

  var canToggleReader: Bool {
    ready && !status.isLoading && status.committedURL != nil && selectedPage?.canReadArticle == true
  }

  var trackerProtectionEnabled: Bool {
    isPrivateSelection ? privateTrackerEnabled : sitePreferences.tracker.enabled
  }
  var trackerSiteHost: String? {
    guard ready, !isPrivateSelection, !status.isLoading, status.error == nil, let page = selectedPage,
      page.webView.url == status.committedURL, let url = status.committedURL,
      let host = WebOrigin(url)?.host, TrackerProtection.canRepresent(host: host) else { return nil }
    return host
  }
  var trackerSiteExcepted: Bool { trackerSiteHost.map(sitePreferences.tracker.exceptions.contains) ?? false }

  func setTrackerProtectionEnabled(_ enabled: Bool) {
    guard ready else { return }
    if isPrivateSelection {
      privateTrackerEnabled = enabled
      refreshTrackerProtection()
    } else {
      sitePreferences.setProtectionEnabled(enabled)
    }
  }

  func setTrackerSiteExcepted(_ excepted: Bool) {
    guard let host = trackerSiteHost else { return }
    sitePreferences.setTrackerException(excepted, host: host)
  }

  private func trackerRuleList(isPrivate: Bool) -> WKContentRuleList? {
    if isPrivate { return privateTrackerEnabled ? trackerRules : nil }
    // A failed exception compilation leaves the bundled protection in effect.
    return sitePreferences.tracker.enabled ? (sitePreferences.rules ?? trackerRules) : nil
  }

  func refreshTrackerProtection() {
    peek?.page.setTrackerRules(trackerRuleList(isPrivate: isPrivateSelection))
    for (id, page) in pages {
      (page as? PageDriver)?.setTrackerRules(trackerRuleList(isPrivate: session.tab(id)?.isPrivate == true))
    }
  }

  var paletteOrigin: String? { status.committedURL.flatMap(WebOrigin.init)?.displayName }
  var paletteExceptions: Set<String> {
    isPrivateSelection ? privatePaletteExceptions : sitePreferences.paletteExceptions
  }
  func setPaletteException(_ disabled: Bool, origin: String) {
    if isPrivateSelection {
      if disabled { privatePaletteExceptions.insert(origin) } else { privatePaletteExceptions.remove(origin) }
    } else {
      sitePreferences.setPaletteException(disabled, origin: origin)
    }
  }

  private func resetPrivateSitePreferences() {
    privatePaletteExceptions.removeAll()
    privateTrackerEnabled = true
  }

  var siteUsesPaletteKey: Bool { paletteOrigin.map(paletteExceptions.contains) ?? false }
  var canSavePalettePage: Bool {
    ready && profileLibrary.allowsWrites && !isPrivateSelection && !status.isLoading && status.error == nil && paletteOrigin != nil
  }

  func togglePalette() {
    guard ready, libraryPanel == nil, diskCleanup == nil, memoryCleanup == nil else { return }
    if palette != nil { dismissPalette(restoringFocus: true); return }
    cancelRecentTabSwitch()
    pendingPaneFocus = nil
    palette = CommandPalette(browser: self)
    palette?.observeOtherWindows()
    refreshPalette()
  }

  func dismissPalette(restoringFocus: Bool = false) {
    guard let palette else { return }
    palette.stop()
    self.palette = nil
    if restoringFocus {
      if let view = selectedDisplayedView { view.window?.makeFirstResponder(view) }
      else { focusRequest += 1 }
    }
  }

  func paletteWindowSnapshot(id: UUID, number: Int) -> PaletteSearch.Window {
    // WebKit supplies captured text asynchronously without changing the session.
    _ = paletteTextRevision
    return PaletteSearch.Window(id: id, number: number, session: session, text: pages.compactMapValues { $0.paletteText })
  }

  func refreshPalette() {
    guard let palette else { return }
    palette.rebuild(session: session, library: isPrivateSelection ? BrowsingLibrary() : library,
                    text: isPrivateSelection ? [:] : pages.compactMapValues { $0.paletteText })
  }

  func saveSelectedForReading() {
    guard canSavePalettePage, let url = status.committedURL else { return }
    profileLibrary.pages.saveForReading(url, title: session.selectedID.flatMap(session.tab)?.title, isPrivate: false)
    saveLibrary()
  }

  func toggleReader() {
    guard canToggleReader, let page = selectedPage else { return }
    if let id = session.selectedID { stopFloatingVideo(for: id) }
    Task { await page.reader.toggle(for: page) }
  }

  var exportablePageURL: URL? {
    guard ready, !status.isLoading, status.error == nil, let url = selectedPage?.settledWebURL,
      url == status.committedURL else { return nil }
    return url
  }

  func pageExportSource(_ format: PageExportSource.Format) -> PageExportSource? {
    guard let id = session.selectedID, let page = page(for: id), let url = exportablePageURL else { return nil }
    let generation = page.documentGeneration
    let title = (page.webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let name = isPrivateSelection ? "Private Page" : (title.isEmpty ? url.host ?? "Page" : title)
    let stem = DownloadCenter.safeName(name)
    let suffix = "." + format.rawValue
    let filename = stem.lowercased().hasSuffix(suffix) ? stem : stem + suffix
    let view = format == .pdf ? page.displayedView : page.webView
    return PageExportSource(format: format, suggestedFilename: filename) { [weak self, weak page, weak view] in
      guard let self, let page, ready, pages[id] === page, page.documentGeneration == generation,
        page.settledWebURL == url, status(for: id).error == nil, let view,
        format != .pdf || (page.displayedView === view && !view.isLoading) else { return nil }
      return view
    }
  }

  func printOperation() -> NSPrintOperation? {
    guard canPrint, let webView = selectedDisplayedView as? WKWebView,
      let info = NSPrintInfo.shared.copy() as? NSPrintInfo
    else { return nil }
    info.horizontalPagination = .fit
    info.isHorizontallyCentered = false
    let operation = webView.printOperation(with: info)
    operation.canSpawnSeparateThread = true
    operation.view?.frame = webView.bounds
    if isPrivateSelection { operation.jobTitle = "Private Page" }
    return operation
  }

  var realizedPageCount: Int { pages.count }
  var selectedIndex: Int? { session.tabs.firstIndex { $0.id == session.selectedID } }

  var origin: String {
    if let id = session.selectedID, session.tab(id)?.isLocalDocument == true { return "Local document" }
    guard let url = status.committedURL,
      let scheme = url.scheme?.lowercased(), let host = url.host
    else { return "No committed page" }
    let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(displayHost)\(port)"
  }

  func availableProfileName(_ name: String, renaming id: UUID? = nil) -> String? {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty,
      !profiles.contains(where: { $0.name == clean && (id == nil || $0.id != id) })
    else { return nil }
    return clean
  }

  func createProfile(_ name: String) async {
    guard ready, let clean = availableProfileName(name) else { return }
    let id = UUID()
    do { try registerProfile(id, name: clean) } catch { return }
    await selectProfile(id)
  }

  func renameProfile(_ id: UUID, to name: String) throws {
    guard ready, profile.id == id, let clean = availableProfileName(name, renaming: id),
      clean != profile.name else { return }
    try registerProfile(id, name: clean)
  }

  func moveCurrentProfile(earlier: Bool) throws {
    guard ready, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
    let neighbor = index + (earlier ? -1 : 1)
    guard profiles.indices.contains(neighbor) else { return }
    var updated = profiles
    updated.swapAt(index, neighbor)
    try deviceStorage.storeProfiles(updated)
  }

  var currentSharedProfile: SharedProfile {
    SharedProfile(id: profile.id, name: profile.name, session: session, library: library)
  }

  var canShareProfile: Bool {
    ready && allowsWrites && profileLibrary.allowsWrites && !savingBookmarkImport
  }

  /// Exchanges the active regular profile and acknowledges only records verified in both
  /// device-local stores. A concurrent edit or profile switch leaves the offer pending for retry.
  func synchronizeProfile(with folder: SharedProfileFolder, online: Bool = true) async throws -> Bool {
    guard canShareProfile, !synchronizingProfile
    else { return false }
    synchronizingProfile = true
    defer { synchronizingProfile = false }
    let input = currentSharedProfile
    let offered: SharedProfile
    var providerError: Error?
    do {
      offered = try await folder.prepare(input, online: online)
    } catch {
      guard let cached = try await folder.cachedProfile(for: input) else { throw error }
      offered = cached
      providerError = error
    }
    try Task.checkCancellation()
    guard ready, input == currentSharedProfile, try applySharedProfile(offered) else { return false }
    let sessionWrite = pendingWrite
    let libraryWrite = profileLibrary.pendingWrite
    let sessionStore = store
    let window = windowID
    let pages = profileLibrary.store
    let target = profile
    let receipt = Task {
      await sessionWrite?.value
      await libraryWrite?.value
      let saved: BrowserSession
      switch try await sessionStore.load(window: window, allowExtensionPages: true) {
      case .empty: saved = BrowserSession()
      case .restored(let restored): saved = restored
      case .recovered: return false
      }
      let durable = SharedProfile(id: target.id, name: target.name, session: saved, library: try await pages.load())
      guard durable == offered else { return false }
      if window != nil {
        let original = try await sessionStore.primarySpaces() ?? SpaceCatalog(BrowserSession())
        guard original == SpaceCatalog(saved) else { return false }
      }
      return try await folder.acknowledge(durable)
    }
    // A user may immediately undo a received edit. Save that action after the receipt so a
    // restart can distinguish the undo from a receive which never finished writing to disk.
    let barrier = Task { _ = await receipt.result }
    pendingWrite = barrier
    profileLibrary.pendingWrite = barrier
    let acknowledged = try await receipt.value
    if let providerError { throw providerError }
    return acknowledged
  }

  /// Applies a resolved catalog for the active profile. A folder reader retries while a
  /// profile switch or bookmark import owns the local stores.
  func applySharedProfile(_ shared: SharedProfile) throws -> Bool {
    guard canShareProfile, shared.id == profile.id else { return false }
    var workspace = session
    var savedPages = library
    try shared.apply(to: profile.id, session: &workspace, library: &savedPages)
    if let id = shared.id, shared.name != profile.name {
      try registerProfile(id, name: shared.name)
    }
    if workspace != session {
      adoptWorkspace(workspace)
      save()
    }
    if library != savedPages {
      profileLibrary.pages = savedPages
      saveLibrary()
    }
    refreshPalette()
    return true
  }

  private func adoptWorkspace(_ workspace: BrowserSession) {
    let previousSelection = session.selectedID
    cancelRecentTabSwitch()
    let live = Set(workspace.spaces.flatMap { $0.tabs.map(\.id) })
    recentTabIDs.removeAll { !live.contains($0) }
    session = workspace
    if session.selectedID != previousSelection { revealSelection() }
    else { extensions?.syncTabs() }
    refreshPalette()
  }

  /// Exchange an inactive profile without switching the running browser. A switch can
  /// interrupt provider I/O. Once local application starts, opening the profile drains it.
  func synchronizeInactiveProfile(
    _ id: UUID?, with folder: SharedProfileFolder, listing: SharedProfileFolder.Listing
  ) async throws -> Bool {
    guard ready, switchingProfile == nil, profile.id != id, deviceStorage.inactiveWrite == nil else { return false }
    if let live = deviceStorage.window(in: id) {
      return try await live.synchronizeProfile(with: folder)
    }
    let generation = profileGeneration
    func stillInactive() -> Bool {
      ready && generation == profileGeneration && deviceStorage.inactiveWrite == nil && deviceStorage.window(in: id) == nil
    }
    let known = profiles.first { $0.id == id }
    let discovered: SharedProfile?
    if known == nil, let id {
      discovered = try await folder.receiveNewProfile(id, from: listing)
      try Task.checkCancellation()
      guard stillInactive() else { return false }
    } else { discovered = nil }
    let local = deviceStorage.stores(for: id)
    let original = try await local.load()
    guard stillInactive() else { return false }
    let offered: SharedProfile
    if let discovered {
      offered = discovered
    } else if let known {
      offered = try await folder.prepare(original.shared(id: id, name: known.name), listing: listing)
    } else { return false }
    try Task.checkCancellation()
    guard stillInactive() else { return false }
    let commit = Task {
      guard try await local.save(offered, over: original) else { return false }
      if let id { try registerProfile(id, name: offered.name) }
      return try await folder.acknowledge(offered)
    }
    deviceStorage.inactiveWrite = commit
    defer { deviceStorage.inactiveWrite = nil }
    return try await commit.value
  }

  private func registerProfile(_ id: UUID, name: String) throws {
    var updated = profiles
    if let index = updated.firstIndex(where: { $0.id == id }) {
      guard updated[index].name != name else { return }
      updated[index] = Profile(id: id, name: name)
    } else {
      updated.append(Profile(id: id, name: name))
    }
    try deviceStorage.storeProfiles(updated)
  }

  func workspaceIndex() throws -> SharedWorkspaceIndex {
    try SharedWorkspaceIndex(profileOrder: profiles.map(\.id), appearance: appearance.settings)
  }

  /// A shared order can only organize profiles verified on this Mac. The selected
  /// profile and local session keep their identities as the menu changes order.
  func applyWorkspaceIndex(_ index: SharedWorkspaceIndex) throws -> SharedWorkspaceIndex {
    let current = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
    let ordered = Set(index.profileOrder)
    let updated = index.profileOrder.compactMap { current[$0] } + profiles.filter { !ordered.contains($0.id) }
    if updated.map(\.id) != profiles.map(\.id) { try deviceStorage.storeProfiles(updated) }
    if appearance.settings != index.appearance { appearance.settings = index.appearance }
    return try workspaceIndex()
  }

  func selectProfile(_ id: UUID?) async {
    guard ready, switchingProfile == nil, profile.id != id, let target = profiles.first(where: { $0.id == id })
    else { return }
    ready = false
    let change = Task { await switchToProfile(target) }
    switchingProfile = change
    await change.value
  }

  private func switchToProfile(_ target: Profile) async {
    defer { switchingProfile = nil }
    dismissPeek()
    let id = target.id
    endFloatingVideo()
    dismissPalette()
    closeDiskCleanup()
    closeMemoryCleanup()
    cancelRecentTabSwitch()
    profileGeneration += 1
    extensions?.stop()
    extensions = nil
    await flush()
    clearDocuments()
    closePages()
    releasedPages.removeAll()
    pageState.removeAll()
    privateDataStore = nil
    downloads.clear()
    let retained = Set(session.spaces.flatMap { $0.tabs.filter(\.isRestorable).map(\.id) })
    recentTabIDs.removeAll { !retained.contains($0) }
    session = BrowserSession()
    sessionWarning = nil
    libraryPanel = nil
    allowsWrites = true
    selectedProfile = target
    resetPrivateSitePreferences()
    sitePreferences = deviceStorage.openSitePreferences(for: id, excluding: self)
    regularExtensionController = extensionControllerForProfile?(id)
    regularDataStore = id.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
    let local = deviceStorage.stores(for: id)
    store = local.session
    profileSessions = deviceStorage.openSessions(for: id, excluding: self)
    profileLibrary = deviceStorage.openLibrary(for: id, excluding: self)
    await start(enteringProfile: true)
    if allowsWrites { didRestoreProfile?() }
  }

  /// Restores metadata and only wakes the selected page.
  func start() async { await start(enteringProfile: false) }

  private func start(enteringProfile: Bool) async {
    if let transferring { _ = await transferring.value; return }
    guard !ready else { return }
    _ = await deviceStorage.inactiveWrite?.result
    let interval = Self.signposter.beginInterval("RestoreWindow")
    defer { Self.signposter.endInterval("RestoreWindow", interval) }
    await pendingWrite?.value
    var originalCatalog: SpaceCatalog?
    do {
      switch try await restoreSession(enteringProfile: enteringProfile) {
      case .empty: break
      case .restored(let saved): session = saved
      case .recovered(let saved):
        session = saved
        allowsWrites = false
        sessionWarning =
          "Restored the previous session. Changes are not saved to protect the original files."
      }
      if allowsWrites, windowID != nil {
        originalCatalog = try await store.primarySpaces()
      }
    } catch {
      allowsWrites = false
      sessionWarning =
        "Sight could not read the saved session. The original files will not be changed."
    }
    await profileLibrary.load()
    if session.spaces.count == 1, session.tabs.isEmpty { session.open() }
    trackerRules = await deviceStorage.trackerProtection.prepare()
    await sitePreferences.prepareRules()
    if enableExtensions {
      let manager = await deviceStorage.openExtensions(for: self, dataStore: regularDataStore)
      extensions = manager
      await manager.restore()
    }
    if allowsWrites {
      let restored = SpaceCatalog(session)
      let current = profileSessions.catalog ?? originalCatalog ?? restored
      profileSessions.catalog = current
      if current != restored {
        current.apply(to: &session)
        enqueueSessionWrite()
      }
    }
    finishWorkspaceTransition(revealRestoredSelection: true)
    workspaceDidChange?(true)
  }

  private func restoreSession(enteringProfile: Bool) async throws -> SessionLoad {
    if windowID == nil { return try await store.openPrimaryWindow(allowExtensionPages: true) }
    do {
      return try await store.load(window: windowID, allowExtensionPages: true)
    } catch SessionStoreError.unknownWindow {
      // Only an explicit switch can create this window's first session in a profile.
      // Restoring a missing record must never silently replace it.
      guard enteringProfile, let windowID else { throw SessionStoreError.unknownWindow }
      let source: BrowserSession
      switch try await store.load(allowExtensionPages: true) {
      case .empty: source = BrowserSession()
      case .restored(let primary): source = primary
      case .recovered: throw SessionStoreError.corruptSnapshot
      }
      _ = try await store.createWindow(from: source, id: windowID)
      return try await store.load(window: windowID, allowExtensionPages: true)
    }
  }

  private func finishWorkspaceTransition(revealRestoredSelection: Bool = false) {
    ready = true
    let links = pendingExternalLinks
    pendingExternalLinks.removeAll()
    if links.isEmpty, revealRestoredSelection { revealSelection() }
    let restoredPrivate = isPrivateSelection
    for link in links {
      let isPrivate = link.isPrivate || restoredPrivate
      if let file = LocalDocumentFile(link.url) {
        showLocalDocument(file, isPrivate: isPrivate)
      } else {
        showExternalLink(link.url, isPrivate: isPrivate)
      }
    }
  }

  /// Receives already-formed web URLs from macOS. External input never becomes a search.
  func openExternalLink(_ url: URL) {
    guard AddressIntent.allowsNavigation(to: url) else { return }
    guard ready else {
      pendingExternalLinks.append((url, isPrivateSelection))
      return
    }
    showExternalLink(url, isPrivate: isPrivateSelection)
  }

  /// Native open events may carry either a chosen document or a web URL.
  func openDocumentOrLink(_ url: URL) {
    guard url.isFileURL else { openExternalLink(url); return }
    guard let file = LocalDocumentFile(url) else { return }
    guard ready else {
      pendingExternalLinks.append((url, isPrivateSelection))
      return
    }
    showLocalDocument(file, isPrivate: isPrivateSelection)
  }

  private func showLocalDocument(
    _ file: LocalDocumentFile, isPrivate: Bool, referencedByDocument: Bool = false, fragment: String? = nil
  ) {
    let reuseBlank = selectedNavigationPage == nil && addressText.isEmpty && session.activeSplit == nil
    let id = session.openLocalDocument(
      named: LocalFileDisplay.literal(file.url.lastPathComponent), isPrivate: isPrivate, reusingEmptyTab: reuseBlank)
    documentOpenError = nil
    addressIsFocused = false
    addressSubmission += 1
    revealSelection()
    if !isPrivate { save() }
    let focusAtOpen = focusRequest
    let read = Task.detached(priority: .userInitiated) {
      try file.read(referencedByDocument: referencedByDocument)
    }
    documentReads[id] = read
    Task { [weak self] in
      let result = await read.result
      _ = await self?.transferring?.value
      guard let self, documentReads[id] == read, session.tab(id)?.isLocalDocument == true else { return }
      documentReads[id] = nil
      switch result {
      case .success(let contents):
        let document = makeDocument(contents, file: file, tab: id, isPrivate: isPrivate, fragment: fragment)
        documents[id] = document
        if session.selectedID == id && focusRequest == focusAtOpen && !addressIsFocused && palette == nil {
          pendingPaneFocus = document.webView
        }
      case .failure(let error):
        let showError = ready && session.selectedID == id
        if ready { closeTab(id) } else { session.close(id) }
        guard showError else { return }
        documentOpenError = switch error {
        case LocalDocumentFile.ReadError.tooLarge:
          file.kind == .webArchive ? "Sight can open web archives up to 64 MiB." : "Sight can open Markdown documents up to 4 MiB."
        case let failure as WebArchiveContents.Failure: failure.localizedDescription
        case LocalDocumentFile.ReadError.invalidText: "This document needs to be saved as UTF-8 text."
        default: "Sight couldn’t read this document. Check its availability and open it again."
        }
      }
    }
  }

  private func makeDocument(
    _ contents: LocalDocumentFile.Contents, file: LocalDocumentFile, tab id: UUID, isPrivate: Bool, fragment: String?
  ) -> any LocalDocument {
    let openLink: (URL) -> Void = { [weak self] link in
      guard let self, ready, session.selectedID == id, documents[id] != nil,
        AddressIntent.allowsNavigation(to: link) else { return }
      showExternalLink(link, isPrivate: isPrivate)
    }
    switch contents {
    case .webArchive(let archive):
      return LocalWebArchiveDocument(fileURL: file.url, archive: archive, openLink: openLink)
    case .markdown(let text):
      let document = LocalMarkdownDocument(
        fileURL: file.url, source: text, openLink: openLink,
        approveImage: { [weak self] imageURL in
          await self?.approveReferencedFile(imageURL, from: id, using: MarkdownFileApproval.approveImage) == true
        },
        openDocumentLink: { [weak self] link in
          guard var parts = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return }
          let heading = parts.fragment
          parts.fragment = nil
          guard let url = parts.url, let file = LocalDocumentFile(url), file.kind == .markdown else { return }
          Task { [weak self] in
            guard let self, await approveReferencedFile(url, from: id, using: MarkdownFileApproval.approveDocument)
            else { return }
            showLocalDocument(file, isPrivate: isPrivate, referencedByDocument: true, fragment: heading)
          }
        })
      if let fragment { document.scrollToFragment(fragment) }
      return document
    }
  }

  private func approveReferencedFile(
    _ url: URL, from id: UUID, using prompt: (URL, NSWindow?) async -> Bool
  ) async -> Bool {
    guard ready, session.selectedID == id, let document = documents[id],
      let window = document.webView.window, window.attachedSheet == nil else { return false }
    let approved = await prompt(url, window)
    return approved && ready && session.selectedID == id && documents[id] === document
  }

  private func clearDocuments() {
    for read in documentReads.values { read.cancel() }
    documentReads.removeAll()
    for document in documents.values { document.close() }
    documents.removeAll()
    documentOpenError = nil
  }

  private func discardDocument(_ id: UUID) {
    documentReads.removeValue(forKey: id)?.cancel()
    documents.removeValue(forKey: id)?.close()
  }

  private func showExternalLink(_ url: URL, isPrivate: Bool) {
    let tab = session.selectedID.flatMap(session.tab)
    if tab?.isPrivate != isPrivate || tab?.url != nil || tab?.pin != nil || tab?.isLocalDocument == true
      || selectedPage != nil || !addressText.isEmpty
    {
      session.open(isPrivate: isPrivate)
    }
    addressIsFocused = false
    addressSubmission += 1
    revealSelection(navigatingTo: url)
    if !isPrivate { save() }
  }

  /// Queues an empty tab and moves keyboard focus to its address field.
  func openTab() { openTab(isPrivate: isPrivateSelection) }

  func openPrivateTab() { openTab(isPrivate: true) }

  func openRegularTab() { openTab(isPrivate: false) }

  var canDuplicateSelectedTab: Bool {
    ready && session.selectedID.flatMap(session.tab)?.canDuplicate == true
  }

  func duplicateTab(_ id: UUID?) {
    guard ready, let id, let copy = session.duplicateTab(id) else { return }
    revealSelection(navigatingTo: copy.url)
    if !copy.isPrivate { save() }
  }

  private func openTab(isPrivate: Bool) {
    guard ready else { return }
    session.open(isPrivate: isPrivate)
    revealSelection()
    focusAddress()
    if !isPrivate { save() }
  }

  func selectTab(_ id: UUID, focusPane: Bool = false) {
    guard ready, let tab = session.tab(id) else { return }
    session.select(id)
    revealSelection()
    if focusPane, session.activeSplit != nil { focusSelectedPaneContent() }
    if !tab.isPrivate { save() }
  }

  func canSplit(with id: UUID) -> Bool { ready && session.canPairSelected(with: id) }

  func splitWithTab(_ id: UUID) {
    guard session.activeSplit == nil, let selected = session.selectedID else { return }
    placeSplitTab(id, beside: selected, before: false)
  }

  /// Accepts only a member of the visible group or a free tab in the same Space and mode.
  func canPlaceSplitTab(_ id: UUID, beside anchor: UUID) -> Bool {
    guard ready, id != anchor else { return false }
    if let group = session.activeSplit {
      guard group.contains(anchor) else { return false }
      return group.contains(id) || session.splitCandidates.contains { $0.id == id }
    }
    return session.selectedID == anchor && session.canPairSelected(with: id)
  }

  @discardableResult
  func placeSplitTab(_ id: UUID, beside anchor: UUID, before: Bool) -> Bool {
    guard canPlaceSplitTab(id, beside: anchor) else { return false }
    if let group = session.activeSplit {
      if group.contains(id) {
        let others = group.tabs.filter { $0 != id }
        guard let anchorIndex = others.firstIndex(of: anchor),
          session.moveSplitTab(id, to: anchorIndex + (before ? 0 : 1)) else { return false }
      } else {
        guard session.addSplitTab(id, beside: anchor, before: before) else { return false }
      }
    } else {
      guard session.pairSelected(with: id) else { return false }
      remountSelectedPage()
      if before { session.moveSplitTab(id, to: 0) }
    }
    if let tab = session.tab(id) { restoreVisibleTabIfNeeded(tab) }
    if !isPrivateSelection { save() }
    return true
  }

  private func neighboringPaneIndex(_ delta: Int) -> Int? {
    guard delta == -1 || delta == 1, let group = session.activeSplit, let selected = session.selectedID,
      let index = group.tabs.firstIndex(of: selected), group.tabs.indices.contains(index + delta) else { return nil }
    return index + delta
  }

  func canMoveFocusedPane(by delta: Int) -> Bool { neighboringPaneIndex(delta) != nil }

  func moveFocusedPane(by delta: Int) {
    guard ready, let id = session.selectedID, let index = neighboringPaneIndex(delta),
      session.moveSplitTab(id, to: index) else { return }
    if !isPrivateSelection { save() }
  }

  func focusNextSplitPane(_ delta: Int) {
    guard let index = neighboringPaneIndex(delta), let group = session.activeSplit else { return }
    focusSplitPaneFromMenu(group.tabs[index])
  }

  func removeFocusedPane() {
    guard ready, let id = session.selectedID, session.removeSplitTab(id) else { return }
    revealSelection()
    if session.activeSplit != nil { focusSelectedPaneContent() }
    if !isPrivateSelection { save() }
  }

  func resizeSplitDivider(after leftID: UUID, to fraction: Double) {
    guard ready, session.resizeSplitDivider(after: leftID, to: fraction) else { return }
    if !isPrivateSelection { save() }
  }

  func separateSplit() {
    guard ready, session.separateSelectedSplit() else { return }
    remountSelectedPage()
    if !isPrivateSelection { save() }
  }

  func resizeSplit(to fraction: Double) {
    guard ready, session.resizeSelectedSplit(to: fraction) else { return }
    if !isPrivateSelection { save() }
  }

  func focusSplitPane(_ id: UUID) {
    guard session.activeSplit?.contains(id) == true, session.selectedID != id else { return }
    selectTab(id)
  }

  func focusSplitPaneFromMenu(_ id: UUID) {
    guard session.activeSplit?.contains(id) == true else { return }
    focusSplitPane(id)
    focusSelectedPaneContent()
  }

  func focusSelectedPaneContent() {
    if floatingVideoTabID == session.selectedID || selectedDisplayedView == nil {
      focusAddress()
    } else if let view = selectedDisplayedView {
      pendingPaneFocus = view
      applyPendingPaneFocus(to: view)
    }
  }

  /// Moving between single-page and split layouts replaces the page host.
  private func remountSelectedPage() {
    guard let id = session.selectedID else { return }
    pageState[id]?.attachmentRevision += 1
    guard let page = selectedDisplayedView, floatingVideoTabID != session.selectedID,
      let responder = page.window?.firstResponder as? NSView, responder.isDescendant(of: page) else { return }
    pendingPaneFocus = page
  }

  /// Old SwiftUI hosts relinquish their responder while the new host attaches.
  func focusPaneWhenAttached(_ view: NSView) {
    guard pendingPaneFocus === view else { return }
    DispatchQueue.main.async { [weak self, weak view] in
      guard let view else { return }
      self?.applyPendingPaneFocus(to: view)
    }
  }

  private func applyPendingPaneFocus(to view: NSView) {
    guard pendingPaneFocus === view, let window = view.window else { return }
    pendingPaneFocus = nil
    guard selectedDisplayedView === view,
      floatingVideoTabID != session.selectedID, palette == nil, window.attachedSheet == nil else { return }
    window.makeFirstResponder(view)
  }

  func goHome() {
    guard ready else { return }
    if let home = session.selectedSpace.tabs.first(where: {
      $0.url == nil && $0.pin == nil && !$0.isLocalDocument && $0.isPrivate == isPrivateSelection && pages[$0.id] == nil
    }) {
      selectTab(home.id)
      focusAddress()
    } else {
      openTab()
    }
  }

  func focusAddress() {
    pendingPaneFocus = nil
    dismissPalette()
    focusRequest += 1
  }

  func closePages() {
    dismissPeek()
    for page in pages.values { page.close() }
    pages.removeAll()
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    chromiumPrivateContext = nil
    chromiumRegularContext = nil
    #endif
  }

  func closeSelected() {
    guard let id = session.selectedID else { return }
    closeTab(id)
  }

  func closeTargets(_ scope: RelatedTabClose, relativeTo reference: UUID, expanded: Set<UUID>) -> [UUID] {
    let space = session.selectedSpace
    guard ready, let anchor = space.tabs.first(where: { $0.id == reference }) else { return [] }
    let keep = Set(space.splits.first(where: { $0.tabs.contains(reference) })?.tabs ?? [reference])
    let eligible = space.tabs.filter { $0.pin == nil && $0.isPrivate == anchor.isPrivate && !keep.contains($0.id) }
    guard scope == .following else { return eligible.map(\.id) }
    let order = DisplayedTabs(space: space, layout: appearance.layout, expanded: expanded).order
    guard order.contains(reference), let last = order.lastIndex(where: keep.contains) else { return [] }
    let after = Set(order.suffix(from: last + 1))
    return eligible.compactMap { after.contains($0.id) ? $0.id : nil }
  }

  func closeRelated(_ scope: RelatedTabClose, to reference: UUID, expanded: Set<UUID>) {
    let targets = closeTargets(scope, relativeTo: reference, expanded: expanded)
    guard !targets.isEmpty else { return }
    let selected = session.selectedID
    if let selected, targets.contains(selected) { session.select(reference) }
    // Undo restores original indices. Removing from the end keeps those indices valid.
    closeTabs(targets.reversed(), previousSelection: selected)
  }

  func closeTab(_ id: UUID) {
    guard ready, session.tab(id) != nil else { return }
    closeTabs([id], previousSelection: session.selectedID)
  }

  private func closeTabs(_ ids: [UUID], previousSelection: UUID?) {
    let closing = Set(ids)
    var closedPrivateTab = false
    for id in ids {
      guard let tab = session.tab(id) else { continue }
      closedPrivateTab = closedPrivateTab || tab.isPrivate
      stopFloatingVideo(for: id)
      discardDocument(id)
      session.close(id)
      releasedPages[id] = nil
      pages.removeValue(forKey: id)?.close()
      pageState[id] = nil
    }
    recentTabIDs.removeAll(where: closing.contains)
    if recentTabGesture?.rows.contains(where: { closing.contains($0.id) }) == true { cancelRecentTabSwitch() }
    if closedPrivateTab, !session.spaces.contains(where: { $0.tabs.contains(where: \.isPrivate) }) {
      privateDataStore = nil
      #if DEBUG && SIGHT_CHROMIUM_STUDY
      chromiumPrivateContext = nil
      #endif
      resetPrivateSitePreferences()
      downloads.clear(privateOnly: true)
    }
    if session.tabs.isEmpty || session.selectedID.map(closing.contains) == true { session.open() }
    if session.selectedID != previousSelection || previousSelection.map(closing.contains) == true {
      revealSelection()
    } else {
      extensions?.syncTabs()
      refreshPalette()
    }
    save()
  }

  func reopenTab() {
    guard ready, session.reopenLast() != nil else { return }
    revealSelection()
    save()
  }

  var canSwitchRecentTabs: Bool {
    ready && palette == nil && libraryPanel == nil && diskCleanup == nil && memoryCleanup == nil
      && session.tabs.lazy.filter { !$0.isUnopenedPin }.prefix(2).count == 2
  }

  @discardableResult
  func stepRecentTab(backwards: Bool) -> Bool {
    guard canSwitchRecentTabs else { return false }
    if recentTabGesture == nil {
      recentTabGesture = RecentTabGesture(space: session.selectedSpace, recent: recentTabIDs)
    }
    recentTabGesture?.step(backwards: backwards)
    return recentTabGesture != nil
  }

  func cancelRecentTabSwitch() {
    if recentTabGesture != nil { recentTabGesture = nil }
  }

  func finishRecentTabSwitch(picking choice: UUID? = nil) {
    guard let gesture = recentTabGesture else { return }
    cancelRecentTabSwitch()
    let id = choice ?? gesture.current.id
    guard canSwitchRecentTabs, gesture.spaceID == session.selectedSpaceID, gesture.rows.first?.id == session.selectedID,
      gesture.rows.contains(where: { $0.id == id }), session.tabs.contains(where: { $0.id == id }),
      id != session.selectedID else { return }
    selectTab(id)
    focusSelectedPaneContent()
  }

  func selectNumberedTab(_ id: UUID) {
    // A menu or key monitor may still hold the previous Space’s displayed rows.
    guard session.tabs.contains(where: { $0.id == id }) else { return }
    selectTab(id, focusPane: true)
  }

  func stepSelection(_ delta: Int) {
    guard let index = selectedIndex else { return }
    let next = (index + delta + session.tabs.count) % session.tabs.count
    selectTab(session.tabs[next].id, focusPane: true)
  }

  func moveSelected(towardStart: Bool) {
    guard ready, let id = session.selectedID,
      session.moveWithinSection(id, towardStart: towardStart)
    else { return }
    save()
  }

  func reorder(
    _ source: WorkspaceRow, onto target: WorkspaceRow, profileID: UUID?, spaceID: UUID
  ) -> Bool {
    guard ready, profile.id == profileID, session.selectedSpaceID == spaceID,
      session.reorder(source, onto: target)
    else { return false }
    save()
    return true
  }

  func selectSpace(_ id: UUID) {
    guard ready, id != session.selectedSpaceID else { return }
    session.selectSpace(id)
    revealSelection()
    save()
  }

  func stepSpace(_ delta: Int) {
    let spaces = session.spaces
    guard let index = spaces.firstIndex(where: { $0.id == session.selectedSpaceID })
    else { return }
    selectSpace(spaces[(index + delta + spaces.count) % spaces.count].id)
  }

  func createSpace(_ name: String) {
    guard ready, let id = session.createSpace(name) else { return }
    selectSpace(id)
  }

  func renameSpace(_ id: UUID, to name: String) {
    guard ready else { return }
    session.renameSpace(id, to: name)
    save()
  }

  func moveSpace(_ id: UUID, by offset: Int) {
    guard ready, let index = session.spaces.firstIndex(where: { $0.id == id }) else { return }
    session.moveSpace(id, to: index + offset)
    save()
  }

  func moveTab(_ id: UUID, toSpace spaceID: UUID) {
    guard ready else { return }
    session.moveTab(id, toSpace: spaceID)
    revealSelection()
    save()
  }

  var acceptsWindowTransfer: Bool {
    ready && allowsWrites && !isPrivateSelection
  }

  /// Both windows share one profile save queue. Enqueue the transfer before yielding so a
  /// subsequent catalog write or quit cannot pass the two-window commit.
  func moveTab(_ id: UUID, toWindow target: BrowserController, replacingBlank blank: UUID? = nil) async -> Bool {
    guard self !== target, profile.id == target.profile.id, profileSessions === target.profileSessions, store === target.store,
      acceptsWindowTransfer, target.acceptsWindowTransfer, session.tab(id)?.canMoveToAnotherWindow == true,
      deviceStorage.windows.contains(self), deviceStorage.windows.contains(target)
    else { return false }
    let previous = pendingWrite
    let catalog = profileSessions.catalog
    for window in [self, target] {
      window.ready = false
      window.transferEvents = []
    }
    let move = Task {
      await previous?.value
      let moved = await commitTabMove(id, to: target, replacingBlank: blank)
      let events = (transferEvents ?? []) + (target.transferEvents ?? [])
      for window in [self, target] {
        window.transferEvents = nil
        window.transferring = nil
        if let latest = profileSessions.catalog, latest != catalog {
          var updated = window.session
          latest.apply(to: &updated)
          window.adoptWorkspace(updated)
          window.enqueueSessionWrite()
        }
        window.finishWorkspaceTransition()
      }
      for (owner, change) in events { owner.publish(change) }
      return moved
    }
    transferring = move
    target.transferring = move
    pendingWrite = Task { _ = await move.value }
    return await move.value
  }

  private func commitTabMove(_ id: UUID, to target: BrowserController, replacingBlank blank: UUID?) async -> Bool {
    guard deviceStorage.windows.contains(self), deviceStorage.windows.contains(target) else { return false }
    let updated: (source: BrowserSession, destination: BrowserSession)
    do {
      guard let move = try await store.moveTab(
        id, from: windowID, session: session, to: target.windowID, session: target.session, replacingBlank: blank
      ) else { return false }
      updated = move
    } catch {
      return false
    }
    let wasSelected = session.selectedID == id
    stopFloatingVideo(for: id)
    if wasSelected { clearPageFind() }
    target.clearPageFind()
    let oldIndex = extensions?.indexOfTab(id)
    session = updated.source
    target.session = updated.destination
    if let blank {
      target.pages.removeValue(forKey: blank)?.close()
      target.pageState[blank] = nil
      target.recentTabIDs.removeAll { $0 == blank }
    }
    let page = pages.removeValue(forKey: id)
    page?.windowOwner?.browser = target
    target.pages[id] = page
    target.pageState[id] = pageState.removeValue(forKey: id)
    target.releasedPages[id] = releasedPages.removeValue(forKey: id)
    recentTabIDs.removeAll { $0 == id }
    if let oldIndex, let manager = target.extensions {
      extensions?.moveTab(id, from: oldIndex, to: manager)
    }
    if wasSelected {
      revealSelection()
    } else {
      cancelRecentTabSwitch()
      extensions?.syncTabs()
      refreshPalette()
    }
    target.addressIsFocused = false
    target.revealSelection()
    target.pendingPaneFocus = target.selectedDisplayedView
    return true
  }

  func renameTab(_ id: UUID, to name: String) {
    guard ready, let tab = session.tab(id) else { return }
    session.renameTab(id, to: name)
    guard session.tab(id)?.customName != tab.customName else { return }
    refreshPalette()
    if tab.isRestorable { save() }
  }

  func togglePin(_ id: UUID) {
    guard ready, let tab = session.tab(id) else { return }
    if tab.pin == nil { session.pinTab(id) } else { session.unpinTab(id) }
    save()
  }

  func toggleSelectedPin() {
    if let id = session.selectedID { togglePin(id) }
  }

  func goToPinHome(_ id: UUID) {
    guard ready, let home = session.tab(id)?.pin?.home else { return }
    session.select(id)
    addressIsFocused = false
    revealSelection(navigatingTo: home)
    save()
  }

  func goToSelectedPinHome() {
    if let id = session.selectedID { goToPinHome(id) }
  }

  func createGroup(_ name: String, parentID: UUID?) {
    guard ready else { return }
    if session.createGroup(name, parentID: parentID) != nil { save() }
  }

  func renameGroup(_ id: UUID, to name: String) {
    guard ready else { return }
    session.renameGroup(id, to: name)
    save()
  }

  func moveGroup(_ id: UUID, by offset: Int) {
    guard ready else { return }
    session.moveGroup(id, by: offset)
    save()
  }

  func reparentGroup(_ id: UUID, under parentID: UUID?) {
    guard ready else { return }
    session.reparentGroup(id, under: parentID)
    save()
  }

  func groupTab(_ id: UUID, in groupID: UUID?) {
    guard ready else { return }
    session.groupTab(id, in: groupID)
    save()
  }

  /// Replaces the live workspace only after the imported snapshot is saved.
  func importWorkspace(_ imported: BrowserSession) async -> Bool {
    guard ready, allowsWrites else { return false }
    let candidate = imported.portableWorkspace()
    let initialCatalog = profileSessions.catalog
    endFloatingVideo()
    dismissPalette()
    closeDiskCleanup()
    closeMemoryCleanup()
    cancelRecentTabSwitch()
    ready = false
    await flush()
    let preceding = pendingWrite
    let replacement = Task {
      await preceding?.value
      do {
        try await persist(candidate, uninstallingExtensionHost: nil)
      } catch {
        // This window paused live updates during import. Catch up even if the import failed.
        if let current = profileSessions.catalog, current != initialCatalog {
          var retained = session
          current.apply(to: &retained)
          adoptWorkspace(retained)
          enqueueSessionWrite()
        }
        finishWorkspaceTransition()
        return false
      }
      clearDocuments()
      closePages()
      releasedPages.removeAll()
      pageState.removeAll()
      privateDataStore = nil
      downloads.clear(privateOnly: true)
      resetPrivateSitePreferences()
      recentTabIDs.removeAll()
      session = candidate
      publishSpaces()
      // An explicit replacement takes effect at commit. A sibling may already have
      // queued a pre-commit snapshot while the import was writing.
      if deviceStorage.window(in: profile.id, excluding: self) != nil { enqueueSessionWrite() }
      finishWorkspaceTransition(revealRestoredSelection: true)
      workspaceDidChange?(false)
      return true
    }
    pendingWrite = Task { _ = await replacement.value }
    return await replacement.value
  }

  var addressForCopy: URL? {
    guard ready, let url = status.committedURL, AddressIntent.allowsNavigation(to: url) else {
      return nil
    }
    return url
  }

  /// Only the committed regular page address is offered to the system share picker.
  var shareablePageURL: URL? {
    guard !isPrivateSelection, !status.isLoading, status.error == nil,
      let url = addressForCopy, selectedNavigationPage?.settledDocumentURL == url else { return nil }
    return url
  }

  @ObservationIgnored var presentPageShare: @MainActor (URL, NSView) -> Void = { url, view in
    guard let window = view.window, window.isKeyWindow, window.attachedSheet == nil else { return }
    let edge: NSRectEdge = view.isFlipped ? .maxY : .minY
    let anchor = NSRect(x: view.bounds.maxX - 12, y: view.isFlipped ? 12 : view.bounds.maxY - 12,
                        width: 1, height: 1)
    NSSharingServicePicker(items: [url]).show(relativeTo: anchor, of: view, preferredEdge: edge)
  }

  /// Page actions present in the browser window even while the source view is playing in a panel.
  var pageActionAnchor: NSView? {
    floatingVideoTabID == session.selectedID ? videoSourceWindow?.contentView : selectedDisplayedView
  }

  func shareSelectedPage() {
    guard let url = shareablePageURL, let anchor = pageActionAnchor else { return }
    dismissPalette()
    presentPageShare(url, anchor)
  }

  static var clipboard: NSPasteboard {
    #if DEBUG
      let environment = ProcessInfo.processInfo.environment
      if environment["SIGHT_TEST_SESSION_PATH"] != nil, let name = environment["SIGHT_TEST_PASTEBOARD"] {
        return NSPasteboard(name: NSPasteboard.Name(name))
      }
    #endif
    return .general
  }

  func copyAddress(clean: Bool, to board: NSPasteboard) {
    guard let url = addressForCopy else { return }
    let address = clean ? LinkCopy.clean(url) : url.absoluteString
    let item = NSPasteboardItem()
    item.setString(address, forType: .string)
    item.setString(address, forType: .URL)
    board.prepareForNewContents(with: isPrivateSelection ? .currentHostOnly : [])
    board.writeObjects([item])
  }

  func pasteAndGo(from board: NSPasteboard) {
    guard ready else { return }
    for type: NSPasteboard.PasteboardType in [.string, .URL] {
      if let text = board.string(forType: type),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        addressText = text
        submitAddress()
        return
      }
    }
  }

  func addressIntent(for text: String) -> AddressIntent {
    AddressIntent(text: text, searchEngine: sitePreferences.searchEngine)
  }

  func setSearchEngine(_ engine: SearchEngine) {
    sitePreferences.setSearchEngine(engine)
    for window in deviceStorage.windows.allObjects where window.sitePreferences === sitePreferences {
      window.refreshPalette()
    }
  }

  struct AddressRequest: Equatable, Sendable {
    let text: String
    let profile: UUID?
    let library: BrowsingLibrary
    let windows: [LocalAddressMatch.Window]

    func matches() -> [LocalAddressMatch] {
      LocalAddressMatch.matches(text, library: library, windows: windows)
    }
  }

  var addressRequest: AddressRequest? {
    guard ready, !isPrivateSelection, !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return AddressRequest(text: addressText, profile: profile.id, library: library,
                          windows: [.init(id: nil, session: session)] + (windowRoster?.addressWindows(from: self) ?? []))
  }

  @discardableResult
  func submitAddressSuggestion(_ match: LocalAddressMatch, from request: AddressRequest) -> Bool {
    guard request == addressRequest, AddressIntent.allowsNavigation(to: match.url) else { return false }
    switch match.source {
    case .tab(let id, let window, _):
      if let window {
        guard windowRoster?.activateTab(id, in: window, from: self) == true else { return false }
        addressText = status.committedURL?.absoluteString ?? ""
      } else {
        guard let tab = session.tab(id), tab.isSearchableFromAnotherWindow, tab.url == match.url else { return false }
        selectTab(id, focusPane: true)
        focusSelectedPaneContent()
      }
      addressSubmission += 1
      return true
    case .bookmark, .history:
      addressText = match.url.absoluteString
      return submitAddress()
    }
  }

  /// Only a committed field submission may start a search or navigation.
  @discardableResult
  func submitAddress() -> Bool {
    guard ready else { return false }
    switch addressIntent(for: addressText) {
    case .navigate(let url), .search(let url):
      let id = session.selectedID ?? session.open()
      if session.tab(id)?.isLocalDocument == true {
        discardDocument(id)
        session.leaveLocalDocument(id)
        extensions?.syncTabs()
      }
      if page(for: id)?.isExtensionPage == true {
        pages[id] = nil
        pageState[id] = nil
      }
      addressSubmission += 1
      navigationPage(for: id).open(url, restoring: false)
      return true
    case .blocked:
      if let id = session.selectedID {
        pageState[id, default: PageState()].error = "Enter a web address or a search."
      }
      return false
    }
  }

  func goBack() { selectedNavigationPage?.goBack() }
  func goForward() { selectedNavigationPage?.goForward() }

  func reload() {
    guard let id = session.selectedID else { return }
    if selectedNavigationPage?.reload() == true { return }
    if let url = session.tabs.first(where: { $0.id == id })?.url {
      openStoredPage(url, for: id, restoring: false)
    }
  }

  var canReloadFromOrigin: Bool {
    selectedNavigationPage != nil && addressForCopy != nil && !status.isLoading && status.error == nil
      && session.selectedID.flatMap(session.tab)?.isLocalDocument == false
  }

  func reloadFromOrigin() {
    guard canReloadFromOrigin else { return }
    selectedNavigationPage?.reloadFromOrigin()
  }

  func stop() {
    selectedNavigationPage?.stop()
    if let id = session.selectedID { pageState[id, default: PageState()].isLoading = false }
  }

  func openDiskCleanup() {
    guard ready, !isPrivateSelection, diskCleanup == nil, memoryCleanup == nil, libraryPanel == nil else { return }
    dismissPalette()
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    let context = regularChromiumContext()
    diskCleanup = DiskCleanup(profileName: profile.name, readCookies: {
      await withCheckedContinuation { reply in
        context.visitCookieDomains(deleting: []) { counts in reply.resume(returning: counts?.mapValues(\.intValue)) }
      }
    }, removeCookies: { domains in
      await withCheckedContinuation { reply in
        context.visitCookieDomains(deleting: domains) { counts in reply.resume(returning: counts != nil) }
      }
    }, readDatabases: {
      await withCheckedContinuation { reply in
        context.visitStorage(.indexedDB, deleting: []) { rows in
          let footprints = rows?.compactMap { row -> DiskCleanup.DatabaseFootprint? in
            guard let key = row["key"], let origin = row["origin"], let top = row["embeddedUnder"],
                  let size = row["bytes"] else { return nil }
            return .init(key: key, origin: origin, embeddedUnder: top.isEmpty ? nil : top, bytes: Int64(size))
          }
          reply.resume(returning: footprints?.count == rows?.count ? footprints : nil)
        }
      }
    }, removeDatabases: { keys in
      await withCheckedContinuation { reply in
        context.visitStorage(.indexedDB, deleting: keys) { reply.resume(returning: $0 != nil) }
      }
    }, visitWorkers: { tokens in
      await withCheckedContinuation { reply in
        context.visitStorage(.serviceWorkers, deleting: tokens) { rows in
          guard let rows else { reply.resume(returning: nil); return }
          var workers: [DiskCleanup.WorkerRegistration] = []
          for row in rows {
            guard let token = row["token"], let scope = row["scope"], let top = row["embeddedUnder"] else {
              reply.resume(returning: nil)
              return
            }
            workers.append(.init(token: token, scopeURL: scope, embeddedUnder: top.isEmpty ? nil : top))
          }
          reply.resume(returning: workers)
        }
      }
    }, didStartRemoval: { [weak self] in self?.trackDataRemoval($0) })
    #else
    diskCleanup = DiskCleanup(
      profileName: profile.name, store: regularDataStore,
      didStartRemoval: { [weak self] removal in self?.trackDataRemoval(removal) }
    ) { [weak self] in
      guard let self, ready, !isPrivateSelection else { return [] }
      let store = regularDataStore
      return session.spaces.flatMap { space in
        space.tabs.compactMap { tab -> PageDriver? in
          guard !tab.isPrivate, let page = self.page(for: tab.id),
            page.webView.configuration.websiteDataStore === store else { return nil }
          return page
        }
      }
    }
    #endif
  }

  /// A profile transition or normal Quit waits for confirmed website data removal.
  func trackDataRemoval(_ removal: Task<Void, Never>) {
    let previous = pendingDataRemoval
    pendingDataRemoval = Task {
      await previous?.value
      await removal.value
    }
  }

  func closeDiskCleanup() {
    diskCleanup?.close()
    diskCleanup = nil
  }

  func showLibrary(_ panel: LibraryPanel) {
    guard ready, !isPrivateSelection else { return }
    guard diskCleanup == nil, memoryCleanup == nil else { return }
    dismissPalette()
    libraryPanel = panel
  }

  var canImportBookmarks: Bool {
    ready && !isPrivateSelection && profileLibrary.allowsWrites && !savingBookmarkImport
  }

  @discardableResult
  func importBookmarks(_ preview: BookmarkImport.Preview, into destination: Profile) async -> Bool {
    guard canImportBookmarks, profile.id == destination.id else { return false }
    return await saveBookmarkChange { $0.importBookmarks(preview) > 0 }
  }

  @discardableResult
  func undoBookmarkImport() async -> Bool {
    guard canImportBookmarks, library.canUndoBookmarkImport else { return false }
    return await saveBookmarkChange {
      $0.undoBookmarkImport()
      return true
    }
  }

  private func saveBookmarkChange(
    _ change: @escaping @Sendable (inout BrowsingLibrary) -> Bool
  ) async -> Bool {
    let origin = profile.id
    let saved = await profileLibrary.saveBookmarkChange(change)
    if saved { libraryDidChange(in: origin, shared: true) }
    return saved
  }

  func bookmarkSelected() {
    guard ready, !savingBookmarkImport, let tab = session.selectedID.flatMap(session.tab), !tab.isPrivate,
      let url = status.committedURL
    else { return }
    profileLibrary.pages.bookmark(url, title: tab.title, isPrivate: false)
    saveLibrary()
  }

  func openLibraryPage(_ entry: BrowsingLibrary.Page) {
    guard ready, !isPrivateSelection else { return }
    libraryPanel = nil
    let tab = session.open()
    navigationPage(for: tab).open(entry.url, restoring: false)
    revealSelection()
    save()
  }

  func removeLibraryPage(_ entry: BrowsingLibrary.Page, from panel: LibraryPanel) {
    guard ready, !isPrivateSelection else { return }
    switch panel {
    case .readingList: profileLibrary.pages.removeFromReadingList(entry.url)
    case .history: profileLibrary.pages.removeVisit(entry.url)
    case .bookmarks:
      guard !savingBookmarkImport else { return }
      profileLibrary.pages.removeBookmark(entry.url)
    }
    saveLibrary(shared: panel != .history)
  }

  func requestFind() {
    pendingPaneFocus = nil
    dismissPalette()
    if canFind { findRequest += 1 }
  }

  func clearPageFind() {
    findSequence += 1
    findOwner?.clearPageFind()
    findOwner = nil
  }

  func find(_ text: String, backwards: Bool, matchCase: Bool = false) async -> PageFindResult? {
    guard !Task.isCancelled, !text.isEmpty, let view = selectedDisplayedView as? (NSView & PageFinding) else {
      return nil
    }
    if findOwner !== view { clearPageFind() }
    findOwner = view
    findSequence += 1
    let sequence = findSequence
    let result = await view.findMatches(text, backwards: backwards, matchCase: matchCase)
    guard !Task.isCancelled, sequence == findSequence, view === selectedDisplayedView else { return nil }
    return result
  }

  func revokePagePermissions() {
    selectedPage?.revokeMediaPermissions()
  }

  /// Drains the save queue, including snapshots submitted while waiting on a write.
  func flush() async {
    while true {
      let inactive = deviceStorage.inactiveWrite
      let workspace = pendingWrite
      let library = profileLibrary.pendingWrite
      let removal = pendingDataRemoval
      let trackerUpdate = sitePreferences.pendingRules
      _ = await inactive?.result
      await workspace?.value
      await library?.value
      await removal?.value
      await trackerUpdate?.value
      if pendingWrite == workspace && profileLibrary.pendingWrite == library && pendingDataRemoval == removal
        && deviceStorage.inactiveWrite == inactive && sitePreferences.pendingRules == nil { return }
    }
  }

  private func revealSelection(navigatingTo destination: URL? = nil) {
    if peek?.source !== selectedPage { dismissPeek() }
    cancelRecentTabSwitch()
    if let id = session.selectedID, recentTabIDs.first != id {
      recentTabIDs.removeAll { $0 == id }
      recentTabIDs.insert(id, at: 0)
    }
    pendingPaneFocus = nil
    floatingVideoMessage = nil
    if let pending = preparingVideoIn, pending != session.selectedID { videoRequestValid = false }
    if let source = floatingVideoTabID, session.tab(source)?.isPrivate != isPrivateSelection {
      endFloatingVideo()
    }
    if let memoryCleanup, memoryCleanup.isPrivate != isPrivateSelection { closeMemoryCleanup() }
    if isPrivateSelection { closeDiskCleanup() }
    dismissPalette()
    extensions?.syncTabs()
    guard let tab = session.selectedID.flatMap(session.tab) else {
      addressText = ""
      return
    }
    addressText = (pageState[tab.id]?.committedURL ?? tab.url)?.absoluteString ?? ""
    if let destination {
      navigationPage(for: tab.id).open(destination, restoring: false)
    } else {
      restoreVisibleTabIfNeeded(tab)
    }
    if let group = session.activeSplit {
      for id in group.tabs where id != tab.id {
        if let pane = session.tab(id) { restoreVisibleTabIfNeeded(pane) }
      }
    }
  }

  private func restoreVisibleTabIfNeeded(_ tab: BrowserTab) {
    if pages[tab.id] == nil, let url = tab.url {
      openStoredPage(url, for: tab.id, restoring: true)
    }
  }

  private func openStoredPage(_ url: URL, for id: UUID, restoring: Bool) {
    if AddressIntent.allowsNavigation(to: url) {
      let released = releasedPages.removeValue(forKey: id)
      let page = navigationPage(for: id)
      if let released, released.url == url, let webKit = page as? PageDriver {
        webKit.webView.pageZoom = released.zoom
        webKit.wake(state: released.state, url: url, scrollPosition: released.scroll)
      } else {
        page.open(url, restoring: restoring)
      }
    } else if session.tab(id)?.isPrivate == false,
      let context = extensions?.pageContext(for: url),
      let configuration = context.webViewConfiguration
    {
      realize(id, extensionContext: context, extensionConfiguration: configuration)
        .open(url, restoring: restoring)
    } else if url.scheme?.lowercased() == "webkit-extension" {
      pageState[id] = PageState(extensionPageUnavailable: true)
    }
  }

  /// The preview borrows the source store. Its navigation never enters the workspace or library.
  private func openPeek(_ url: URL, from owner: PageOwner) {
    guard owner.isSelected(), peek == nil, let source = selectedPage,
      source.windowOwner === owner, source.displayedView === source.webView,
      let window = source.webView.window, window.attachedSheet == nil else { return }
    let isPrivate = isPrivateSelection
    let preview = LinkPeek(source: source, url: url, rules: trackerRuleList(isPrivate: isPrivate),
      awaitRules: { [weak self] in
        if !isPrivate { await self?.sitePreferences.waitForRules() }
      }, onEnd: { [weak self] preview, action in
        guard let self, self.peek === preview else { return }
        self.peek = nil
        guard owner.isSelected(), self.selectedPage === preview.source else { return }
        switch action {
        case .dismiss:
          window.makeFirstResponder(source.webView)
          preview.restoreSourceFocus()
        case .promote(let destination):
          owner.openLink(destination, foreground: true)
          self.focusSelectedPaneContent()
        case .invalidate: break
        }
      })
    peek = preview
    preview.present(in: window)
  }

  private func dismissPeek() { peek?.end(.invalidate) }

  private func openLinkTab(_ url: URL, foreground: Bool, source: UUID, instance: UUID) {
    guard ready, pages[source]?.instanceID == instance, session.selectedID == source,
      let tab = session.tab(source), AddressIntent.allowsNavigation(to: url) else { return }
    // Keep the user's destination available even if the background renderer has yet to mount.
    let opened = session.open(url: foreground ? nil : url, isPrivate: tab.isPrivate)
    if foreground {
      revealSelection(navigatingTo: url)
    } else {
      session.select(source)
      navigationPage(for: opened).open(url, restoring: false)
      extensions?.syncTabs()
    }
    if !tab.isPrivate { save() }
  }

  /// Delegate callbacks follow the live renderer between windows. A reused tab ID cannot
  /// receive a callback from an older renderer.
  @MainActor
  final class PageOwner {
    weak var browser: BrowserController?
    let id: UUID
    let instance = UUID()

    init(_ browser: BrowserController, id: UUID) {
      self.browser = browser
      self.id = id
    }

    var current: BrowserController? {
      guard let browser, browser.pages[id]?.instanceID == instance else { return nil }
      return browser
    }

    func isSelected() -> Bool {
      guard let browser = current else { return false }
      return browser.ready && browser.session.selectedID == id
    }

    func publish(_ change: NavigationChange) {
      guard let browser = current else { return }
      if browser.transferEvents != nil {
        browser.transferEvents?.append((self, change))
      } else {
        browser.receive(change, for: id)
      }
    }

    func peekLink(_ url: URL) { current?.openPeek(url, from: self) }

    func openLink(_ url: URL, foreground: Bool) {
      current?.openLinkTab(url, foreground: foreground, source: id, instance: instance)
    }
  }

  private func navigationPage(for id: UUID) -> any NavigationPage {
    if let existing = pages[id] { return existing }
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    let owner = PageOwner(self, id: id)
    let page = ChromiumPage(instanceID: owner.instance, context: chromiumContext(for: id),
                            onLinkTab: owner.openLink, onDownload: { download, name in
      guard owner.isSelected(), let browser = owner.current, let window = browser.pages[id]?.contentView.window,
        let tab = browser.session.tab(id) else { download.cancel(); return }
      browser.downloads.accept(download, suggestedName: name, in: window, isPrivate: tab.isPrivate,
                               tabID: id, stillSelected: owner.isSelected)
    }, publish: owner.publish)
    page.windowOwner = owner
    pages[id] = page
    return page
    #else
    return realize(id)
    #endif
  }

  #if DEBUG && SIGHT_CHROMIUM_STUDY
  private func chromiumContext(for id: UUID) -> SightCEFContext {
    if session.tab(id)?.isPrivate == true {
      let context = chromiumPrivateContext ?? SightCEFContext(profile: nil)
      chromiumPrivateContext = context
      return context
    }
    return regularChromiumContext()
  }

  private func regularChromiumContext() -> SightCEFContext {
    // CEF's off-the-record contexts inherit preferences from Chromium's Default profile.
    // Keep every regular Sight tab, including the default workspace, out of that parent.
    let context = chromiumRegularContext ?? SightCEFContext(profile: profile.id?.uuidString ?? "Sight Default")
    chromiumRegularContext = context
    return context
  }
  #endif

  private func isExtensionPageAvailable(_ url: URL) -> Bool {
    extensions?.pageContext(for: url) != nil
  }

  func refreshExtensionPages() {
    let visibleIDs = session.activeSplit?.tabs ?? [session.selectedID].compactMap { $0 }
    let visiblePageWasUnavailable = visibleIDs.contains {
      pageState[$0]?.extensionPageUnavailable == true || page(for: $0)?.isUnavailableExtensionPage == true
    }
    for id in pages.keys.filter({ page(for: $0)?.isUnavailableExtensionPage == true }) {
      pages[id] = nil
      pageState[id] = nil
    }
    pageState = pageState.filter { !$0.value.extensionPageUnavailable }
    if ready, visiblePageWasUnavailable { revealSelection() }
  }

  func discardUninstalledExtensionPages(host: String, managedBy manager: ExtensionManager) async {
    while let transferring { _ = await transferring.value }
    guard extensions === manager else { return }
    session.discardUninstalledExtensionPages(host: host)
    refreshExtensionPages()
    save(uninstallingExtensionHost: host)
  }

  private func realize(
    _ id: UUID, extensionContext: WKWebExtensionContext? = nil,
    extensionConfiguration: WKWebViewConfiguration? = nil
  ) -> PageDriver {
    if let existing = page(for: id) { return existing }
    releasedPages[id] = nil
    let interval = Self.signposter.beginInterval("RealizePage")
    defer { Self.signposter.endInterval("RealizePage", interval) }
    let dataStore: WKWebsiteDataStore
    let isPrivate = session.tab(id)?.isPrivate == true
    if isPrivate {
      let ephemeral = privateDataStore ?? .nonPersistent()
      privateDataStore = ephemeral
      dataStore = ephemeral
    } else {
      dataStore = regularDataStore
    }
    let owner = PageOwner(self, id: id)
    let page = PageDriver(
      dataStore: dataStore, instanceID: owner.instance,
      extensionController: isPrivate ? nil : (extensions?.controller ?? regularExtensionController),
      extensionContext: extensionContext, extensionConfiguration: extensionConfiguration,
      trackerRules: trackerRuleList(isPrivate: isPrivate),
      awaitTrackerRules: {
        if !isPrivate { await owner.current?.sitePreferences.waitForRules() }
      },
      isSelected: owner.isSelected,
      onPeek: owner.peekLink, onLinkTab: owner.openLink,
      onDownload: { download, window in
        guard let browser = owner.current, let tab = browser.session.tab(id) else {
          download.cancel(nil)
          return
        }
        browser.downloads.accept(download, in: window, isPrivate: tab.isPrivate, tabID: id)
      },
      publish: owner.publish
    )
    page.windowOwner = owner
    pages[id] = page
    extensions?.syncTabs()
    return page
  }

  func extensionPage(_ id: UUID) -> WKWebView? {
    guard session.tab(id)?.isPrivate == false else { return nil }
    return page(for: id)?.webView
  }

  func openExtensionTab(
    url: URL?, active: Bool, context: WKWebExtensionContext?
  ) -> UUID? {
    guard ready, !isPrivateSelection else { return nil }
    let configuration = context?.webViewConfiguration
    guard context == nil || configuration != nil else { return nil }
    let previous = session.selectedID
    let id = session.open()
    if !active, let previous { session.select(previous) }
    revealSelection()
    if let url {
      realize(id, extensionContext: context, extensionConfiguration: configuration).open(url)
    }
    save()
    return id
  }

  private func receive(_ change: NavigationChange, for id: UUID) {
    guard ready, pages[id] != nil, let tab = session.tab(id) else { return }
    switch change {
    case .started, .committed, .sameDocument, .failed, .terminated:
      stopFloatingVideo(for: id)
      if id == session.selectedID { floatingVideoMessage = nil }
      if pages[id]?.paletteText != nil { paletteTextRevision += 1 }
      pages[id]?.invalidatePaletteText()
      if id == session.selectedID {
        dismissPeek()
        clearPageFind()
        findDocumentRevision += 1
        dismissPalette()
      }
    default: break
    }
    var state = pageState[id, default: PageState()]
    switch change {
    case .started:
      state = PageState(committedURL: state.committedURL, isLoading: true,
                        attachmentRevision: state.attachmentRevision)
    case .committed(let url, let title, _), .finished(let url, let title),
      .sameDocument(let url, let title):
      state.committedURL = url
      if case .finished = change { state.isLoading = false }
      if session.selectedID == id, !addressIsFocused { addressText = url.absoluteString }
      let isWebPage = AddressIntent.allowsNavigation(to: url)
      guard isWebPage || (!tab.isPrivate && isExtensionPageAvailable(url)) else { break }
      session.update(id, url: url, title: title)
      if !tab.isPrivate {
        save()
        guard isWebPage else { break }
        switch change {
        case .committed(_, _, restoring: false), .sameDocument:
          profileLibrary.pages.visit(url, title: title, isPrivate: false)
          saveLibrary(shared: false)
        case .finished:
          updateVisitTitle(title, url: url)
        default: break
        }
      }
    case .titleChanged(let url, let title):
      let isWebPage = AddressIntent.allowsNavigation(to: url)
      guard state.committedURL == url, tab.title != title,
        isWebPage || (!tab.isPrivate && isExtensionPageAvailable(url))
      else { return }
      session.update(id, url: url, title: title)
      if !tab.isPrivate {
        save()
        if isWebPage { updateVisitTitle(title, url: url) }
      }
      refreshPalette()
      return
    case .failed(let message):
      state.isLoading = false
      state.error = message
    case .loadEnded:
      state.isLoading = false
    case .terminated:
      state = PageState(error: "This page stopped unexpectedly. Reload to recover it.")
    }
    pageState[id] = state
    let captureURL: URL?
    switch change {
    case .finished(let url, _), .sameDocument(let url, _): captureURL = url
    case .loadEnded(let settledURL): captureURL = settledURL
    default: captureURL = nil
    }
    if !tab.isPrivate, state.error == nil, let url = captureURL, url == state.committedURL, WebOrigin(url) != nil {
      pages[id]?.capturePaletteText(for: url) { [weak self] in
        self?.paletteTextRevision += 1
        self?.refreshPalette()
      }
    }
    refreshPalette()
  }

  private func save(uninstallingExtensionHost host: String? = nil) {
    workspaceDidChange?(false)
    guard allowsWrites else { return }
    publishSpaces()
    enqueueSessionWrite(uninstallingExtensionHost: host)
  }

  private func publishSpaces() {
    let catalog = SpaceCatalog(session)
    guard profileSessions.catalog != catalog else { return }
    profileSessions.catalog = catalog
    for peer in deviceStorage.windows.allObjects where peer !== self {
      if peer.profileSessions === profileSessions, peer.ready, peer.allowsWrites {
        var updated = peer.session
        catalog.apply(to: &updated)
        peer.adoptWorkspace(updated)
        peer.enqueueSessionWrite()
      }
      peer.workspaceDidChange?(peer.profile.id != profile.id)
    }
  }

  private func enqueueSessionWrite(uninstallingExtensionHost host: String? = nil) {
    let snapshot = session
    let previous = pendingWrite
    pendingWrite = Task {
      await previous?.value
      do {
        try await persist(snapshot, uninstallingExtensionHost: host)
      } catch {
        sessionWarning =
          "Sight could not save this session. Your previous snapshot was preserved."
      }
    }
  }

  private func saveLibrary(shared: Bool = true) {
    profileLibrary.save()
    libraryDidChange(in: profile.id, shared: shared)
  }

  private func libraryDidChange(in profileID: UUID?, shared: Bool) {
    for window in deviceStorage.windows.allObjects {
      let sameProfile = window.profile.id == profileID
      if sameProfile { window.refreshPalette() }
      if shared { window.workspaceDidChange?(!sameProfile) }
    }
  }

  private func updateVisitTitle(_ title: String?, url: URL) {
    let previous = library
    profileLibrary.pages.updateVisitTitle(title, for: url)
    if library != previous { saveLibrary(shared: false) }
  }

  private func persist(_ snapshot: BrowserSession, uninstallingExtensionHost host: String?) async throws {
    if let saveOverride {
      try await saveOverride(snapshot)
    } else {
      let catalog = SpaceCatalog(snapshot)
      try await store.save(snapshot, window: windowID, uninstallingExtensionHost: host,
                           updatingPrimarySpaces: profileSessions.durableCatalog != catalog)
      profileSessions.durableCatalog = catalog
    }
  }

  func reportWindowWarning(_ message: String) { sessionWarning = message }

  func finishClosingWindow() async {
    _ = await transferring?.value
    await switchingProfile?.value
    ready = false
    endFloatingVideo()
    extensions?.stop()
    extensions = nil
    clearDocuments()
    closePages()
    privateDataStore = nil
    deviceStorage.windows.remove(self)
    if deviceStorage.lastKeyBrowser === self { deviceStorage.lastKeyBrowser = nil }
    await flush()
    await downloads.stopForShutdown()
  }

  static func defaultSessionDirectory() -> URL {
    #if DEBUG
      if let directory = DeviceProfileStorage.testSessionDirectory { return directory }
    #endif
    return URL.applicationSupportDirectory.appendingPathComponent(
      "Sight/LocalSession", isDirectory: true)
  }
}

extension BrowserController {
  /// Floating reuses the live document and belongs to its original tab and browsing mode.
  var canFloatVideo: Bool {
    guard ready, floatingVideoTabID == nil, preparingVideoIn == nil, !status.isLoading,
      status.error == nil, let url = addressForCopy, let page = selectedPage else { return false }
    return page.webView.url == url && page.reader.view == nil
  }

  func requestFloatingVideo() {
    guard canFloatVideo, let page = selectedPage else { return }
    let generation = page.documentGeneration
    Task { @MainActor [weak self] in
      guard let self, selectedPage === page, page.documentGeneration == generation else { return }
      await floatVideo()
    }
  }

  func floatVideo() async {
    guard canFloatVideo, let id = session.selectedID, let page = selectedPage else { return }
    let generation = page.documentGeneration
    preparingVideoIn = id
    videoRequestValid = true
    floatingVideoMessage = nil
    defer { preparingVideoIn = nil; videoRequestValid = false }
    page.onFloatingVideoEnded = { [weak self, weak page] in
      guard let self, let page, pages[id] === page else { return }
      stopFloatingVideo(for: id)
    }
    let prepared = await page.prepareFloatingVideo()
    guard videoRequestValid, !Task.isCancelled, ready, id == session.selectedID,
      pages[id] === page, page.documentGeneration == generation else {
      page.onFloatingVideoEnded = nil
      page.endFloatingVideo()
      return
    }
    guard prepared else {
      page.onFloatingVideoEnded = nil
      floatingVideoMessage = "No video on this page is available to float."
      return
    }
    videoSourceWindow = page.webView.window
    floatingVideoTabID = id
    let panel = FloatingVideoPanel(webView: page.webView,
      onReturn: { [weak self] in self?.endFloatingVideo(returnToSource: true) },
      onClose: { [weak self] in self?.endFloatingVideo() })
    videoPanel = panel
    panel.show()
  }

  func endFloatingVideo(returnToSource: Bool = false) {
    if let pending = preparingVideoIn {
      videoRequestValid = false
      page(for: pending)?.onFloatingVideoEnded = nil
      page(for: pending)?.endFloatingVideo()
    }
    guard let id = floatingVideoTabID else { return }
    page(for: id)?.onFloatingVideoEnded = nil
    page(for: id)?.endFloatingVideo()
    videoPanel?.dismiss()
    videoPanel = nil
    floatingVideoTabID = nil
    pageState[id]?.attachmentRevision += 1
    if returnToSource, ready, session.tab(id) != nil {
      selectTab(id)
      videoSourceWindow?.makeKeyAndOrderFront(nil)
    }
    videoSourceWindow = nil
  }

  private func stopFloatingVideo(for id: UUID) {
    if floatingVideoTabID == id || preparingVideoIn == id { endFloatingVideo() }
  }
}

extension BrowserController {
  func canReviewForSleep(_ tab: BrowserTab) -> Bool {
    guard ready, !isPrivateSelection, !tab.isPrivate, let page = page(for: tab.id) else { return false }
    return releaseBlocker(for: tab.id, page: page) == nil
  }

  func openMemoryCleanup(forTab id: UUID? = nil) {
    guard ready, memoryCleanup == nil, diskCleanup == nil, libraryPanel == nil else { return }
    var target: MemoryCleanup.Row?
    if let id {
      let space = session.selectedSpace
      guard let tab = space.tabs.first(where: { $0.id == id }), canReviewForSleep(tab) else { return }
      target = memoryRow(tab, in: space)
    }
    dismissPalette()
    memoryCleanup = MemoryCleanup(browser: self, target: target)
  }

  func closeMemoryCleanup() {
    memoryCleanup?.close()
    memoryCleanup = nil
  }

  func memoryRows(for panel: MemoryCleanup) -> [MemoryCleanup.Row] {
    guard memoryCleanup === panel, ready, panel.isPrivate == isPrivateSelection else { return [] }
    return session.spaces.flatMap { space in
      space.tabs.filter { $0.isPrivate == panel.isPrivate }.map { memoryRow($0, in: space) }
    }
  }

  private func memoryRow(_ tab: BrowserTab, in space: BrowserSpace) -> MemoryCleanup.Row {
    let page = page(for: tab.id)
    let document = page.map { MemoryCleanup.Document(instance: $0.instanceID, generation: $0.documentGeneration) }
    let status: MemoryCleanup.Status
    if tab.id == session.selectedID { status = .protected("Current tab") }
    else if let page { status = releaseBlocker(for: tab.id, page: page).map { .protected($0) } ?? .available }
    else if pages[tab.id] != nil { status = .protected("Engine manages this tab") }
    else { status = .dormant }
    return MemoryCleanup.Row(id: tab.id, title: tab.displayTitle ?? tab.url?.host ?? "New Tab",
                             space: space.name, document: document, status: status)
  }

  private func releaseBlocker(for id: UUID, page: PageDriver) -> String? {
    if floatingVideoTabID == id || preparingVideoIn == id { return "Floating video" }
    if id == session.selectedID { return "Current tab" }
    if session.activeSplit?.contains(id) == true { return "Visible in Split View" }
    if downloads.hasActiveDownload(for: id) { return "Download in progress" }
    if pageState[id]?.error != nil { return "Page needs attention" }
    return page.immediateReleaseBlocker
  }

  /// Check the exact document selected during review. Recheck native state after the last
  /// WebKit callback, then detach synchronously so a tab selection cannot interleave.
  func checkMemoryRow(_ row: MemoryCleanup.Row, in panel: MemoryCleanup, releasing: Bool) async -> MemoryCleanup.Status {
    func current(_ page: PageDriver) -> Bool {
      ready && memoryCleanup === panel && panel.isPrivate == isPrivateSelection
        && pages[row.id] === page && row.document?.instance == page.instanceID
        && row.document?.generation == page.documentGeneration
    }
    guard let page = page(for: row.id), current(page) else { return .protected("Tab changed") }
    if let reason = releaseBlocker(for: row.id, page: page) { return .protected(reason) }
    if let reason = await page.releaseBlocker() { return .protected(reason) }
    guard current(page) else { return .protected("Page changed") }
    if let reason = releaseBlocker(for: row.id, page: page) { return .protected(reason) }
    guard releasing else { return .available }
    guard let url = page.committedURL, let state = page.webView.interactionState else {
      return .protected("Navigation history unavailable")
    }
    releasedPages[row.id] = (state, page.webView.pageZoom, page.releaseScrollPosition, url)
    pages[row.id] = nil
    pageState[row.id] = nil
    return .dormant
  }
}
