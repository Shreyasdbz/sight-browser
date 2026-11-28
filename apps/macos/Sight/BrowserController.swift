// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation
import SightCore
import os

/// Coordinates one window. The selected page is realized on demand, not while decoding a session.
@MainActor
@Observable
final class BrowserController {
  struct PageState {
    var committedURL: URL?
    var isLoading = false
    var error: String?
  }

  private static let signposter = OSSignposter(
    subsystem: "com.sightbrowser.Sight", category: "Session")
  private let store: SessionStore
  private let saveSession: (BrowserSession) async throws -> Void
  private(set) var session = BrowserSession()
  private(set) var ready = false
  private(set) var sessionWarning: String?
  private(set) var focusRequest = 0
  var addressText = ""
  var addressIsFocused = false
  private var allowsWrites = true
  private var pendingWrite: Task<Void, Never>?
  private var pages: [UUID: PageDriver] = [:]
  private var pageState: [UUID: PageState] = [:]

  init(
    store: SessionStore? = nil, saveSession: ((BrowserSession) async throws -> Void)? = nil
  ) {
    let store = store ?? SessionStore(directory: Self.sessionDirectory())
    self.store = store
    self.saveSession = saveSession ?? { try await store.save($0) }
  }

  var selectedPage: PageDriver? { session.selectedID.flatMap { pages[$0] } }
  var status: PageState { session.selectedID.flatMap { pageState[$0] } ?? PageState() }
  var realizedPageCount: Int { pages.count }
  var selectedIndex: Int? { session.tabs.firstIndex { $0.id == session.selectedID } }

  var origin: String {
    guard let url = status.committedURL,
      let scheme = url.scheme?.lowercased(), let host = url.host
    else { return "No committed page" }
    let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(displayHost)\(port)"
  }

  /// Restores metadata and only wakes the selected page.
  func start() async {
    guard !ready else { return }
    let interval = Self.signposter.beginInterval("RestoreWindow")
    defer { Self.signposter.endInterval("RestoreWindow", interval) }
    do {
      switch try await store.load() {
      case .empty: break
      case .restored(let saved): session = saved
      case .recovered(let saved):
        session = saved
        allowsWrites = false
        sessionWarning =
          "Restored the previous session. Changes are not saved to protect the original files."
      }
    } catch {
      allowsWrites = false
      sessionWarning =
        "Sight could not read the saved session. The original files will not be changed."
    }
    if session.spaces.count == 1, session.tabs.isEmpty { session.open() }
    ready = true
    revealSelection()
  }

  /// Queues an empty tab and moves keyboard focus to its address field.
  func openTab() {
    guard ready else { return }
    session.open()
    revealSelection()
    focusAddress()
    save()
  }

  func selectTab(_ id: UUID) {
    guard ready, session.tab(id) != nil else { return }
    session.select(id)
    revealSelection()
    save()
  }

  func focusAddress() { focusRequest += 1 }

  func closeSelected() {
    guard let id = session.selectedID else { return }
    closeTab(id)
  }

  func closeTab(_ id: UUID) {
    guard ready, session.tab(id) != nil else { return }
    session.close(id)
    pages[id] = nil
    pageState[id] = nil
    if session.tabs.isEmpty || session.selectedID == id { session.open() }
    revealSelection()
    save()
  }

  func reopenTab() {
    guard ready, session.reopenLast() != nil else { return }
    revealSelection()
    save()
  }

  func stepSelection(_ delta: Int) {
    guard let index = selectedIndex else { return }
    let next = (index + delta + session.tabs.count) % session.tabs.count
    selectTab(session.tabs[next].id)
  }

  func moveSelected(towardStart: Bool) {
    guard ready, let id = session.selectedID,
      session.moveWithinSection(id, towardStart: towardStart)
    else { return }
    save()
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
    session.renameSpace(id, to: name)
    save()
  }

  func moveSpace(_ id: UUID, by offset: Int) {
    guard let index = session.spaces.firstIndex(where: { $0.id == id }) else { return }
    session.moveSpace(id, to: index + offset)
    save()
  }

  func moveTab(_ id: UUID, toSpace spaceID: UUID) {
    session.moveTab(id, toSpace: spaceID)
    revealSelection()
    save()
  }

  func togglePin(_ id: UUID) {
    guard let tab = session.tab(id) else { return }
    if tab.pin == nil { session.pinTab(id) } else { session.unpinTab(id) }
    save()
  }

  func toggleSelectedPin() {
    if let id = session.selectedID { togglePin(id) }
  }

  func goToPinHome(_ id: UUID) {
    guard let home = session.tab(id)?.pin?.home else { return }
    session.select(id)
    addressIsFocused = false
    addressText = session.tab(id)?.url?.absoluteString ?? ""
    realize(id).open(home)
    save()
  }

  func goToSelectedPinHome() {
    if let id = session.selectedID { goToPinHome(id) }
  }

  func createGroup(_ name: String, parentID: UUID?) {
    if session.createGroup(name, parentID: parentID) != nil { save() }
  }

  func renameGroup(_ id: UUID, to name: String) {
    session.renameGroup(id, to: name)
    save()
  }

  func moveGroup(_ id: UUID, by offset: Int) {
    session.moveGroup(id, by: offset)
    save()
  }

  func reparentGroup(_ id: UUID, under parentID: UUID?) {
    session.reparentGroup(id, under: parentID)
    save()
  }

  func groupTab(_ id: UUID, in groupID: UUID?) {
    session.groupTab(id, in: groupID)
    save()
  }

  /// Replaces the live workspace only after the imported snapshot is saved.
  func importWorkspace(_ imported: BrowserSession) async -> Bool {
    guard ready, allowsWrites else { return false }
    ready = false
    defer { ready = true }
    await flush()
    let write = Task { try await saveSession(imported) }
    pendingWrite = Task { _ = await write.result }
    do {
      try await write.value
    } catch {
      return false
    }
    pages.removeAll()
    pageState.removeAll()
    session = imported
    revealSelection()
    return true
  }

  /// Only a committed field submission may start a search or navigation.
  @discardableResult
  func submitAddress() -> Bool {
    guard ready else { return false }
    switch AddressIntent(text: addressText) {
    case .navigate(let url), .search(let url):
      let id = session.selectedID ?? session.open()
      realize(id).open(url)
      return true
    case .blocked:
      if let id = session.selectedID {
        pageState[id, default: PageState()].error = "Enter a web address or a search."
      }
      return false
    }
  }

  func goBack() { selectedPage?.goBack() }
  func goForward() { selectedPage?.goForward() }

  func reload() {
    guard let id = session.selectedID else { return }
    if selectedPage?.reload() == true { return }
    if let url = session.tabs.first(where: { $0.id == id })?.url {
      realize(id).open(url)
    }
  }

  func stop() {
    selectedPage?.stop()
    if let id = session.selectedID { pageState[id, default: PageState()].isLoading = false }
  }

  /// Drains the save queue, including snapshots submitted while waiting on a write.
  func flush() async {
    while let write = pendingWrite {
      await write.value
      if pendingWrite == write { return }
    }
  }

  private func revealSelection() {
    guard let tab = session.selectedID.flatMap(session.tab) else {
      addressText = ""
      return
    }
    addressText = tab.url?.absoluteString ?? ""
    if pages[tab.id] == nil, let url = tab.url { realize(tab.id).open(url) }
  }

  private func realize(_ id: UUID) -> PageDriver {
    if let existing = pages[id] { return existing }
    let interval = Self.signposter.beginInterval("RealizePage")
    defer { Self.signposter.endInterval("RealizePage", interval) }
    let page = PageDriver { [weak self] change in self?.receive(change, for: id) }
    pages[id] = page
    return page
  }

  private func receive(_ change: PageDriver.Change, for id: UUID) {
    guard ready, pages[id] != nil else { return }
    var state = pageState[id, default: PageState()]
    switch change {
    case .started:
      state = PageState(committedURL: state.committedURL, isLoading: true)
    case .committed(let url, let title), .finished(let url, let title),
      .sameDocument(let url, let title):
      state.committedURL = url
      if case .finished = change { state.isLoading = false }
      session.update(id, url: url, title: title)
      if session.selectedID == id, !addressIsFocused { addressText = url.absoluteString }
      save()
    case .titleChanged(let url, let title):
      guard state.committedURL == url,
        let tab = session.tab(id), tab.title != title
      else { return }
      session.update(id, url: url, title: title)
      save()
      return
    case .failed(let message):
      state.isLoading = false
      state.error = message
    case .terminated:
      state = PageState(error: "This page stopped unexpectedly. Reload to recover it.")
    }
    pageState[id] = state
  }

  private func save() {
    guard allowsWrites else { return }
    let snapshot = session
    let previous = pendingWrite
    pendingWrite = Task { [weak self, saveSession] in
      await previous?.value
      do {
        try await saveSession(snapshot)
      } catch {
        self?.sessionWarning =
          "Sight could not save this session. Your previous snapshot was preserved."
      }
    }
  }

  private static func sessionDirectory() -> URL {
    #if DEBUG
      if let path = ProcessInfo.processInfo.environment["SIGHT_TEST_SESSION_PATH"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif
    return URL.applicationSupportDirectory.appendingPathComponent(
      "Sight/LocalSession", isDirectory: true)
  }
}
