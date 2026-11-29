// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A transient, local search snapshot for a single profile and browsing mode.
public struct PaletteSearch: Sendable {
  /// Selecting a tab preserves its identity across Spaces. A bookmark opens its saved address.
  public enum Destination: Hashable, Sendable {
    case tab(UUID)
    case bookmark(URL)
  }

  /// Display metadata for one match. Page body text is never returned to the UI.
  public struct Match: Identifiable, Sendable {
    /// The tab or bookmark to activate.
    public let id: Destination
    /// The saved title, falling back to the host or a label for an empty tab.
    public let title: String
    /// The tab or bookmark address, when available.
    public let url: URL?
    /// The owning Space or the bookmark collection.
    public let location: String
  }

  private struct Entry: Sendable {
    let match: Match
    let title: String
    let pageTitle: String?
    let host: String
    let metadata: Data
    let content: Data

    init(_ match: Match, pageTitle: String? = nil, content: String = "") {
      self.match = match
      title = match.title.lowercased()
      self.pageTitle = pageTitle?.lowercased()
      host = match.url?.host?.lowercased() ?? ""
      // Query words cannot cross the separator. Cache normalized UTF-8 so each keystroke
      // can search the fields together without repeating Foundation string conversions.
      let address = match.url?.absoluteString.lowercased() ?? ""
      let fields = [title, self.pageTitle, address].compactMap { $0 }.joined(separator: "\n")
      metadata = Data(fields.precomposedStringWithCanonicalMapping.utf8)
      self.content = Data(content.lowercased().precomposedStringWithCanonicalMapping.utf8)
    }
  }

  private let entries: [Entry]

  /// Builds from an immutable workspace without realizing any tabs. Private snapshots use
  /// private tab metadata only. The caller supplies transient, eligible regular-page text.
  public init(
    session: BrowserSession, library: BrowsingLibrary, isPrivate: Bool, text: [UUID: String]
  ) {
    var entries: [Entry] = []
    spaces: for space in session.spaces {
      for tab in space.tabs where tab.isPrivate == isPrivate {
        if Task.isCancelled { break spaces }
        let url = tab.url ?? tab.pin?.home
        entries.append(
          Entry(
            Match(
              id: .tab(tab.id), title: tab.displayTitle ?? url?.host ?? "New Tab",
              url: url, location: space.name), pageTitle: tab.customName == nil ? nil : tab.title,
            content: isPrivate ? "" : text[tab.id] ?? ""))
      }
    }
    if !isPrivate {
      for page in library.bookmarks {
        if Task.isCancelled { break }
        entries.append(
          Entry(
            Match(
              id: .bookmark(page.url), title: page.title ?? page.url.host ?? "Bookmark",
              url: page.url, location: "Bookmark")))
      }
    }
    self.entries = entries
  }

  /// Returns the best matches in stable workspace/library order. Exact titles and hosts precede
  /// prefixes, other metadata matches, and body-only matches. An empty query returns the first candidates in that order.
  public func matches(_ query: String, limit: Int = 8) -> [Match] {
    guard limit > 0 else { return [] }
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if term.isEmpty { return entries.prefix(limit).map(\.match) }
    let words = term.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).map
    { Data($0.utf8) }
    var buckets = Array(repeating: [Match](), count: 4)
    for entry in entries {
      if Task.isCancelled { return [] }
      let rank: Int
      if entry.title == term || entry.pageTitle == term || entry.host == term {
        rank = 0
      } else if entry.title.hasPrefix(term) || entry.pageTitle?.hasPrefix(term) == true
        || entry.host.hasPrefix(term)
      {
        rank = 1
      } else if buckets[0].count + buckets[1].count + buckets[2].count >= limit {
        // At this point only another exact match or prefix can enter the visible results.
        continue
      } else if words.allSatisfy({ entry.metadata.range(of: $0) != nil }) {
        rank = 2
      } else if !entry.content.isEmpty
        && words.allSatisfy({
          entry.metadata.range(of: $0) != nil || entry.content.range(of: $0) != nil
        })
      {
        rank = 3
      } else {
        continue
      }
      if buckets[rank].count < limit { buckets[rank].append(entry.match) }
      if buckets[0].count == limit { break }
    }
    return Array(buckets.joined().prefix(limit))
  }
}
