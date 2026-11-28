// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A bad or unsupported file is never replaced implicitly by the store.
public enum SessionStoreError: Error, Equatable, Sendable {
  /// The on-disk schema is not supported by this version of Sight.
  case unsupportedVersion(Int)
  /// A snapshot could not be decoded or violated the session invariants.
  case corruptSnapshot
}

/// The provenance of a restored window's state.
public enum SessionLoad: Equatable, Sendable {
  case empty
  case restored(BrowserSession)
  /// The primary was absent or corrupt. The result came from the previous valid snapshot.
  case recovered(BrowserSession)
}

/// Serializes reads and atomic writes for one window directory within a process.
/// Clients must use a single store per directory and must not edit its files concurrently.
public actor SessionStore {
  private let directory: URL
  private let primary: URL
  private let backup: URL
  private let write: @Sendable (Data, URL) throws -> Void

  /// Creates a store for the given window directory; the directory is created on save.
  public init(directory: URL) {
    self.init(directory: directory, write: { try $0.write(to: $1, options: .atomic) })
  }

  init(directory: URL, write: @escaping @Sendable (Data, URL) throws -> Void) {
    self.directory = directory
    primary = directory.appendingPathComponent("session.json")
    backup = directory.appendingPathComponent("session.previous.json")
    self.write = write
  }

  /// Loads the primary, falling back to the last valid snapshot only for a missing or corrupt file.
  /// Throws for unsupported schemas or I/O failures so callers do not replace the original.
  /// Opt in to retaining extension URLs only if the caller checks availability before opening them.
  public func load(allowExtensionPages: Bool = false) throws -> SessionLoad {
    func decode(_ data: Data) throws -> BrowserSession {
      var session = try WorkspaceArchive.decodeSnapshot(data)
      if !allowExtensionPages { session.discardUnavailableExtensionPages { _ in false } }
      return session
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
    guard let previous = try read(backup) else { return .empty }
    return .recovered(try decode(previous))
  }

  /// Saves only non-private metadata and keeps the preceding primary as a recovery snapshot.
  /// If saving fails, the primary remains unchanged. A corrupt or unsupported primary is protected.
  /// On explicit uninstall, removes the given profile-bound extension host from both snapshots.
  public func save(_ session: BrowserSession, uninstallingExtensionHost host: String? = nil) throws
  {
    var session = session
    if let host { session.discardUninstalledExtensionPages(host: host) }
    let bytes = try WorkspaceArchive.encodeSnapshot(session)
    let existing = try read(primary)
    let changed = existing != bytes
    if !changed, host == nil { return }
    let precedingPrimary = changed ? existing : nil
    if let recovery = try precedingPrimary ?? read(backup) {
      var previous = try WorkspaceArchive.decodeSnapshot(recovery)
      if let host, previous.discardUninstalledExtensionPages(host: host) {
        try write(WorkspaceArchive.encodeSnapshot(previous), backup)
      } else if precedingPrimary != nil {
        try write(recovery, backup)
      }
    }
    guard changed else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try write(bytes, primary)
  }

  private func read(_ url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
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
    // An older Sight can still open unpaired workspaces, and will preserve a v3 file on downgrade.
    let version = snapshot.spaces.contains { $0.splits != nil } ? 3 : 2
    return try encoder.encode(Envelope(version: version, session: snapshot))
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
    case 2, 3:
      guard let snapshot = try? decoder.decode(Envelope.self, from: bytes) else {
        throw SessionStoreError.corruptSnapshot
      }
      return try snapshot.session.restore(allowExtensionPages: allowExtensionPages)
    default:
      throw SessionStoreError.unsupportedVersion(header.version)
    }
  }
}
