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

  private struct ContentScript: Decodable, Hashable, Sendable {
    let js: Set<String>
    let css: Set<String>
    let matches: Set<String>
    let excluded: Set<String>
    let includeGlobs: Set<String>?
    let excludeGlobs: Set<String>
    let allFrames: Bool
    let matchAboutBlank: Bool
    let originFallback: Bool
    let world: String

    private enum CodingKeys: String, CodingKey {
      case js, css, matches, world
      case excluded = "exclude_matches"
      case includeGlobs = "include_globs"
      case excludeGlobs = "exclude_globs"
      case allFrames = "all_frames"
      case matchAboutBlank = "match_about_blank"
      case originFallback = "match_origin_as_fallback"
    }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      js = try fields.decodeIfPresent(Set<String>.self, forKey: .js) ?? []
      css = try fields.decodeIfPresent(Set<String>.self, forKey: .css) ?? []
      matches = try fields.decode(Set<String>.self, forKey: .matches)
      excluded = try fields.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []
      includeGlobs = try fields.decodeIfPresent(Set<String>.self, forKey: .includeGlobs)
      excludeGlobs = try fields.decodeIfPresent(Set<String>.self, forKey: .excludeGlobs) ?? []
      allFrames = try fields.decodeIfPresent(Bool.self, forKey: .allFrames) ?? false
      matchAboutBlank = try fields.decodeIfPresent(Bool.self, forKey: .matchAboutBlank) ?? false
      originFallback = try fields.decodeIfPresent(Bool.self, forKey: .originFallback) ?? false
      world = try fields.decodeIfPresent(String.self, forKey: .world) ?? "ISOLATED"
    }

    var summary: String {
      var lines = ["Content script scope: " + matches.sorted().joined(separator: ", ")]
      if !excluded.isEmpty {
        lines.append("Excluded matches: " + excluded.sorted().joined(separator: ", "))
      }
      if let includeGlobs {
        lines.append("Included globs: " + includeGlobs.sorted().joined(separator: ", "))
      }
      if !excludeGlobs.isEmpty {
        lines.append("Excluded globs: " + excludeGlobs.sorted().joined(separator: ", "))
      }
      if !js.isEmpty { lines.append("Scripts: " + js.sorted().joined(separator: ", ")) }
      if !css.isEmpty { lines.append("Styles: " + css.sorted().joined(separator: ", ")) }
      if allFrames { lines.append("Includes subframes") }
      if matchAboutBlank { lines.append("Includes related blank frames") }
      if originFallback { lines.append("Includes frames with a matching origin") }
      if world != "ISOLATED" { lines.append("Execution world: " + world) }
      return lines.joined(separator: "\n  ")
    }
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
    // Keep each script's filters together. Flattening the matches hides removed exclusions.
    let scopes = Set(contentScripts ?? []).subtracting(installed.contentScripts ?? [])
    additions += scopes.map(\.summary).sorted()
    return additions
  }
}
