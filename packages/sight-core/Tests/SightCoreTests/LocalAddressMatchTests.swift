// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func addressMatchesRankDeduplicateAndSwitchThroughSavedAliases() throws {
  let openURL = try #require(URL(string: "https://www.atlas.test/reading"))
  let prefixURL = try #require(URL(string: "https://atlas.testbed.example/"))
  let savedURL = try #require(URL(string: "https://elsewhere.test/local"))
  let privateURL = try #require(URL(string: "https://atlas.test/private"))
  var local = BrowserSession()
  let tab = local.open(url: openURL)
  local.update(tab, url: openURL, title: "Reading")
  _ = local.open(url: privateURL, isPrivate: true)
  _ = local.open()
  var other = BrowserSession()
  let peer = other.open(url: savedURL)
  var library = BrowsingLibrary()
  library.bookmark(prefixURL, title: "Atlas project", isPrivate: false)
  library.bookmark(openURL, title: "My reading list", isPrivate: false)
  library.visit(savedURL, title: "Atlas guide", isPrivate: false)
  library.visit(prefixURL, title: "Atlas site", isPrivate: false)
  let id = UUID()
  let windows = [LocalAddressMatch.Window(id: nil, session: local), .init(id: id, session: other)]
  let results = LocalAddressMatch.matches(" AtLas.Test ", library: library, windows: windows)
  #expect(results.map(\.url) == [openURL, prefixURL])
  #expect(results.first?.source == .tab(id: tab, window: nil, space: local.selectedSpace.name))
  #expect(results.last?.source == .bookmark)
  #expect(
    LocalAddressMatch.matches("my read", library: library, windows: windows).first == results.first)
  #expect(
    LocalAddressMatch.matches("atlas guide", library: library, windows: windows).first?.source
      == .tab(id: peer, window: id, space: other.selectedSpace.name))
  #expect(LocalAddressMatch.matches("absent", library: library, windows: windows).isEmpty)
  #expect(LocalAddressMatch.matches(" ", library: library, windows: windows).isEmpty)
  other.open(isPrivate: true)
  let hiddenWindow = [windows[0], LocalAddressMatch.Window(id: id, session: other)]
  #expect(
    LocalAddressMatch.matches("atlas guide", library: library, windows: hiddenWindow).first?.source
      == .history)
  local.open(isPrivate: true)
  #expect(
    LocalAddressMatch.matches("atlas", library: library, windows: [.init(id: nil, session: local)])
      .isEmpty)
}

@Test func addressMatchesFindLateExactHostInTenThousandBookmarks() throws {
  var rows = (0..<10_000).map {
    ["url": "https://atlas.testbed.example/\($0)", "title": "Notebook \($0)"]
  }
  rows.append(["url": "https://atlas.test/last", "title": "Late entry"])
  let data = try JSONSerialization.data(withJSONObject: ["history": [], "bookmarks": rows])
  let library = try JSONDecoder().decode(BrowsingLibrary.self, from: data)
  let clock = ContinuousClock()
  let start = clock.now
  let matches = LocalAddressMatch.matches("atlas.test", library: library, windows: [])
  print("10,001 synthetic bookmark address lookup: \(start.duration(to: clock.now))")
  #expect(
    matches.map { $0.url.absoluteString } == [rows.last!["url"]!]
      + rows.prefix(4).map { $0["url"]! })
}
