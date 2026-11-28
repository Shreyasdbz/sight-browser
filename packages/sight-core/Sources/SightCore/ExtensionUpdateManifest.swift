// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The signed manifest fields used to identify an update and preview changed capabilities.
public struct ExtensionUpdateManifest: Decodable, Sendable {
  /// The Store version, not the optional human-readable version name.
  public let version: String
  /// The optional Base64 developer key embedded in an installed manifest.
  public let key: String?
  private let permissions: [String]?
  private let optionalPermissions: [String]?
  private let hostPermissions: [String]?
  private let optionalHostPermissions: [String]?
  private let contentScripts: [ContentScript]?

  private enum CodingKeys: String, CodingKey {
    case version, key, permissions
    case optionalPermissions = "optional_permissions"
    case hostPermissions = "host_permissions"
    case optionalHostPermissions = "optional_host_permissions"
    case contentScripts = "content_scripts"
  }

  private struct ContentScript: Decodable, Sendable {
    let matches: [String]?
  }

  /// Compares Chrome's one-to-four unsigned numeric version fields, zero-padded on the right.
  public static func compare(_ candidate: String, to installed: String) -> ComparisonResult? {
    func components(_ value: String) -> [UInt16]? {
      let fields = value.split(separator: ".", omittingEmptySubsequences: false)
      guard (1...4).contains(fields.count) else { return nil }
      let values = fields.compactMap { field -> UInt16? in
        guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
          field.count == 1 || field.first != "0"
        else { return nil }
        return UInt16(field)
      }
      guard values.count == fields.count, values.contains(where: { $0 != 0 }) else { return nil }
      return values + Array(repeating: 0, count: 4 - values.count)
    }
    guard let candidate = components(candidate), let installed = components(installed) else {
      return nil
    }
    if candidate == installed { return .orderedSame }
    return candidate.lexicographicallyPrecedes(installed) ? .orderedAscending : .orderedDescending
  }

  /// Reports added declarations conservatively, including optional-to-required changes.
  /// A changed host pattern is reviewed even if it might narrow access.
  public func additions(over installed: Self) -> [String] {
    var additions: [String] = []
    func compare(_ label: String, _ candidate: [String]?, _ previous: [String]?) {
      additions += Set(candidate ?? []).subtracting(previous ?? []).sorted().map {
        "\(label): \($0)"
      }
    }
    compare("Required capability", permissions, installed.permissions)
    compare("Optional capability", optionalPermissions, installed.optionalPermissions)
    compare("Required host", hostPermissions, installed.hostPermissions)
    compare("Optional host", optionalHostPermissions, installed.optionalHostPermissions)
    compare(
      "Content script host", contentScripts?.flatMap { $0.matches ?? [] },
      installed.contentScripts?.flatMap { $0.matches ?? [] })
    return additions
  }
}
