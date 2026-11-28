// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test(arguments: [
  (" https://example.test/a ", "https://example.test/a"),
  ("http://127.0.0.1:8765/index.html", "http://127.0.0.1:8765/index.html"),
  ("example.test:8080/path", "https://example.test:8080/path"),
  ("localhost", "https://localhost"),
  ("[::1]:8080", "https://[::1]:8080"),
])
func parsesWebAddressesAndLocalHosts(_ input: String, _ expected: String) {
  #expect(AddressIntent(text: input) == .navigate(URL(string: expected)!))
}

@Test(arguments: [
  "", "file:///etc/hosts", "https://user:pass@example.test/", "javascript:alert(1)",
  "demo.example://open/file", "https://", "data:text/html,hello", "mailto:alice@example.test",
  "user@example.test",
])
func refusesNonWebAndAmbiguousCredentialAddresses(_ input: String) {
  #expect(AddressIntent(text: input) == .blocked)
}

@Test(arguments: [
  "several search terms", "book", "x & y? café", "hello @ world", "C++", "C++ & x=%+1/?# café",
])
func encodesSearchTextOnlyAsQuery(_ input: String) throws {
  guard case .search(let target) = AddressIntent(text: input) else {
    Issue.record("Expected search intent")
    return
  }
  #expect(target.scheme == "https")
  #expect(target.host == "duckduckgo.com")
  #expect(
    URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems == [
      URLQueryItem(name: "q", value: input)
    ])
  let encoded = try #require(
    URLComponents(url: target, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
  #expect(encoded.replacingOccurrences(of: "+", with: " ").removingPercentEncoding == "q=\(input)")
}
