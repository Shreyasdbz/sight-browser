// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A local address-field result. Its URL identifies duplicate destinations, while its
/// source determines whether accepting it navigates or selects an existing tab.
public struct LocalAddressMatch: Equatable, Identifiable, Sendable {
  /// The source shown in the row and the identity to revalidate on selection.
  public enum Source: Equatable, Sendable {
    case tab(id: UUID, window: UUID?, space: String)
    case bookmark, history
  }

  public let url: URL
  public let title: String?
  public let source: Source
  public var id: URL { url }

  /// A point-in-time window snapshot. The caller supplies only windows in the same profile.
  public struct Window: Equatable, Sendable {
    public let id: UUID?
    public let session: BrowserSession

    public init(id: UUID?, session: BrowserSession) {
      self.id = id
      self.session = session
    }
  }

  // History-only callers use the same prefix rules while retaining their original recency order.
  static func prefixRank(_ term: String, url: URL, title: String?) -> Int? {
    let address = url.absoluteString.lowercased()
    let authority = address.range(of: "://").map { address[$0.upperBound...] } ?? address[...]
    let bare = authority.hasPrefix("www.") ? authority.dropFirst(4) : authority
    if address.hasPrefix(term) || authority.hasPrefix(term) || bare.hasPrefix(term) {
      let host = url.host?.lowercased() ?? ""
      return term == host || (host.hasPrefix("www.") && term == host.dropFirst(4)) ? 0 : 1
    }
    return title?.lowercased().hasPrefix(term) == true ? 2 : nil
  }

  /// Finds five distinct regular destinations. Exact hosts precede address prefixes and
  /// title prefixes. Within each tier, open tabs precede bookmarks and most-recent history.
  /// Matching reads only saved metadata and may run in a cancellable background task.
  public static func matches(_ text: String, library: BrowsingLibrary, windows: [Window]) -> [Self]
  {
    let term = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !term.isEmpty,
      windows.first(where: { $0.id == nil }).map({
        $0.session.selectedID.flatMap($0.session.tab)?.isPrivate != true
      }) ?? true
    else { return [] }
    var buckets = Array(repeating: [Self](), count: 9)
    var open: [URL: Self] = [:]

    func offer(_ url: URL, title: String?, source: Source, priority: Int) {
      guard let rank = prefixRank(term, url: url, title: title) else { return }
      let tab = open[url]
      let bucket = rank * 3 + (tab == nil ? priority : 0)
      guard buckets[bucket].count < 5, !buckets[bucket].contains(where: { $0.url == url }) else {
        return
      }
      buckets[bucket].append(tab ?? Self(url: url, title: title, source: source))
    }

    for window in windows {
      if window.session.selectedID.flatMap(window.session.tab)?.isPrivate == true { continue }
      for space in window.session.spaces {
        for tab in space.tabs where tab.isSearchableFromAnotherWindow {
          if Task.isCancelled { return [] }
          guard let url = tab.url, !(window.id == nil && tab.id == window.session.selectedID) else {
            continue
          }
          let source = Source.tab(id: tab.id, window: window.id, space: space.name)
          if open[url] == nil {
            open[url] = Self(url: url, title: tab.displayTitle, source: source)
          }
          offer(url, title: tab.displayTitle, source: source, priority: 0)
        }
      }
    }
    for page in library.bookmarks {
      if Task.isCancelled { return [] }
      offer(page.url, title: page.title, source: .bookmark, priority: 1)
    }
    for page in library.history {
      if Task.isCancelled { return [] }
      offer(page.url, title: page.title, source: .history, priority: 2)
    }
    var results: [Self] = []
    for bucket in buckets {
      for match in bucket where !results.contains(where: { $0.url == match.url }) {
        results.append(match)
        if results.count == 5 { return results }
      }
    }
    return results
  }
}
