// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation
import SightCore

/// The device's open regular windows. Session contents and provider data have their own stores.
@MainActor
@Observable
final class BrowserWindows {
  struct Record: Codable, Identifiable, Equatable {
    let id: UUID
    var profile: UUID?
    var sessionID: UUID? { id == BrowserWindows.original ? nil : id }
  }

  private struct Roster: Codable {
    var version = 1
    let windows: [Record]
    let pendingRemoval: Set<UUID>?
  }

  nonisolated static let original = UUID(uuidString: "E41FBCA8-E7A7-4D4A-AAB7-C82C272DA3ED")!
  let device: DeviceProfileStorage
  private let enableExtensions: Bool
  private let file: URL
  private(set) var records: [Record]
  private var pendingRemoval: Set<UUID> = []
  private var canWrite = true
  private(set) var warning: String?
  // A native close still releases its pages if the roster volume becomes unwritable.
  private var closedThisRun: Set<UUID> = []
  private var closingAfterMove: Set<UUID> = []
  private var controllers: [UUID: BrowserController] = [:]
  private var starts: [UUID: Task<Void, Never>] = [:]
  private var opens: [UUID: Task<UUID?, Never>] = [:]
  private var cleanup: [UUID: Task<Void, Never>] = [:]
  private(set) var quitting = false
  private(set) var lastWindowClosed = false

  init(device: DeviceProfileStorage, enableExtensions: Bool) {
    self.device = device
    self.enableExtensions = enableExtensions
    file = device.directory.appendingPathComponent("open-windows.json")
    let original = [Record(id: Self.original, profile: nil)]
    do {
      let roster = try JSONDecoder().decode(Roster.self, from: Data(contentsOf: file))
      let ids = Set(roster.windows.map(\.id))
      let removal = roster.pendingRemoval ?? []
      guard !removal.contains(Self.original), removal.isDisjoint(with: ids), roster.version == 1, !roster.windows.isEmpty,
        ids.count == roster.windows.count
      else { throw SessionStoreError.corruptSnapshot }
      pendingRemoval = removal
      records = roster.windows
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      records = original
    } catch {
      records = original
      canWrite = false
      warning = "Sight could not restore the window list. The saved list is preserved."
    }
  }

  var first: UUID { records.first { !closedThisRun.contains($0.id) && !closingAfterMove.contains($0.id) }!.id }

  func controller(for id: UUID) -> BrowserController? {
    guard !closedThisRun.contains(id), !closingAfterMove.contains(id), let record = records.first(where: { $0.id == id }) else { return nil }
    if let browser = controllers[id] { return browser }
    let profile = device.profiles.first { $0.id == record.profile }
      ?? BrowserController.Profile(id: record.profile, name: "Recovered Profile")
    let browser = BrowserController(deviceStorage: device, windowID: record.sessionID, profile: profile,
                                    enableExtensions: enableExtensions)
    browser.windowRoster = self
    controllers[id] = browser
    browser.didRestoreProfile = { [weak self, weak browser] in
      guard let self, let browser, let index = records.firstIndex(where: { $0.id == id }),
        records[index].profile != browser.profile.id else { return }
      var updated = records
      updated[index].profile = browser.profile.id
      do { try commit(updated) } catch { browser.reportWindowWarning("Sight could not save this window’s active profile.") }
    }
    return browser
  }

  func start(_ id: UUID) async {
    guard !quitting else { return }
    await cleanup[id]?.value
    if id == first { lastWindowClosed = false }
    if let start = starts[id] { await start.value; return }
    guard let browser = controller(for: id), !browser.ready else { return }
    let start = Task {
      await browser.start()
      if id == first {
        for retired in pendingRemoval where cleanup[retired] == nil { await removeSavedWindow(retired) }
      }
      if let warning { browser.reportWindowWarning(warning) }
    }
    starts[id] = start
    await start.value
    starts[id] = nil
  }

  func open(from source: BrowserController) async -> UUID? {
    guard !quitting else { return nil }
    if lastWindowClosed { return first }
    guard canWrite, source.ready, device.windows.contains(source) else { return nil }
    let id = UUID()
    let profile = source.profile.id
    let session = source.session
    let store = device.stores(for: profile).session
    let open = Task<UUID?, Never> {
      do {
        _ = try await store.createWindow(from: session, id: id)
        do { try commit(records + [Record(id: id, profile: profile)]) } catch {
          try await store.closeWindow(id)
          throw error
        }
        return id
      } catch {
        source.reportWindowWarning("Sight could not save the new window.")
        return nil
      }
    }
    opens[id] = open
    let result = await open.value
    opens[id] = nil
    return result
  }

  private(set) var draggedTab: SidebarRowPayload?

  func beginDragging(_ item: SidebarRowPayload, from source: BrowserController) {
    guard controllers[item.window] === source, eligibleDragSource(item) != nil else { return }
    draggedTab = item
  }

  func endDragging(_ item: SidebarRowPayload) {
    if draggedTab == item { draggedTab = nil }
  }

  func dragSource(_ item: SidebarRowPayload, droppingInto target: BrowserController? = nil) -> BrowserController? {
    guard item == draggedTab, let source = eligibleDragSource(item) else { return nil }
    if let target {
      guard target !== source, target.profile.id == item.profile, target.acceptsWindowTransfer,
        device.windows.contains(target) else { return nil }
    }
    return source
  }

  private func eligibleDragSource(_ item: SidebarRowPayload) -> BrowserController? {
    guard !quitting, let source = controllers[item.window], source.acceptsWindowTransfer,
      item.profile == source.profile.id, item.space == source.session.selectedSpaceID, item.siblings == .tabs,
      case .tab(let id) = item.row, source.session.tabs.contains(where: { $0.id == id && $0.canMoveToAnotherWindow })
    else { return nil }
    return source
  }

  private func searchTarget(_ id: UUID, from source: BrowserController) -> BrowserController? {
    guard !quitting, let target = controllers[id], target !== source, target.ready,
      target.profile.id == source.profile.id, !target.isPrivateSelection, target.browserWindow != nil
    else { return nil }
    return target
  }

  func addressWindows(from source: BrowserController) -> [LocalAddressMatch.Window] {
    records.compactMap { record in
      searchTarget(record.id, from: source).map { .init(id: record.id, session: $0.session) }
    }
  }

  func paletteWindows(from source: BrowserController) -> [PaletteSearch.Window] {
    records.enumerated().compactMap { index, record in
      searchTarget(record.id, from: source)?.paletteWindowSnapshot(id: record.id, number: index + 1)
    }
  }

  @discardableResult
  func activateTab(_ tab: UUID, in id: UUID, from source: BrowserController) -> Bool {
    guard source.ready, !source.isPrivateSelection, let target = searchTarget(id, from: source),
      target.session.tab(tab)?.isSearchableFromAnotherWindow == true,
      let window = target.browserWindow, window.attachedSheet == nil else { return false }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    target.selectTab(tab)
    target.focusSelectedPaneContent()
    return true
  }

  struct TabDestination: Identifiable {
    let id: UUID
    let label: String
  }

  func destinations(from source: BrowserController) -> [TabDestination] {
    guard !quitting, source.acceptsWindowTransfer else { return [] }
    return records.enumerated().compactMap { index, record in
      guard let target = controllers[record.id], target !== source, target.acceptsWindowTransfer,
        target.profile.id == source.profile.id else { return nil }
      let tab = target.session.selectedID.flatMap(target.session.tab)
      let webTab = tab.flatMap { $0.isLocalDocument ? nil : $0 }
      let name = webTab?.displayTitle ?? webTab?.url?.host ?? target.session.selectedSpace.name
      return TabDestination(id: record.id, label: "Window \(index + 1) — \(name)")
    }
  }

  /// A new window becomes visible only after its initial blank has been replaced.
  func moveTab(_ tab: UUID, from source: BrowserController, to destination: UUID?) async -> UUID? {
    guard !quitting, !lastWindowClosed, device.windows.contains(source), source.acceptsWindowTransfer,
      source.session.tab(tab)?.canMoveToAnotherWindow == true
    else { return nil }
    if let destination {
      guard let target = controllers[destination],
        await source.moveTab(tab, toWindow: target) else { return nil }
      return quitting || controllers[destination] !== target ? nil : destination
    }
    let profile = source.profile.id
    let space = source.session.selectedSpaceID
    guard let id = await open(from: source), let target = controller(for: id) else { return nil }
    await start(id)
    guard !quitting, source.profile.id == profile, source.session.selectedSpaceID == space,
      let blank = target.session.selectedID, await source.moveTab(tab, toWindow: target, replacingBlank: blank)
    else {
      close(id)
      return nil
    }
    return quitting || controllers[id] !== target ? nil : id
  }

  /// Preserve the last window on ordinary close for the next launch. Quit preserves every window.
  func close(_ id: UUID) {
    guard !quitting, let browser = controllers.removeValue(forKey: id) else { return }
    if draggedTab?.window == id { draggedTab = nil }
    browser.didRestoreProfile = nil
    device.windows.remove(browser)
    if device.lastKeyBrowser === browser { device.lastKeyBrowser = nil }
    let hasSibling = records.contains { $0.id != id && !closedThisRun.contains($0.id) && !closingAfterMove.contains($0.id) }
    let transfer = browser.transferring
    var deleteFiles = false
    if !hasSibling {
      lastWindowClosed = true
    } else if transfer != nil {
      // A move waiting for its turn will see the missing controller. If the store is
      // already committing, keep the destination restorable until both owners are durable.
      closingAfterMove.insert(id)
    } else {
      deleteFiles = retire(id)
    }
    let start = starts[id]
    cleanup[id] = Task {
      _ = await transfer?.value
      if closingAfterMove.remove(id) != nil { deleteFiles = retire(id) }
      await start?.value
      await browser.finishClosingWindow()
      if deleteFiles, let window = browser.windowID { await removeSavedWindow(window) }
      cleanup[id] = nil
    }
  }

  private func retire(_ id: UUID) -> Bool {
    closedThisRun.insert(id)
    do {
      let removed = closedThisRun.subtracting([Self.original])
      try commit(records.filter { !closedThisRun.contains($0.id) }, removing: pendingRemoval.union(removed))
      closedThisRun.remove(id)
      return true
    } catch {
      let message = "Sight could not save the closed window. It may reopen at the next launch."
      warning = message
      controllers.values.first?.reportWindowWarning(message)
      return false
    }
  }

  func beginQuit() { quitting = true }

  func prepareToQuit() async {
    beginQuit()
    for open in Array(opens.values) { _ = await open.value }
    for start in Array(starts.values) { await start.value }
    for task in Array(cleanup.values) { await task.value }
    for browser in Array(controllers.values) { await browser.finishClosingWindow() }
  }

  private func removeSavedWindow(_ id: UUID) async {
    do {
      for profile in device.profiles { try await device.stores(for: profile.id).session.closeWindow(id) }
      try commit(records, removing: pendingRemoval.subtracting([id]))
    } catch {
      let message = "Sight will retry removing the closed window’s saved data at the next launch."
      warning = message
      controllers.values.first?.reportWindowWarning(message)
    }
  }

  private func commit(_ updated: [Record], removing: Set<UUID>? = nil) throws {
    guard canWrite else { throw SessionStoreError.corruptSnapshot }
    let remaining = removing ?? pendingRemoval
    let data = try JSONEncoder().encode(Roster(windows: updated, pendingRemoval: remaining.isEmpty ? nil : remaining))
    try FileManager.default.createDirectory(at: device.directory, withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
    records = updated
    pendingRemoval = remaining
  }
}
