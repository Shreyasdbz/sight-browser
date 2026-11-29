// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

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
