// SPDX-License-Identifier: MPL-2.0
import Foundation

/// An HTTP(S) origin with a canonical default port for permission comparisons.
public struct WebOrigin: Equatable, Sendable {
  /// Lowercase HTTP or HTTPS scheme.
  public let scheme: String
  /// Normalized host without IPv6 display brackets.
  public let host: String
  /// Explicit or scheme-default port.
  public let port: Int

  /// Extracts the origin of a browser-navigable URL.
  public init?(_ url: URL) {
    guard AddressIntent.allowsNavigation(to: url), let scheme = url.scheme, let host = url.host
    else { return nil }
    guard url.port != 0 else { return nil }
    self.init(scheme: scheme, host: host, port: url.port)
  }

  /// Normalizes a platform-reported origin; port zero represents WebKit's implicit default.
  public init?(scheme: String, host: String, port: Int?) {
    let scheme = scheme.lowercased()
    let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    guard scheme == "https" || scheme == "http", !host.isEmpty,
      port.map({ (0...65_535).contains($0) }) ?? true
    else { return nil }
    self.scheme = scheme
    self.host = host
    self.port = port.flatMap { $0 == 0 ? nil : $0 } ?? (scheme == "https" ? 443 : 80)
  }

  /// Media requests need HTTPS or an explicitly local loopback origin.
  public var canRequestMedia: Bool {
    scheme == "https" || ["localhost", "127.0.0.1", "::1"].contains(host)
  }

  /// Origin for trusted browser chrome, never a value provided by the page.
  public var displayName: String {
    let address = host.contains(":") ? "[\(host)]" : host
    let defaultPort = scheme == "https" ? 443 : 80
    return "\(scheme)://\(address)" + (port == defaultPort ? "" : ":\(port)")
  }
}
