// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Identifies a public Chrome Web Store listing without fetching or trusting a package.
public struct ChromeWebStoreListing: Equatable, Sendable {
  /// The canonical Chromium extension ID from the listing's path.
  public let id: String

  /// The HTTPS listing URL, with the display slug, query, and fragment removed.
  public let url: URL

  /// Accepts an HTTPS Store detail URL with an optional Unicode slug and a 32-letter extension ID.
  public init?(url: URL) {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      components.percentEncodedHost?.lowercased() == "chromewebstore.google.com",
      components.user == nil, components.password == nil, components.port == nil
    else { return nil }

    let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
    guard path.count == 3 || path.count == 4, path[0].isEmpty, path[1] == "detail",
      let id = path.last, id.utf8.count == 32,
      id.utf8.allSatisfy({ (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) })
    else { return nil }
    if path.count == 4 {
      guard let slug = path[2].removingPercentEncoding, !slug.isEmpty,
        slug.unicodeScalars.allSatisfy(Self.isSlugScalar)
      else { return nil }
    }

    components.scheme = "https"
    components.host = "chromewebstore.google.com"
    components.path = "/detail/\(id)"
    components.query = nil
    components.fragment = nil
    guard let canonical = components.url else { return nil }
    self.id = String(id)
    self.url = canonical
  }

  private static func isSlugScalar(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.isASCII {
      return ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
    }
    return CharacterSet.alphanumerics.contains(scalar)
      || CharacterSet.nonBaseCharacters.contains(scalar)
      || scalar.properties.generalCategory == .dashPunctuation
  }
}
