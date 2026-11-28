// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test(arguments: [
  ("1password", "aeblfdkhhhdcdjpifhhbdiojplfjncoa"),
  ("1password-%E2%80%93-password-mana", "aeblfdkhhhdcdjpifhhbdiojplfjncoa"),
  ("%E6%8B%A1%E5%BC%B5", "aeblfdkhhhdcdjpifhhbdiojplfjncoa"),
  ("bitwarden-password-manager", "nngceckbapebfimnlniiiahkandclblb"),
  ("ublock-origin-lite", "ddkjiahejlhfcafbddmgiahcphecmpfh"),
  ("dark-reader", "eimadpbcbfnmbkopoojfekhnkhdbieeh"),
  ("grammarly", "kbfnbcaeplbcioakkpcpgfkobkghlhen"),
  ("react-developer-tools", "fmkadmapgofadopljbjfkapdkoienihi"),
  ("redux-devtools", "lmhkpmbekcpmknklioeibfkpmmfibljd"),
])
func canonicalizesStoreListings(_ slug: String, _ id: String) throws {
  let canonical = try #require(URL(string: "https://chromewebstore.google.com/detail/\(id)"))
  let shared = try #require(
    URL(string: "HTTPS://CHROMEWEBSTORE.GOOGLE.COM/detail/\(slug)/\(id)?hl=en#reviews"))
  let listing = try #require(ChromeWebStoreListing(url: shared))
  #expect(listing.id == id)
  #expect(listing.url == canonical)
  #expect(ChromeWebStoreListing(url: canonical) == listing)
}

@Test(arguments: [
  "http://chromewebstore.google.com/detail/%ID%",
  "https://chromewebstore.google.com.example.test/detail/%ID%",
  "https://example.test/detail/%ID%",
  "https://chromewebstore.google.com@evil.test/detail/%ID%",
  "https://name:password@chromewebstore.google.com/detail/%ID%",
  "https://chromewebstore.google.com:443/detail/%ID%",
  "https://%63hromewebstore.google.com/detail/%ID%",
  "https://chromewebstore.google.com/search/%ID%",
  "https://chromewebstore.google.com/detail",
  "https://chromewebstore.google.com/detail/%ID%/extra/path",
  "https://chromewebstore.google.com/detail/%ID%/",
  "https://chromewebstore.google.com/detail//%ID%",
  "https://chromewebstore.google.com/detail/some%2Fslug/%ID%",
  "https://chromewebstore.google.com/detail/some%5Cslug/%ID%",
  "https://chromewebstore.google.com/detail/some%252Fslug/%ID%",
  "https://chromewebstore.google.com/detail/some%00slug/%ID%",
  "https://chromewebstore.google.com/detail/%FF/%ID%",
  "https://chromewebstore.google.com/detail/../%ID%",
  "https://chromewebstore.google.com/detail/slug/abcdefghijklmnop",
  "https://chromewebstore.google.com/detail/slug/abcdefghijklmnopabcdefghijklmnox",
  "https://chromewebstore.google.com/detail/slug/Abcdefghijklmnopabcdefghijklmnop",
  "https://chromewebstore.google.com/detail/slug/%61bcdefghijklmnopabcdefghijklmnop",
])
func rejectsNoncanonicalStoreListingInput(_ input: String) throws {
  let url = try #require(
    URL(string: input.replacingOccurrences(of: "%ID%", with: "abcdefghijklmnopabcdefghijklmnop")))
  #expect(ChromeWebStoreListing(url: url) == nil)
}
