// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func paletteRanksExactPrefixMetadataAndContentInStableOrder() throws {
  var session = BrowserSession()
  var library = BrowsingLibrary()
  let page = try #require(URL(string: "https://research.test/notes"))
  let body = session.open(url: page)
  session.update(body, url: page, title: "Notebook")
  let metadata = session.open(url: page)
  session.update(metadata, url: page, title: "Planning the Orchard")
  let prefix = session.open(url: page)
  session.update(prefix, url: page, title: "Orchard notes")
  let fieldWork = session.createSpace("Field work")
  session.selectSpace(try #require(fieldWork))
  let exact = session.open(url: page)
  session.update(exact, url: page, title: "Orchard")
  let saved = try #require(URL(string: "https://orchard/checklist"))
  library.bookmark(saved, title: "Checklist", isPrivate: false)
  let index = PaletteSearch(
    session: session, library: library, isPrivate: false,
    text: [body: "The orchard café holds weekly workshops"])
  let matches = index.matches("  ORCHARD  ")
  #expect(
    matches.map(\.id) == [.tab(exact), .bookmark(saved), .tab(prefix), .tab(metadata), .tab(body)])
  #expect(matches.first?.location == "Field work")
  #expect(matches.last?.title == "Notebook")
  #expect(index.matches("orchard", limit: 1).map(\.id) == [.tab(exact)])
  #expect(index.matches("research planning").map(\.id) == [.tab(metadata)])
  #expect(index.matches("Notebook cafe\u{301}").map(\.id) == [.tab(body)])
  #expect(index.matches("research nowhere").isEmpty)
  #expect(index.matches("Orchard", limit: 0).isEmpty)
  #expect(index.matches(" \n", limit: 2).map(\.id) == [.tab(body), .tab(metadata)])
}

@Test func paletteSeparatesPrivateTabsFromRegularTabContentAndBookmarks() throws {
  var session = BrowserSession()
  let empty = session.open()
  let privateURL = try #require(URL(string: "https://private.test/path"))
  let regularURL = try #require(URL(string: "https://regular.test/path"))
  let privateID = session.open(url: privateURL, isPrivate: true)
  var library = BrowsingLibrary()
  library.bookmark(regularURL, title: nil, isPrivate: false)
  let text = [privateID: "private body"]
  let regular = PaletteSearch(session: session, library: library, isPrivate: false, text: text)
  let privateIndex = PaletteSearch(session: session, library: library, isPrivate: true, text: text)
  #expect(regular.matches("").map(\.id) == [.tab(empty), .bookmark(regularURL)])
  #expect(regular.matches("").map(\.title) == ["New Tab", "regular.test"])
  #expect(regular.matches("private").isEmpty)
  #expect(privateIndex.matches("").map(\.id) == [.tab(privateID)])
  #expect(privateIndex.matches("body").isEmpty)
  #expect(privateIndex.matches("regular").isEmpty)
  #expect(privateIndex.matches("private.test").first?.url == privateURL)
}

@Test func paletteCancelsSupersededWork() async throws {
  var session = BrowserSession()
  session.open()
  var library = BrowsingLibrary()
  library.bookmark(try #require(URL(string: "https://saved.test")), title: nil, isPrivate: false)
  let index = PaletteSearch(session: session, library: library, isPrivate: false, text: [:])
  let cancelled = await Task {
    withUnsafeCurrentTask { $0?.cancel() }
    let partial = PaletteSearch(session: session, library: library, isPrivate: false, text: [:])
    return (partial.matches(""), index.matches("New Tab"))
  }.value
  #expect(cancelled.0.isEmpty)
  #expect(cancelled.1.isEmpty)
}
