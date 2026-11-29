// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A bad or unsupported file is never replaced implicitly by the store.
public enum SessionStoreError: Error, Equatable, Sendable {
  /// The on-disk schema is not supported by this version of Sight.
  case unsupportedVersion(Int)
  /// A snapshot could not be decoded or violated the session invariants.
  case corruptSnapshot
  /// An additional window was closed or never created in this profile.
  case unknownWindow
}

/// The provenance of a restored window's state.
public enum SessionLoad: Equatable, Sendable {
  case empty
  case restored(BrowserSession)
  /// The primary was absent or corrupt. The result came from the previous valid snapshot.
  case recovered(BrowserSession)
}

/// Serializes reads and atomic writes for the device-local windows of one regular profile.
/// Clients must use a single store per directory and must not edit its files concurrently.
public actor SessionStore {
  private let directory: URL
  private var windowsDirectory: URL {
    directory.appendingPathComponent("Windows", isDirectory: true)
  }
  private let write: @Sendable (Data, URL) throws -> Void

  /// Creates a store for the given profile directory; the directory is created on save.
  public init(directory: URL) {
    self.init(directory: directory, write: { try $0.write(to: $1, options: .atomic) })
  }

  init(directory: URL, write: @escaping @Sendable (Data, URL) throws -> Void) {
    self.directory = directory
    self.write = write
  }

  private func files(for window: UUID?) throws -> (primary: URL, backup: URL) {
    let root: URL
    if let window {
      root = windowsDirectory.appendingPathComponent(window.uuidString, isDirectory: true)
      do {
        let attributes = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else {
          throw SessionStoreError.corruptSnapshot
        }
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        throw SessionStoreError.unknownWindow
      }
    } else {
      root = directory
    }
    return (
      root.appendingPathComponent("session.json"),
      root.appendingPathComponent("session.previous.json")
    )
  }

  /// Commits a new regular window in the source's selected Space. Its pins start at their
  /// saved homes. Supply the existing window ID when it first enters another profile.
  /// An existing record is never replaced. The UUID is returned after the initial tab is durable.
  public func createWindow(from source: BrowserSession, id: UUID = UUID()) throws -> UUID {
    try finishPendingTabMove()
    var fresh = BrowserSession()
    fresh.applySharedSpaces(source.sharedSpaces)
    fresh.selectSpace(source.selectedSpaceID)
    fresh.open()
    let destination = windowsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    let stage = windowsDirectory.appendingPathComponent(
      "." + id.uuidString + ".opening", isDirectory: true)
    let files = FileManager.default
    try files.createDirectory(at: windowsDirectory, withIntermediateDirectories: true)
    try files.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: stage) }
    try write(WorkspaceArchive.encodeSnapshot(fresh), stage.appendingPathComponent("session.json"))
    try files.moveItem(at: stage, to: destination)
    return id
  }

  /// Lists committed additional windows without decoding tabs. Best-effort cleanup retries
  /// on each enumeration so a locked retired record cannot prevent healthy windows reopening.
  public func additionalWindows() throws -> [UUID] {
    let entries: [URL]
    let files = FileManager.default
    do {
      entries = try files.contentsOfDirectory(
        at: windowsDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return []
    }
    var ids: [UUID] = []
    for entry in entries {
      let name = entry.lastPathComponent
      let properties = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard properties.isDirectory == true, properties.isSymbolicLink != true else { continue }
      if let id = UUID(uuidString: name), id.uuidString == name {
        ids.append(id)
      } else if name.hasPrefix("."),
        let id = UUID(uuidString: String(name.dropFirst().prefix(36))),
        name == "." + id.uuidString + ".opening" || name == "." + id.uuidString + ".closing"
      {
        try? files.removeItem(at: entry)
      }
    }
    return ids.sorted { $0.uuidString < $1.uuidString }
  }

  /// Atomically retires an additional window and its recovery file. A late save cannot
  /// recreate it. A retry or the next enumeration finishes interrupted cleanup.
  public func closeWindow(_ id: UUID) throws {
    try finishPendingTabMove()
    let files = FileManager.default
    let active = windowsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    let retired = windowsDirectory.appendingPathComponent(
      "." + id.uuidString + ".closing", isDirectory: true)
    do {
      try files.moveItem(at: active, to: retired)
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      // Already retired, possibly by an interrupted close.
    }
    do {
      try files.removeItem(at: retired)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return
    }
  }

  /// Loads the primary, falling back to the last valid snapshot only for a missing or corrupt file.
  /// Throws for unsupported schemas or I/O failures so callers do not replace the original.
  /// Opt in to retaining extension URLs only if the caller checks availability before opening them.
  /// A nil window selects the original window. A missing additional window throws unknownWindow.
  public func load(window: UUID? = nil, allowExtensionPages: Bool = false) throws -> SessionLoad {
    let (primary, backup) = try files(for: window)
    func decode(_ data: Data) throws -> BrowserSession {
      var session = try WorkspaceArchive.decodeSnapshot(data)
      if !allowExtensionPages { session.discardUnavailableExtensionPages { _ in false } }
      return session
    }
    if let move = try pendingTabMove() {
      // The journal is the commit point. Both windows can restore even on a full volume.
      try? install(move)
      if move.source.window == window { return .restored(try decode(move.source.snapshot)) }
      if move.destination.window == window {
        return .restored(try decode(move.destination.snapshot))
      }
    }
    let bytes = try read(primary)
    if let bytes {
      do {
        return .restored(try decode(bytes))
      } catch SessionStoreError.corruptSnapshot {
        guard let previous = try read(backup) else { throw SessionStoreError.corruptSnapshot }
        return .recovered(try decode(previous))
      }
    }
    guard let previous = try read(backup) else {
      if window != nil { throw SessionStoreError.corruptSnapshot }
      return .empty
    }
    return .recovered(try decode(previous))
  }

  /// Opens the profile's original window. On first use, commits the initial blank tab so
  /// leaving and reopening an untouched profile restores its selection. Existing files
  /// retain the same recovery and extension-page behavior as a read-only load.
  public func openPrimaryWindow(allowExtensionPages: Bool = false) throws -> SessionLoad {
    let existing = try load(allowExtensionPages: allowExtensionPages)
    guard case .empty = existing else { return existing }
    var fresh = BrowserSession()
    fresh.open()
    try save(fresh)
    return .restored(fresh)
  }

  /// Saves only non-private metadata and keeps the preceding primary as a recovery snapshot.
  /// If saving fails, the primary remains unchanged. A corrupt or unsupported primary is protected.
  /// On explicit uninstall, removes the given profile-bound extension host from both snapshots.
  /// When a secondary window changes shared definitions, pass `updatingPrimarySpaces` to
  /// publish them in the profile's original snapshot as part of the same serialized operation.
  public func save(
    _ session: BrowserSession, window: UUID? = nil, uninstallingExtensionHost host: String? = nil,
    updatingPrimarySpaces: Bool = false
  ) throws {
    try finishPendingTabMove()
    let (primary, backup) = try files(for: window)
    var session = session
    if let host { session.discardUninstalledExtensionPages(host: host) }
    let bytes = try WorkspaceArchive.encodeSnapshot(session)
    let existing = try read(primary)
    let changed = existing != bytes
    let publishCatalog = window != nil && updatingPrimarySpaces
    if !changed, host == nil, !publishCatalog { return }
    let precedingPrimary = changed ? existing : nil
    let recovery = try precedingPrimary ?? read(backup)
    if window != nil, existing == nil, recovery == nil { throw SessionStoreError.corruptSnapshot }
    if let recovery {
      var previous = try WorkspaceArchive.decodeSnapshot(recovery)
      if let host, previous.discardUninstalledExtensionPages(host: host) {
        try write(WorkspaceArchive.encodeSnapshot(previous), backup)
      } else if precedingPrimary != nil {
        try write(recovery, backup)
      }
    }
    if changed {
      if window == nil {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      try write(bytes, primary)
    }
    if publishCatalog {
      do {
        try savePrimarySpaces(SpaceCatalog(session))
      } catch {
        // The profile's original snapshot is the commit point. Restore the preceding
        // local snapshot, including any removal of an uninstalled extension's pages.
        if changed, let previous = try read(backup) { try write(previous, primary) }
        throw error
      }
    }
  }

  /// Scrubs an explicitly uninstalled extension from saved windows, including windows currently
  /// browsing another profile. Edits each valid snapshot in place to preserve its recovery history.
  /// Unreadable snapshots stay intact. Other windows are cleaned before the error is reported.
  public func discardUninstalledExtensionPages(host: String) throws {
    try finishPendingTabMove()
    var firstError: Error?
    for window in [nil] + (try additionalWindows()).map(Optional.some) {
      let (primary, backup) = try files(for: window)
      for file in [primary, backup] {
        do {
          guard let data = try read(file) else { continue }
          var saved = try WorkspaceArchive.decodeSnapshot(data)
          if saved.discardUninstalledExtensionPages(host: host) {
            try write(WorkspaceArchive.encodeSnapshot(saved), file)
          }
        } catch {
          if firstError == nil { firstError = error }
        }
      }
    }
    if let firstError { throw firstError }
  }

  /// Reads the authoritative Space definitions even if the original window is closed.
  /// Returns nil for a fresh profile and throws when its original needs recovery.
  public func primarySpaces() throws -> SpaceCatalog? {
    try originalForCatalog().map(SpaceCatalog.init)
  }

  private func originalForCatalog() throws -> BrowserSession? {
    switch try load(allowExtensionPages: true) {
    case .empty: return nil
    case .restored(let saved): return saved
    case .recovered: throw SessionStoreError.corruptSnapshot
    }
  }

  private func savePrimarySpaces(_ catalog: SpaceCatalog) throws {
    var original = try originalForCatalog() ?? BrowserSession()
    guard SpaceCatalog(original) != catalog else { return }
    catalog.apply(to: &original)
    try save(original)
  }

  private func read(_ url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }

}

extension SessionStore {
  private struct MovedWindow: Codable {
    let window: UUID?
    let snapshot: Data
  }

  private struct TabMove: Codable {
    let version: Int
    let tab: UUID
    let source: MovedWindow
    let destination: MovedWindow
  }

  private var moveFile: URL { directory.appendingPathComponent("pending-tab-move.json") }

  /// Moves an ordinary tab between two windows in this profile. Pass the live sessions after
  /// draining their save queue. A nil result leaves both sessions untouched when the tab is
  /// ineligible, the participants coincide, or either persisted session has changed.
  /// Throws for an unavailable window, unreadable state or a failed commit. Once committed,
  /// both new snapshots are recoverable together. Live private and document tabs stay in memory.
  public func moveTab(
    _ id: UUID, from sourceWindow: UUID?, session source: BrowserSession,
    to destinationWindow: UUID?, session destination: BrowserSession,
    replacingBlank blank: UUID? = nil
  ) throws -> (source: BrowserSession, destination: BrowserSession)? {
    var outgoing = source
    var incoming = destination
    guard sourceWindow != destinationWindow,
      outgoing.moveTab(id, toWindow: &incoming, replacingBlank: blank)
    else { return nil }
    try finishPendingTabMove()
    for (window, expected) in [(sourceWindow, source), (destinationWindow, destination)] {
      switch try load(window: window, allowExtensionPages: true) {
      case .restored(let current):
        guard
          try WorkspaceArchive.encodeSnapshot(current) == WorkspaceArchive.encodeSnapshot(expected)
        else { return nil }
      case .empty: return nil
      case .recovered: throw SessionStoreError.corruptSnapshot
      }
    }
    let move = try TabMove(
      version: 1, tab: id,
      source: MovedWindow(
        window: sourceWindow, snapshot: WorkspaceArchive.encodeSnapshot(outgoing)),
      destination: MovedWindow(
        window: destinationWindow, snapshot: WorkspaceArchive.encodeSnapshot(incoming)))
    try write(JSONEncoder().encode(move), moveFile)
    try? install(move)
    return (outgoing, incoming)
  }

  private func pendingTabMove() throws -> TabMove? {
    guard let data = try read(moveFile) else { return nil }
    let move = try JSONDecoder().decode(TabMove.self, from: data)
    guard move.version == 1 else { throw SessionStoreError.unsupportedVersion(move.version) }
    guard move.source.window != move.destination.window,
      try WorkspaceArchive.decodeSnapshot(move.source.snapshot).tab(move.tab) == nil,
      try WorkspaceArchive.decodeSnapshot(move.destination.snapshot).tab(move.tab)?
        .canMoveToAnotherWindow == true
    else { throw SessionStoreError.corruptSnapshot }
    return move
  }

  private func finishPendingTabMove() throws {
    if let move = try pendingTabMove() { try install(move) }
  }

  private func install(_ move: TabMove) throws {
    for record in [move.source, move.destination] {
      let (primary, backup) = try files(for: record.window)
      // Independent recovery of either window must agree on the new owner.
      try write(record.snapshot, backup)
      try write(record.snapshot, primary)
    }
    try FileManager.default.removeItem(at: moveFile)
  }
}

/// The versioned, offline workspace format used for snapshots and explicit interchange.
public enum WorkspaceArchive {
  private struct Header: Decodable { let version: Int }
  private struct LegacyEnvelope: Decodable { let session: BrowserSession.LegacySnapshot }
  private struct Envelope: Codable {
    let version: Int
    let session: BrowserSession.Snapshot
  }

  /// Encodes portable tab and workspace metadata, omitting profile-bound extension pages.
  public static func encode(_ session: BrowserSession) throws -> Data {
    try encodeSnapshot(session.portableWorkspace())
  }

  static func encodeSnapshot(_ session: BrowserSession) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let snapshot = BrowserSession.Snapshot(session)
    return try encoder.encode(Envelope(version: snapshot.version, session: snapshot))
  }

  /// Validates a portable archive, omitting extension pages from older exports.
  /// Upgrades v1 into the default Space without mutating any files.
  public static func decode(_ bytes: Data) throws -> BrowserSession {
    try decode(bytes, allowExtensionPages: false)
  }

  static func decodeSnapshot(_ bytes: Data) throws -> BrowserSession {
    try decode(bytes, allowExtensionPages: true)
  }

  private static func decode(_ bytes: Data, allowExtensionPages: Bool) throws -> BrowserSession {
    let decoder = JSONDecoder()
    guard let header = try? decoder.decode(Header.self, from: bytes) else {
      throw SessionStoreError.corruptSnapshot
    }
    switch header.version {
    case 1:
      guard let snapshot = try? decoder.decode(LegacyEnvelope.self, from: bytes) else {
        throw SessionStoreError.corruptSnapshot
      }
      return try snapshot.session.restore(allowExtensionPages: allowExtensionPages)
    case 2, 3, 4, 5:
      guard let snapshot = try? decoder.decode(Envelope.self, from: bytes) else {
        throw SessionStoreError.corruptSnapshot
      }
      return try snapshot.session.restore(
        version: header.version, allowExtensionPages: allowExtensionPages)
    default:
      throw SessionStoreError.unsupportedVersion(header.version)
    }
  }
}
