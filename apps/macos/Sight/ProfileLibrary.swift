// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation
import SightCore

/// The live history, bookmarks and Reading List for one regular profile. All its open
/// windows edit this value on the main actor and append disk snapshots to the same queue.
@MainActor @Observable
final class ProfileLibrary {
  let store: BrowsingLibraryStore
  var pages = BrowsingLibrary()
  private(set) var warning: String?
  private(set) var allowsWrites = true
  private(set) var importing = false
  @ObservationIgnored var pendingWrite: Task<Void, Never>?
  @ObservationIgnored private var initialLoad: Task<Void, Never>?
  private var deferredSave = false

  init(store: BrowsingLibraryStore) { self.store = store }

  func load() async {
    if let initialLoad { await initialLoad.value; return }
    let task = Task {
      do { pages = try await store.load() }
      catch {
        allowsWrites = false
        warning = "Sight could not read the browsing library. Its file will not be changed."
      }
    }
    initialLoad = task
    await task.value
  }

  func save() {
    guard allowsWrites else { return }
    if importing {
      deferredSave = true
      return
    }
    let snapshot = pages
    let previous = pendingWrite
    pendingWrite = Task {
      await previous?.value
      do {
        try await store.save(snapshot)
        warning = nil
      } catch {
        warning = "Sight could not save changes to the browsing library."
      }
    }
  }

  func saveBookmarkChange(
    _ change: @escaping @Sendable (inout BrowsingLibrary) -> Bool
  ) async -> Bool {
    guard allowsWrites, !importing else { return false }
    importing = true
    let previous = pendingWrite
    let original = pages
    let write = Task {
      await previous?.value
      defer {
        importing = false
        if deferredSave {
          deferredSave = false
          save()
        }
      }
      let updated = await Task.detached(priority: .userInitiated) {
        var candidate = original
        return change(&candidate) ? candidate : nil
      }.value
      guard let updated else { return true }
      do {
        try await store.save(updated)
        pages.useSavedBookmarks(from: updated)
        warning = nil
        return true
      } catch {
        warning = "Could not save the bookmark change. You can try again."
        return false
      }
    }
    pendingWrite = Task { _ = await write.value }
    return await write.value
  }
}
