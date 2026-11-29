// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore

/// Coalesces edits and provider notifications into one exchange at a time. A periodic pass
/// recovers missed events, unavailable mounts and changes made before the window became active.
@MainActor @Observable
final class WorkspaceSync {
  private var browser: BrowserController
  private let locations: WorkspaceLocation
  private(set) var status = "Checking workspace folder…"
  private(set) var path: String?
  private(set) var custom = false
  private(set) var requiresSelection = false
  private(set) var selectionError: String?
  private(set) var changing = false
  private var started = false
  @ObservationIgnored private var scheduled: Task<Void, Never>?
  @ObservationIgnored private var running: Task<Void, Never>?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
  private var watchPath: String?
  private var pending = false
  private var force = false
  private var needsInactiveExchange = true
  private var lastProfile: SharedProfile?
  private var join: WorkspaceJoin?
  private var joiningIndex: SharedWorkspaceIndex?
  private var lastIndex: SharedWorkspaceIndex?
  private var indexReceipt: Task<Void, Error>?

  init(browser: BrowserController, locations: WorkspaceLocation) {
    self.browser = browser
    self.locations = locations
  }

  /// Keep one provider exchange when the window that started it closes.
  func follow(_ next: BrowserController) {
    guard next !== browser else { return }
    browser.workspaceDidChange = nil
    browser = next
    lastProfile = nil
    guard started else { return }
    running?.cancel()
    browser.workspaceDidChange = { [weak self] allProfiles in self?.request(force: allProfiles) }
    request(force: true)
  }

  func start() {
    guard !started else { return }
    started = true
    join = WorkspaceJoin(browser: browser)
    joiningIndex = try? browser.workspaceIndex()
    browser.appearance.didChange = { [weak self] in self?.request() }
    browser.workspaceDidChange = { [weak self] allProfiles in self?.request(force: allProfiles) }
    request(force: true)
    timer = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        self?.request(force: true)
      }
    }
  }

  /// Quit drains the browser’s local writes even when a file provider cannot answer.
  func stop() {
    started = false
    browser.workspaceDidChange = nil
    browser.appearance.didChange = nil
    timer?.cancel()
    scheduled?.cancel()
    scheduled = nil
    watcher?.cancel()
    watcher = nil
    watchPath = nil
    running?.cancel()
  }

  func request(force: Bool = false) {
    guard started else { return }
    pending = true
    self.force = self.force || force
    guard !changing, running == nil, scheduled == nil else { return }
    scheduled = Task {
      do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
      scheduled = nil
      guard started, !changing else { return }
      let forced = self.force
      pending = false
      self.force = false
      running = Task {
        await exchange(force: forced)
        running = nil
        if pending { request() }
      }
    }
  }

  /// Switching a folder waits for the old exchange before establishing a fresh migration baseline.
  func select(_ url: URL?) async {
    guard !changing else { return }
    changing = true
    let beforeSelection = WorkspaceJoin(browser: browser)
    let indexBeforeSelection = try? browser.workspaceIndex()
    selectionError = nil
    scheduled?.cancel()
    scheduled = nil
    running?.cancel()
    await running?.value
    do {
      let profiles = try await beforeSelection.profiles()
      let target: WorkspaceLocation.Destination
      if let url {
        target = try await locations.choose(
          url, joiningFrom: profiles, index: indexBeforeSelection)
      } else {
        target = try await locations.useCloud(
          joiningFrom: profiles, index: indexBeforeSelection)
      }
      display(target)
      join = nil
      lastProfile = nil
      joiningIndex = indexBeforeSelection
      lastIndex = nil
      status = "Syncing saved profile…"
    } catch WorkspaceLocation.LocationError.localStorageOverlap {
      selectionError = "Choose a folder outside Sight’s local browser data."
    } catch WorkspaceLocation.LocationError.needsDrive {
      selectionError = "iCloud Drive is unavailable on this Mac."
    } catch {
      selectionError = "Sight couldn’t use that folder. Your current location is preserved."
    }
    changing = false
    request(force: true)
  }

  /// A forced pass must check every profile. Carry an unfinished check into the next
  /// pass so an active-profile edit cannot clear another profile’s warning.
  func exchange(force: Bool) async {
    if force { needsInactiveExchange = true }
    guard browser.ready else { return }
    do {
      let index = try browser.workspaceIndex()
      guard needsInactiveExchange || browser.currentSharedProfile != lastProfile || index != lastIndex else {
        return
      }
      guard
        let target = try await locations.resolve(joiningFrom: join, index: joiningIndex)
      else {
        path = nil
        custom = false
        watch(nil)
        status = "Saved on this Mac. iCloud Drive is unavailable."
        return
      }
      try Task.checkCancellation()
      // Older bindings may have joined only the original window's profile.
      if let join {
        try await target.folder.stageMissingBaselines(from: join)
        self.join = nil
      }
      display(target)
      var waitingForDownload = false
      var activeError: Error?
      var saved = false
      let profileID = browser.profile.id
      do {
        saved = try await browser.synchronizeProfile(
          with: target.folder, online: target.unavailable == nil)
        if saved {
          // A newer edit can arrive between the local write and its receipt.
          lastProfile = try await target.folder.lastAcknowledgedProfile(id: profileID)
        }
      } catch SharedProfileFolder.FolderError.awaitingDownload {
        waitingForDownload = true
      } catch { activeError = error }
      try Task.checkCancellation()
      var otherError: Error?
      if needsInactiveExchange, target.unavailable == nil {
        do {
          let othersSaved = try await exchangeOtherProfiles(in: target.folder)
          needsInactiveExchange = !othersSaved
          saved = saved && othersSaved
        } catch SharedProfileFolder.FolderError.awaitingDownload {
          waitingForDownload = true
        } catch { otherError = error }
      }
      try Task.checkCancellation()
      do {
        let indexSaved = try await synchronizeIndex(in: target)
        saved = saved && indexSaved
      } catch SharedProfileFolder.FolderError.awaitingDownload {
        waitingForDownload = true
      }
      try Task.checkCancellation()
      if let reason = target.unavailable {
        switch reason {
        case .differentDirectory, .differentAccount:
          status = "Workspace changed. Choose the folder to resume syncing."
        default: status = "Folder offline. Changes are saved on this Mac."
        }
        return
      }
      if let activeError { throw activeError }
      if let otherError {
        if otherError is CancellationError { throw otherError }
        status = "Some profiles couldn’t sync. Sight will retry."
        return
      }
      if waitingForDownload { throw SharedProfileFolder.FolderError.awaitingDownload }
      status =
        saved ? "Saved to the workspace folder." : "Waiting for the local profile to finish saving."
    } catch is CancellationError {
    } catch SharedProfileFolder.FolderError.awaitingDownload {
      status = "Waiting for the provider to download workspace files."
    } catch {
      status = "Sync unavailable. Changes are saved on this Mac."
    }
  }

  private func synchronizeIndex(in target: WorkspaceLocation.Destination) async throws -> Bool {
    let input = try browser.workspaceIndex()
    var providerError: Error?
    let offer: SharedWorkspaceIndex?
    do {
      offer = try await target.folder.prepareIndex(
        input, joiningFrom: joiningIndex, online: target.unavailable == nil)
    } catch {
      try Task.checkCancellation()
      guard let cached = try await target.folder.cachedIndex(for: input) else { throw error }
      offer = cached
      providerError = error
    }
    guard let offered = offer else { return false }
    try Task.checkCancellation()
    guard try browser.workspaceIndex() == input else {
      request(force: true)
      return false
    }
    let applied = try browser.applyWorkspaceIndex(offered)
    if applied != input {
      let receipt = Task { try await target.folder.acknowledgeIndex(applied) }
      indexReceipt = receipt
      defer { indexReceipt = nil }
      try await receipt.value
    }
    lastIndex = applied
    joiningIndex = nil
    if let providerError { throw providerError }
    return true
  }

  /// Drain just the device-local receipt at quit, independently of any provider request.
  func flushLocalReceipt() async { _ = await indexReceipt?.result }

  private func exchangeOtherProfiles(in folder: SharedProfileFolder) async throws -> Bool {
    let listing = try await folder.list()
    let localIDs = browser.profiles.map(\.id)
    let known = Set(localIDs)
    let ids = localIDs + listing.namedIDs.filter { !known.contains($0) }.map(Optional.some)
    var firstError: Error?
    var waitingForDownload = false
    var saved = true
    for id in ids where id != browser.profile.id {
      try Task.checkCancellation()
      do {
        let received = try await browser.synchronizeInactiveProfile(
          id, with: folder, listing: listing)
        saved = saved && received
      } catch SharedProfileFolder.FolderError.awaitingDownload {
        waitingForDownload = true
      } catch {
        // Report the error after healthy siblings have had a chance to sync.
        if firstError == nil { firstError = error }
      }
    }
    if let firstError { throw firstError }
    if waitingForDownload { throw SharedProfileFolder.FolderError.awaitingDownload }
    return saved
  }

  private func display(_ target: WorkspaceLocation.Destination) {
    path = target.url.path
    custom = target.custom
    requiresSelection =
      target.unavailable == .differentAccount || target.unavailable == .differentDirectory
      || target.unavailable == .missingFolder
    watch(target.unavailable == nil ? target.url : nil)
  }

  private func watch(_ url: URL?) {
    guard url?.path != watchPath else { return }
    watcher?.cancel()
    watcher = nil
    watchPath = nil
    guard let url else { return }
    let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
    source.setEventHandler { [weak self] in self?.request(force: true) }
    source.setCancelHandler { close(fd) }
    source.resume()
    watcher = source
    watchPath = url.path
  }
}
