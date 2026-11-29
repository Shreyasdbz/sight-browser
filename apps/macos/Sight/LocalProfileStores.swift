// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

/// All windows currently presenting a profile publish catalog edits and queue disk writes here.
@MainActor
final class ProfileWindowSessions {
  var catalog: SpaceCatalog?
  var durableCatalog: SpaceCatalog?
  var pendingWrite: Task<Void, Never>?
}

/// Owns one session writer and one library writer per profile for all windows on this Mac.
@MainActor
final class DeviceProfileStorage {
  let directory: URL
  private var stores: [UUID?: LocalProfileStores]

  let windows = NSHashTable<BrowserController>.weakObjects()
  var inactiveWrite: Task<Bool, Error>?

  init(directory: URL, defaultSession: SessionStore? = nil) {
    self.directory = directory
    stores = [nil: LocalProfileStores(directory: directory, session: defaultSession)]
  }

  func window(in profile: UUID?, excluding current: BrowserController? = nil) -> BrowserController? {
    windows.allObjects.filter { $0 !== current && $0.profile.id == profile }.min {
      ($0.windowID?.uuidString ?? "") < ($1.windowID?.uuidString ?? "")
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
