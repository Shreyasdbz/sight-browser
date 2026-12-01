// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Built-in providers for explicitly submitted searches. Raw values identify saved profile choices.
public enum SearchEngine: String, CaseIterable, Sendable {
  case duckDuckGo = "DuckDuckGo"
  case google = "Google"
  case bing = "Bing"

  fileprivate var endpoint: URLComponents {
    var url = URLComponents()
    url.scheme = "https"
    switch self {
    case .duckDuckGo: url.host = "duckduckgo.com"
    case .google: url.host = "www.google.com"
    case .bing: url.host = "www.bing.com"
    }
    url.path = self == .duckDuckGo ? "" : "/search"
    return url
  }
}

/// The result of explicitly submitting an address field; classification does no I/O.
public enum AddressIntent: Equatable, Sendable {
  case navigate(URL)
  case search(URL)
  case blocked

  /// Classifies HTTP(S) URLs, recognizable hostnames, and search text.
  /// Explicit unsupported schemes and URLs containing user info are not dispatched.
  public init(text: String) {
    self.init(text: text, searchEngine: .duckDuckGo)
  }

  /// Applies the selected provider only to search terms, after ordinary URL validation.
  public init(text: String, searchEngine: SearchEngine) {
    let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if input.isEmpty {
      self = .blocked
    } else if let url = URL(string: input), Self.allowsNavigation(to: url) {
      self = .navigate(url)
    } else if input.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil {
      self = .blocked
    } else if !input.contains(where: \.isWhitespace),
      let candidate = URL(string: "https://" + input),
      let host = candidate.host?.lowercased(),
      host == "localhost" || host.contains(".") || host.contains(":"),
      Self.allowsNavigation(to: candidate)
    {
      self = .navigate(candidate)
    } else if input.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
      || input.contains("@") && !input.contains(where: \.isWhitespace)
    {
      self = .blocked
    } else {
      var search = searchEngine.endpoint
      search.queryItems = [URLQueryItem(name: "q", value: input)]
      search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(
        of: "+", with: "%2B")
      self = search.url.map(Self.search) ?? .blocked
    }
  }

  /// Whether the app may admit the given URL to its ordinary browser navigation.
  public static func allowsNavigation(to url: URL) -> Bool {
    let scheme = url.scheme?.lowercased()
    return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
      && url.user == nil && url.password == nil
  }
}
