// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The folder's ordered profile list and portable browser-wide appearance preferences.
/// The selected profile, window and tab selections are device-local.
public struct SharedWorkspaceIndex: Equatable, Sendable {
  /// Native layout choices, using the same raw values as existing Mac preferences.
  public enum Layout: String, Codable, CaseIterable, Identifiable, Sendable {
    case horizontal, mixed, vertical
    public var id: Self { self }
  }

  /// Settings which can be applied before the first window opens on a new device.
  public struct Appearance: Codable, Equatable, Sendable {
    public var layout: Layout
    public var showsBookmarks: Bool
    public var expandsBookmarks: Bool
    public var autoHidesRail: Bool

    /// Uses the existing Mac defaults for a new account-free workspace.
    public init(
      layout: Layout = .mixed, showsBookmarks: Bool = true, expandsBookmarks: Bool = true,
      autoHidesRail: Bool = false
    ) {
      self.layout = layout
      self.showsBookmarks = showsBookmarks
      self.expandsBookmarks = expandsBookmarks
      self.autoHidesRail = autoHidesRail
    }
  }

  /// Each identity has a separate shared profile file. Nil identifies the built-in Default profile.
  public let profileOrder: [UUID?]
  public let appearance: Appearance

  /// Rejects duplicate identities or a workspace missing its built-in Default profile.
  public init(profileOrder: [UUID?], appearance: Appearance) throws {
    guard profileOrder.contains(nil), Set(profileOrder).count == profileOrder.count else {
      throw SessionStoreError.corruptSnapshot
    }
    self.profileOrder = profileOrder
    self.appearance = appearance
  }

  private struct File: Codable {
    let version: Int
    let profileOrder: [UUID?]
    let appearance: Appearance
  }

  /// Writes the versioned index in deterministic order for folder providers.
  public func encode() throws -> Data {
    try SharedFolderFile.encode(
      File(version: 1, profileOrder: profileOrder, appearance: appearance))
  }

  /// Validates the schema version and profile identities before reading any profile files.
  public static func decode(_ data: Data) throws -> Self {
    let file = try SharedFolderFile.decode(File.self, from: data)
    return try Self(profileOrder: file.profileOrder, appearance: file.appearance)
  }
}

enum SharedFolderFile {
  private struct Header: Decodable { let version: Int }

  static func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(value)
  }

  static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    let decoder = JSONDecoder()
    guard let header = try? decoder.decode(Header.self, from: data) else {
      throw SessionStoreError.corruptSnapshot
    }
    guard header.version == 1 else { throw SessionStoreError.unsupportedVersion(header.version) }
    guard let value = try? decoder.decode(type, from: data) else {
      throw SessionStoreError.corruptSnapshot
    }
    return value
  }
}
