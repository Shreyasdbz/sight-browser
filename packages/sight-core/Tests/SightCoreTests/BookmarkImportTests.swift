// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test func bookmarkPreviewPreservesEditsAndPersistsUndo() throws {
  var library = BrowsingLibrary()
  let old = try #require(URL(string: "https://existing.test/"))
  library.bookmark(old, title: "Already saved", isPrivate: false)
  var file = BookmarkImport()
  file.append(address: old.absoluteString, title: "Replacement", folderPath: ["Recipes"])
  file.append(address: "https://tea.test/", title: "茶", folderPath: ["Personal", "Recipes"])
  file.append(address: "https://tea.test/", title: "Repeated", folderPath: ["Work", "Recipes"])
  file.append(address: "https://coffee.test/", title: "  Café  ", folderPath: ["Work", "Recipes"])
  file.append(address: "https://late.test/", title: " ", folderPath: [])
  for invalid in [
    nil, "file:///local", "/relative", "javascript:alert(1)", "https://name@example.test/",
  ] {
    file.append(address: invalid, title: "", folderPath: [])
  }
  let preview = file.preview(in: library)
  #expect(preview.duplicates == 2)
  #expect(preview.skipped == 5)
  #expect(preview.additions.map(\.title) == ["茶", "Café", nil])
  #expect(
    preview.additions.map(\.folderPath) == [["Personal", "Recipes"], ["Work", "Recipes"], nil])

  let late = try #require(preview.additions.last?.url)
  library.bookmark(late, title: "Saved while previewing", isPrivate: false)
  library.removeBookmark(old)
  #expect(library.importBookmarks(preview) == 2)
  #expect(!library.bookmarks.contains { $0.url == old })
  #expect(library.importBookmarks(preview) == 0)
  let tea = try #require(preview.additions.first?.url)
  library.removeBookmark(tea)
  library.bookmark(tea, title: "Saved again", isPrivate: false)
  library = try JSONDecoder().decode(BrowsingLibrary.self, from: JSONEncoder().encode(library))
  #expect(library.canUndoBookmarkImport)
  library.undoBookmarkImport()
  #expect(library.bookmarks.map(\.title) == ["Saved again", "Saved while previewing"])
  #expect(!library.canUndoBookmarkImport)
  library.undoBookmarkImport()
}
