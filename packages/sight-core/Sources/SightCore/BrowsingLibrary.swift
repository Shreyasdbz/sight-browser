// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A regular profile's local history and explicit bookmarks, separate from workspace interchange.
public struct BrowsingLibrary: Codable, Equatable, Sendable {
  /// A web address and the title visible when it was saved.
  public struct Page: Codable, Equatable, Identifiable, Sendable {
    /// The URL used for de-duplication and reopening.
    public var id: URL { url }
    /// An HTTP(S) destination without embedded credentials.
    public let url: URL
    /// The observed page title, if available at the time of capture.
    public let title: String?
    /// Containing folders from a browser export, from outermost to innermost.
    public internal(set) var folderPath: [String]? = nil
  }

  /// Visited addresses in most-recent-first order.
  public private(set) var history: [Page] = []
  /// Explicit bookmarks in most-recent-first order.
  public private(set) var bookmarks: [Page] = []

  // Optional storage also decodes version-one archives written before Reading List.
  private var savedForReading: [Page]?
  /// Regular-profile pages explicitly saved for later, newest first.
  public var readingList: [Page] { savedForReading ?? [] }

  /// Saves a web page for later in this profile, promoting a previously saved address.
  public mutating func saveForReading(_ url: URL, title: String?, isPrivate: Bool) {
    guard !isPrivate, AddressIntent.allowsNavigation(to: url) else { return }
    var pages = readingList.filter { $0.url != url }
    pages.insert(Page(url: url, title: title), at: 0)
    savedForReading = pages
  }

  /// Removes a saved reading entry without changing history or bookmarks.
  public mutating func removeFromReadingList(_ url: URL) {
    savedForReading?.removeAll { $0.url == url }
  }

  private var lastImportedURLs: Set<URL>?

  /// Whether the latest import still has bookmarks that can be removed.
  public var canUndoBookmarkImport: Bool { lastImportedURLs?.isEmpty == false }

  /// Creates an empty, account-free library.
  public init() {}

  /// Offers up to five committed destinations from this library. Address and
  /// host prefixes precede title prefixes; ties retain the most recent visit first.
  public func addressSuggestions(for input: String) -> [Page] {
    let prefix = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !prefix.isEmpty else { return [] }
    var addresses: [Page] = []
    var titles: [Page] = []
    for page in history {
      let full = page.url.absoluteString.lowercased()
      let authority = full.range(of: "://").map { full[$0.upperBound...] } ?? full[...]
      let bare = authority.hasPrefix("www.") ? authority.dropFirst(4) : authority
      if full.hasPrefix(prefix) || authority.hasPrefix(prefix) || bare.hasPrefix(prefix) {
        addresses.append(page)
        if addresses.count == 5 { break }
      } else if titles.count < 5, page.title?.lowercased().hasPrefix(prefix) == true {
        titles.append(page)
      }
    }
    return addresses + titles.prefix(5 - addresses.count)
  }

  /// Records a committed regular visit, promoting an existing address to the front.
  public mutating func visit(_ url: URL, title: String?, isPrivate: Bool) {
    guard !isPrivate, AddressIntent.allowsNavigation(to: url) else { return }
    history.removeAll { $0.url == url }
    history.insert(Page(url: url, title: title), at: 0)
    if history.count > 1_000 { history.removeLast() }
  }

  /// Updates the displayed title without reordering history or recreating an entry the user removed.
  public mutating func updateVisitTitle(_ title: String?, for url: URL) {
    guard let index = history.firstIndex(where: { $0.url == url }),
      let title, history[index].title != title
    else { return }
    history[index] = Page(url: url, title: title)
  }

  /// Saves a regular address only when the user explicitly requests a bookmark.
  public mutating func bookmark(_ url: URL, title: String?, isPrivate: Bool) {
    guard !isPrivate, AddressIntent.allowsNavigation(to: url) else { return }
    let folders = bookmarks.first { $0.url == url }?.folderPath
    removeBookmark(url)
    bookmarks.insert(Page(url: url, title: title, folderPath: folders), at: 0)
  }

  /// Removes one visited address without affecting bookmarks.
  public mutating func removeVisit(_ url: URL) { history.removeAll { $0.url == url } }

  /// Removes one bookmark without affecting history.
  public mutating func removeBookmark(_ url: URL) {
    bookmarks.removeAll { $0.url == url }
    lastImportedURLs?.remove(url)
  }

  /// Adds previously unseen web addresses in file order, preserving existing bookmarks.
  /// A successful import replaces the previous undo receipt. An empty import leaves it available.
  @discardableResult
  public mutating func importBookmarks(_ preview: BookmarkImport.Preview) -> Int {
    let existing = Set(bookmarks.map(\.url))
    let additions = preview.additions.filter { !existing.contains($0.url) }
    guard !additions.isEmpty else { return 0 }
    bookmarks.append(contentsOf: additions)
    lastImportedURLs = Set(additions.map(\.url))
    return additions.count
  }

  /// Removes only entries still owned by the latest import, including after relaunch.
  public mutating func undoBookmarkImport() {
    guard let lastImportedURLs else { return }
    bookmarks.removeAll { lastImportedURLs.contains($0.url) }
    self.lastImportedURLs = nil
  }

  /// Adopts a durably saved bookmark change while keeping visits collected during the write.
  public mutating func useSavedBookmarks(from saved: BrowsingLibrary) {
    bookmarks = saved.bookmarks
    lastImportedURLs = saved.lastImportedURLs
  }

  mutating func applySharedPages(bookmarks incoming: [Page], readingList: [Page]) {
    if let receipt = lastImportedURLs {
      let existing = Dictionary(uniqueKeysWithValues: bookmarks.map { ($0.url, $0) })
      lastImportedURLs = Set(
        incoming.compactMap { page in
          receipt.contains(page.url) && existing[page.url] == page ? page.url : nil
        })
    }
    bookmarks = incoming
    if self.readingList != readingList { savedForReading = readingList }
  }

  fileprivate var isValid: Bool {
    history.count <= 1_000 && Self.valid(history) && Self.valid(bookmarks)
      && Self.valid(readingList)
      && (lastImportedURLs?.isSubset(of: bookmarks.map(\.url)) ?? true)
  }

  static func valid(_ pages: [Page]) -> Bool {
    Set(pages.map(\.url)).count == pages.count
      && pages.allSatisfy { AddressIntent.allowsNavigation(to: $0.url) }
  }
}

/// Serializes a profile's independent versioned library file. Use one actor per profile directory.
public actor BrowsingLibraryStore {
  private struct Archive: Codable {
    let version: Int
    let library: BrowsingLibrary
  }

  private let directory: URL
  private let file: URL

  /// Creates a store without reading or creating any files.
  public init(directory: URL) {
    self.directory = directory
    file = directory.appendingPathComponent("library.json")
  }

  /// Loads and validates the library. Missing is empty; unreadable or future data throws.
  public func load() throws -> BrowsingLibrary {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: file)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return BrowsingLibrary()
    }
    let archive: Archive
    do {
      archive = try JSONDecoder().decode(Archive.self, from: bytes)
    } catch {
      throw SessionStoreError.corruptSnapshot
    }
    guard archive.version == 1 else { throw SessionStoreError.unsupportedVersion(archive.version) }
    guard archive.library.isValid else { throw SessionStoreError.corruptSnapshot }
    return archive.library
  }

  /// Replaces the file atomically, refusing to overwrite unreadable or unsupported data.
  public func save(_ library: BrowsingLibrary) throws {
    _ = try load()
    guard library.isValid else { throw SessionStoreError.corruptSnapshot }
    let bytes = try JSONEncoder().encode(Archive(version: 1, library: library))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try bytes.write(to: file, options: .atomic)
  }
}
