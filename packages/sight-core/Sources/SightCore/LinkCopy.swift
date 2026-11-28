// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Clipboard formatting for a web address. Cleaning makes no network requests.
public enum LinkCopy {
  private static let trackers: Set<String> = [
    "fbclid", "gclid", "dclid", "msclkid", "twclid", "ttclid", "igshid", "mc_cid", "mc_eid",
    "gbraid", "wbraid", "mkt_tok", "yclid", "igsh", "_hsenc", "_hsmi",
  ]
  private static let authorizationFields: Set<String> = [
    "signature", "sig", "hmac", "token", "access_token", "oauth_signature", "key-pair-id",
    "policy", "expires", "s",
  ]

  /// Removes known campaign parameters while preserving other fields in their
  /// original order and encoding. Recognized signed URLs are copied verbatim.
  public static func clean(_ url: URL) -> String {
    let original = url.absoluteString
    let fragment = original.firstIndex(of: "#") ?? original.endIndex
    guard AddressIntent.allowsNavigation(to: url), let host = url.host?.lowercased(),
      let query = original[..<fragment].firstIndex(of: "?")
    else { return original }

    let rawQuery = original[original.index(after: query)..<fragment]
    // Some servers accept semicolons as field separators.
    guard !rawQuery.contains(";") else { return original }
    let fields = rawQuery.split(separator: "&", omittingEmptySubsequences: false)
    var kept: [Substring] = []
    let scopedShareID = ["youtube.com", "youtu.be", "spotify.com"].contains {
      host == $0 || host.hasSuffix("." + $0)
    }
    for field in fields {
      let encoded = field.prefix { $0 != "=" }
      guard let name = encoded.removingPercentEncoding?.lowercased(),
        !authorizationFields.contains(name), !name.hasPrefix("x-amz-"), !name.hasPrefix("x-goog-")
      else { return original }
      if !name.hasPrefix("utm_") && !trackers.contains(name) && !(scopedShareID && name == "si") {
        kept.append(field)
      }
    }
    guard kept.count != fields.count else { return original }
    let queryText = kept.isEmpty ? "" : "?" + kept.joined(separator: "&")
    return String(original[..<query]) + queryText + String(original[fragment...])
  }
}
