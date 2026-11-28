// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test(arguments: [
  (
    "https://example.test/?q=a%2fb+two&&utm_source=x&q=%26#p?gclid=1",
    "https://example.test/?q=a%2fb+two&&q=%26#p?gclid=1"
  ),
  ("https://example.test/?UTM_Medium=a&fbclid=b#keep", "https://example.test/#keep"),
  ("https://example.test/?%75tm_source=a&x&x=#", "https://example.test/?x&x=#"),
  ("https://music.youtube.com/watch?si=x&v=123", "https://music.youtube.com/watch?v=123"),
  ("https://youtube.com.example.test/?si=x&gclid=y", "https://youtube.com.example.test/?si=x"),
  ("https://example.test/?utm_source=x&X-Amz-Signature=z", nil),
  ("https://example.test/?gclid=x&x-goog-credential=a", nil),
  ("https://example.test/?fbclid=x&%73IG=z", nil),
  ("https://example.test/?utm_source=x&access_token=z", nil),
  ("https://images.example.test/?utm_source=x&s=a37f9842012e78fa016aa4384215e23a", nil),
  ("https://example.test/?utm_source=x;id=42", nil),
  ("https://example.test/#query?utm_source=x", nil),
  ("https://example.test/?ordinary=true", nil),
  ("file:///file?utm_source=x", nil),
])
func copyRemovesTrackingWithoutReencodingOtherFields(_ raw: String, _ expected: String?) throws {
  let url = try #require(URL(string: raw))
  #expect(LinkCopy.clean(url) == (expected ?? url.absoluteString))
}
