// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Local contents of a browser bookmark export before the user approves any changes.
public struct BookmarkImport: Sendable {
  /// The effect of importing into the library as it exists at preview time.
  public struct Preview: Sendable {
    /// New bookmarks in file order. Existing addresses always keep their titles and folders.
    public let additions: [BrowsingLibrary.Page]
    /// Repeated addresses in the export or the destination library.
    public let duplicates: Int
    /// Entries without an admissible web URL.
    public let skipped: Int
  }

  private var entries: [BrowsingLibrary.Page] = []
  private var skipped = 0

  /// Starts a new, empty import.
  public init() {}

  /// Considers one anchor without resolving relative URLs or loading any resources.
  public mutating func append(address: String?, title: String, folderPath: [String]) {
    guard let address,
      let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
      AddressIntent.allowsNavigation(to: url)
    else {
      skipped += 1
      return
    }
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    entries.append(
      .init(
        url: url, title: name.isEmpty ? nil : name,
        folderPath: folderPath.isEmpty ? nil : folderPath))
  }

  /// Counts duplicates against the selected profile, also suppressing repeats across folders.
  public func preview(in library: BrowsingLibrary) -> Preview {
    var seen = Set(library.bookmarks.map(\.url))
    let additions = entries.filter { seen.insert($0.url).inserted }
    return Preview(
      additions: additions, duplicates: entries.count - additions.count, skipped: skipped)
  }
}
