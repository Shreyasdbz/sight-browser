// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func permissionsNormalizePortsWithoutTreatingDifferentOriginsAsEqual() throws {
  let url = try #require(URL(string: "https://Example.test/page"))
  let origin = try #require(WebOrigin(url))
  #expect(origin == WebOrigin(scheme: "HTTPS", host: "EXAMPLE.test", port: 0))
  #expect(origin != WebOrigin(scheme: "https", host: "example.test", port: 8443))
  #expect(origin != WebOrigin(scheme: "http", host: "example.test", port: 443))
  #expect(origin.displayName == "https://example.test")
  #expect(origin.canRequestMedia)
  #expect(WebOrigin(scheme: "https", host: "example.test", port: 65536) == nil)
  #expect(WebOrigin(scheme: "https", host: "", port: nil) == nil)
  #expect(WebOrigin(scheme: "file", host: "localhost", port: nil) == nil)
  #expect(WebOrigin(try #require(URL(string: "https://user@example.test"))) == nil)
  #expect(WebOrigin(try #require(URL(string: "https://example.test:0"))) == nil)
}

@Test func permissionsRejectRemotePlainHTTPButRecognizeLoopback() throws {
  let loopback = try #require(WebOrigin(scheme: "http", host: "[::1]", port: 8765))
  #expect(loopback.canRequestMedia)
  #expect(loopback.displayName == "http://[::1]:8765")
  #expect(WebOrigin(scheme: "http", host: "localhost", port: 0)?.canRequestMedia == true)
  #expect(WebOrigin(scheme: "http", host: "127.0.0.1", port: 8765)?.canRequestMedia == true)
  #expect(
    WebOrigin(scheme: "http", host: "localhost.example.test", port: 0)?.canRequestMedia == false)
}
