// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func libraryDeduplicatesAndExcludesPrivateOrBlockedAddresses() throws {
  let first = try #require(URL(string: "https://example.test/one"))
  let second = try #require(URL(string: "https://example.test/two"))
  let blocked = try #require(URL(string: "file:///synthetic"))
  var library = BrowsingLibrary()
  library.visit(first, title: "Initial", isPrivate: false)
  library.visit(second, title: "Other", isPrivate: false)
  library.visit(first, title: "Current", isPrivate: false)
  library.visit(second, title: "Private", isPrivate: true)
  library.visit(blocked, title: "Blocked", isPrivate: false)
  #expect(library.history.map(\.url) == [first, second])
  #expect(library.history.first?.title == "Current")
  library.updateVisitTitle("Renamed", for: second)
  #expect(library.history.map(\.title) == ["Current", "Renamed"])
  library.bookmark(second, title: nil, isPrivate: true)
  library.bookmark(blocked, title: nil, isPrivate: false)
  #expect(library.bookmarks.isEmpty)
  library.bookmark(first, title: "Saved", isPrivate: false)
  library.removeVisit(first)
  library.updateVisitTitle("Too late", for: first)
  #expect(library.history.map(\.url) == [second])
  #expect(library.bookmarks.map(\.url) == [first])
  library.removeBookmark(first)
  #expect(library.bookmarks.isEmpty)
}

@Test func libraryBoundsHistoryWithoutRemovingBookmarks() throws {
  var library = BrowsingLibrary()
  let first = try #require(URL(string: "https://example.test/0"))
  library.bookmark(first, title: nil, isPrivate: false)
  for index in 0...1_000 {
    let url = try #require(URL(string: "https://example.test/\(index)"))
    library.visit(url, title: nil, isPrivate: false)
  }
  #expect(library.history.count == 1_000)
  #expect(library.history.last?.url.path == "/1")
  #expect(library.bookmarks.map(\.url) == [first])
}

@Test func libraryRoundTripsAndProtectsUnreadableFiles() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = BrowsingLibraryStore(directory: directory)
  var library = BrowsingLibrary()
  #expect(try await store.load() == library)
  let url = try #require(URL(string: "https://example.test/"))
  library.visit(url, title: "Visit", isPrivate: false)
  library.bookmark(url, title: "Bookmark", isPrivate: false)
  try await store.save(library)
  #expect(try await BrowsingLibraryStore(directory: directory).load() == library)

  let file = directory.appendingPathComponent("library.json")
  for (payload, error) in [
    ("invalid JSON", SessionStoreError.corruptSnapshot),
    ("{\"version\":9,\"library\":{\"history\":[],\"bookmarks\":[]}}", .unsupportedVersion(9)),
    (
      "{\"version\":1,\"library\":{\"history\":[{\"url\":\"file:///synthetic\"}],\"bookmarks\":[]}}",
      .corruptSnapshot
    ),
  ] {
    let evidence = Data(payload.utf8)
    try evidence.write(to: file)
    await #expect(throws: error) { try await store.save(library) }
    #expect(try Data(contentsOf: file) == evidence)
  }
}

@Test func addressCompletionsPreferDestinationPrefixesAndRespectRemovalAndPrivacy() throws {
  var library = BrowsingLibrary()
  let old = try #require(URL(string: "https://www.example.test/archive"))
  let recent = try #require(URL(string: "https://example.test/new"))
  let titled = try #require(URL(string: "http://reference.test"))
  let hidden = try #require(URL(string: "https://example.test/private"))
  library.visit(old, title: nil, isPrivate: false)
  library.visit(recent, title: nil, isPrivate: false)
  library.visit(titled, title: "Example notes", isPrivate: false)
  library.visit(hidden, title: nil, isPrivate: true)
  #expect(library.addressSuggestions(for: " ExAmPle ").map(\.url) == [recent, old, titled])
  #expect(library.addressSuggestions(for: "WWW.example.test/a").map(\.url) == [old])
  #expect(library.addressSuggestions(for: "https://example.test/").map(\.url) == [recent])
  #expect(library.addressSuggestions(for: "   ").isEmpty)
  #expect(library.addressSuggestions(for: "missing").isEmpty)
  library.removeVisit(recent)
  #expect(library.addressSuggestions(for: "example").map(\.url) == [old, titled])
  for number in 1...8 {
    let url = try #require(URL(string: "https://example.test/entry/\(number)"))
    library.visit(url, title: nil, isPrivate: false)
  }
  #expect(
    library.addressSuggestions(for: "example").map(\.url) == library.history.prefix(5).map(\.url))
}

@Test func readingListOpensLegacyLibraryAndSurvivesSaveAndRelaunch() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let file = directory.appendingPathComponent("library.json")
  try Data(
    #"{"version":1,"library":{"history":[],"bookmarks":[{"url":"https://one.test","title":"Bookmark"}]}}"#
      .utf8
  ).write(to: file)
  let store = BrowsingLibraryStore(directory: directory)
  var library = try await store.load()
  #expect(library.readingList.isEmpty)
  let one = try #require(library.bookmarks.first?.url)
  let two = try #require(URL(string: "https://two.test"))
  library.saveForReading(one, title: "Read first", isPrivate: true)
  library.saveForReading(try #require(URL(string: "file:///fixture")), title: nil, isPrivate: false)
  #expect(library.readingList.isEmpty)
  library.saveForReading(one, title: "Read first", isPrivate: false)
  library.saveForReading(two, title: nil, isPrivate: false)
  library.saveForReading(one, title: "Read again", isPrivate: false)
  try await store.save(library)
  var reopened = try await BrowsingLibraryStore(directory: directory).load()
  #expect(reopened.readingList.map(\.url) == [one, two])
  #expect(reopened.readingList.first?.title == "Read again")
  reopened.removeFromReadingList(one)
  #expect(reopened.bookmarks.first?.title == "Bookmark")
  #expect(reopened.history.isEmpty)
  #expect(reopened.readingList.map(\.url) == [two])
}
