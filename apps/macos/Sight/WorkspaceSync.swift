// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore

/// Coalesces edits and provider notifications into one exchange at a time. A periodic pass
/// recovers missed events, unavailable mounts and changes made before the window became active.
@MainActor @Observable
final class WorkspaceSync {
  private let browser: BrowserController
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
  private var lastProfile: SharedProfile?
  private var joiningProfile: SharedProfile?

  init(browser: BrowserController, locations: WorkspaceLocation) {
    self.browser = browser
    self.locations = locations
  }

  func start() {
    guard !started else { return }
    started = true
    joiningProfile = browser.currentSharedProfile
    browser.workspaceDidChange = { [weak self] in self?.request() }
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
    let beforeSelection = browser.currentSharedProfile
    selectionError = nil
    scheduled?.cancel()
    scheduled = nil
    running?.cancel()
    await running?.value
    do {
      let target: WorkspaceLocation.Destination
      if let url {
        target = try await locations.choose(url, joiningFrom: beforeSelection)
      } else {
        target = try await locations.useCloud(joiningFrom: beforeSelection)
      }
      display(target)
      lastProfile = nil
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

  private func exchange(force: Bool) async {
    guard browser.ready, force || browser.currentSharedProfile != lastProfile else { return }
    do {
      guard let target = try await locations.resolve(joiningFrom: joiningProfile) else {
        path = nil
        custom = false
        watch(nil)
        status = "Saved on this Mac. iCloud Drive is unavailable."
        return
      }
      try Task.checkCancellation()
      display(target)
      do {
        let profileID = browser.profile.id
        let accepted = try await browser.synchronizeProfile(
          with: target.folder, online: target.unavailable == nil)
        try Task.checkCancellation()
        if accepted {
          joiningProfile = nil
          // The user may edit again while the receipt is being written. Capture the acknowledged
          // catalog from the checkpoint rather than swallowing that newer edit.
          lastProfile = try await target.folder.lastAcknowledgedProfile(id: profileID)
          status = "Saved to the workspace folder."
        } else {
          status = "Waiting for the local profile to finish saving."
        }
      } catch {
        if let unavailable = target.unavailable {
          switch unavailable {
          case .differentDirectory, .differentAccount:
            status = "Workspace changed. Choose the folder to resume syncing."
          default: status = "Folder offline. Changes are saved on this Mac."
          }
        } else {
          throw error
        }
      }
    } catch is CancellationError {
    } catch SharedProfileFolder.FolderError.awaitingDownload {
      status = "Waiting for the provider to download workspace files."
    } catch {
      status = "Sync unavailable. Changes are saved on this Mac."
    }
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
