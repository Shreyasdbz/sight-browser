// SPDX-License-Identifier: MPL-2.0
#if DEBUG
import CryptoKit
#endif
import Foundation
import Observation
import SightCore
import WebKit

/// All windows currently presenting a profile publish catalog edits and queue disk writes here.
@MainActor
final class ProfileWindowSessions {
  var catalog: SpaceCatalog?
  var durableCatalog: SpaceCatalog?
  var pendingWrite: Task<Void, Never>?
}

/// Owns one session writer and one library writer per profile for all windows on this Mac.
@MainActor @Observable
final class DeviceProfileStorage {
  let directory: URL
  let defaults: UserDefaults
  let trackerProtection: TrackerProtection
  let appearance: BrowserAppearance
  private(set) var profiles: [BrowserController.Profile]
  @ObservationIgnored private var stores: [UUID?: LocalProfileStores]

  let windows = NSHashTable<BrowserController>.weakObjects()
  weak var lastKeyBrowser: BrowserController? {
    didSet {
      guard lastKeyBrowser !== oldValue else { return }
      oldValue?.extensions?.closePopup()
      if let old = oldValue?.extensions, old.host !== lastKeyBrowser?.extensions?.host {
        old.controller.didFocusWindow(nil)
      }
      if let current = lastKeyBrowser?.extensions { current.host.didFocus(current) }
    }
  }
  private let extensionHosts = NSMapTable<NSString, ProfileExtensionHost>.strongToWeakObjects()
  @ObservationIgnored var inactiveWrite: Task<Bool, Error>?

  init(directory: URL, defaultSession: SessionStore? = nil, defaults provided: UserDefaults? = nil,
       trackerProtection: TrackerProtection? = nil) {
    self.trackerProtection = trackerProtection ?? TrackerProtection()
    let defaults = provided ?? Self.defaultProfilePreferences(directory: directory)
    self.defaults = defaults
    appearance = BrowserAppearance(defaults: defaults)
    self.directory = directory
    stores = [nil: LocalProfileStores(directory: directory, session: defaultSession)]
    let saved =
      defaults.data(forKey: "local-profiles").flatMap {
        try? JSONDecoder().decode([BrowserController.Profile].self, from: $0)
      } ?? []
    let builtIn = BrowserController.Profile(id: nil, name: "Default")
    var seen = Set<UUID?>()
    var restored = saved.filter { seen.insert($0.id).inserted }.map { $0.id == nil ? builtIn : $0 }
    if !seen.contains(nil) { restored.insert(builtIn, at: 0) }
    profiles = restored
  }

  #if DEBUG
  // Xcode launches the app host before individual tests can inject their fixture stores.
  static let testSessionDirectory: URL? = {
    let environment = ProcessInfo.processInfo.environment
    if let path = environment["SIGHT_TEST_SESSION_PATH"] {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    guard NSClassFromString("XCTestCase") != nil || environment["XCTestConfigurationFilePath"] != nil else { return nil }
    return FileManager.default.temporaryDirectory.appendingPathComponent("SightTests-" + UUID().uuidString, isDirectory: true)
  }()
  #endif

  private static func defaultProfilePreferences(directory: URL) -> UserDefaults {
    #if DEBUG
      if testSessionDirectory != nil {
        let digest = SHA256.hash(data: Data(directory.standardizedFileURL.path.utf8))
        let domain = "Sight.Tests." + digest.map { String(format: "%02x", $0) }.joined()
        return UserDefaults(suiteName: domain)!
      }
    #endif
    return .standard
  }

  /// Every window observes the same verified profile names and order. Only the
  /// window that selects a profile changes its browsing session.
  func storeProfiles(_ updated: [BrowserController.Profile]) throws {
    defaults.set(try JSONEncoder().encode(updated), forKey: "local-profiles")
    profiles = updated
    for window in windows.allObjects { window.workspaceDidChange?(true) }
  }

  func window(in profile: UUID?, excluding current: BrowserController? = nil) -> BrowserController? {
    windows.allObjects.filter { $0 !== current && $0.profile.id == profile }.min {
      ($0.windowID?.uuidString ?? "") < ($1.windowID?.uuidString ?? "")
    }
  }

  func openExtensions(for browser: BrowserController, dataStore: WKWebsiteDataStore) async -> ExtensionManager {
    let profile = browser.profile.id
    let folder = directory(for: profile).appendingPathComponent("Extensions", isDirectory: true)
    let key = (profile?.uuidString ?? "default") as NSString
    while let existing = extensionHosts.object(forKey: key) {
      if !existing.retired { return ExtensionManager(directory: folder, host: existing, browser: browser) }
      if !existing.busy { break }
      // Let a retired writer finish cleaning up its staged files before a new host reads them.
      await existing.waitUntilIdle()
    }
    let host = ProfileExtensionHost(profile: profile, dataStore: dataStore, device: self)
    extensionHosts.setObject(host, forKey: key)
    return ExtensionManager(directory: folder, host: host, browser: browser)
  }

  func openSitePreferences(for profile: UUID?, excluding current: BrowserController? = nil) -> ProfileSitePreferences {
    if let existing = window(in: profile, excluding: current) { return existing.sitePreferences }
    return ProfileSitePreferences(profile: profile, defaults: defaults, protection: trackerProtection) { [weak self] in
      guard let self else { return }
      for window in windows.allObjects where window.profile.id == profile { window.refreshTrackerProtection() }
    }
  }

  func openSessions(for profile: UUID?, excluding current: BrowserController? = nil) -> ProfileWindowSessions {
    window(in: profile, excluding: current)?.profileSessions ?? ProfileWindowSessions()
  }

  func openLibrary(for profile: UUID?, excluding current: BrowserController? = nil) -> ProfileLibrary {
    window(in: profile, excluding: current)?.profileLibrary ?? ProfileLibrary(store: stores(for: profile).library)
  }

  func directory(for profile: UUID?) -> URL {
    profile.map { directory.appendingPathComponent("Profiles").appendingPathComponent($0.uuidString) } ?? directory
  }

  func stores(for profile: UUID?) -> LocalProfileStores {
    if let existing = stores[profile] { return existing }
    let local = LocalProfileStores(directory: directory(for: profile))
    stores[profile] = local
    return local
  }
}

/// Session and library for one regular profile. Background exchange uses only these
/// device-local stores and never needs a website data store, window or renderer.
struct LocalProfileStores: Sendable {
  let session: SessionStore
  let library: BrowsingLibraryStore

  init(directory: URL, session: SessionStore? = nil) {
    self.session = session ?? SessionStore(directory: directory)
    library = BrowsingLibraryStore(directory: directory)
  }

  struct Snapshot: Sendable {
    let session: BrowserSession
    let library: BrowsingLibrary

    func shared(id: UUID?, name: String) -> SharedProfile {
      SharedProfile(id: id, name: name, session: session, library: library)
    }
  }

  func load() async throws -> Snapshot {
    let restored: BrowserSession
    switch try await session.load(allowExtensionPages: true) {
    case .empty: restored = BrowserSession()
    case .restored(let value): restored = value
    case .recovered: throw SessionStoreError.corruptSnapshot
    }
    return try await Snapshot(session: restored, library: library.load())
  }

  /// Apply to the full local snapshot, preserving ordinary tabs, history and local selection.
  func save(_ shared: SharedProfile, over original: Snapshot) async throws -> Bool {
    if original.shared(id: shared.id, name: shared.name) == shared { return true }
    var workspace = original.session
    var pages = original.library
    try shared.apply(to: shared.id, session: &workspace, library: &pages)
    if workspace != original.session { try await session.save(workspace) }
    if pages != original.library { try await library.save(pages) }
    return try await load().shared(id: shared.id, name: shared.name) == shared
  }
}

/// Captures open profiles at folder selection. Unopened profiles contribute their saved
/// metadata without creating a window or starting a renderer.
struct WorkspaceJoin: Sendable {
  private var live: [SharedProfile] = []
  private var inactive: [(id: UUID?, name: String, stores: LocalProfileStores)] = []

  @MainActor init(browser: BrowserController) {
    let device = browser.deviceStorage
    let windows = [browser] + device.windows.allObjects.filter { $0 !== browser }
    for profile in browser.profiles {
      if let window = windows.first(where: { $0.profile.id == profile.id && $0.canShareProfile }) {
        live.append(window.currentSharedProfile)
      } else {
        inactive.append((profile.id, profile.name, device.stores(for: profile.id)))
      }
    }
  }

  func profiles(needingBaselineIn directory: URL? = nil) async throws -> [SharedProfile] {
    func needed(_ id: UUID?) -> Bool {
      directory.map { DeviceProfileCheckpoint.needsJoin(id, in: $0) } ?? true
    }
    var result = live.filter { needed($0.id) }
    for scope in inactive where needed(scope.id) {
      try Task.checkCancellation()
      // A damaged inactive store must not prevent healthy profiles from joining. Its
      // normal exchange also requires a readable session and library before publishing.
      do {
        let snapshot = try await scope.stores.load()
        result.append(snapshot.shared(id: scope.id, name: scope.name))
      } catch SessionStoreError.corruptSnapshot {
        continue
      } catch SessionStoreError.unsupportedVersion {
        continue
      }
    }
    try Task.checkCancellation()
    return result
  }
}
