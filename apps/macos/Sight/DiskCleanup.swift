// SPDX-License-Identifier: MPL-2.0
import Observation
import WebKit

/// Website data that WebKit can inspect and remove by domain in a persistent profile.
enum StorageCategory: String, CaseIterable, Identifiable {
  case cookies, localStorage, indexedDB, fileSystem, fetchCache, diskCache, workers
  case mediaKeys, deviceIDs, searches, webSQL, legacyCache

  var id: Self { self }

  var title: String {
    switch self {
    case .cookies: "Cookies"
    case .localStorage: "Local storage"
    case .indexedDB: "IndexedDB databases"
    case .fileSystem: "Site files"
    case .fetchCache: "Offline caches"
    case .diskCache: "Web cache"
    case .workers: "Service workers"
    case .mediaKeys: "Media licenses"
    case .deviceIDs: "Device identifiers"
    case .searches: "Search field history"
    case .webSQL: "Web SQL databases"
    case .legacyCache: "Legacy offline caches"
    }
  }

  var consequence: String {
    switch self {
    case .cookies: "You may be signed out and lose site preferences."
    case .localStorage, .indexedDB, .webSQL, .fileSystem:
      "Locally saved work, drafts and settings may be lost."
    case .diskCache: "Pages may download resources again."
    case .fetchCache, .workers, .legacyCache:
      "Offline features may stop working until you revisit the site."
    case .mediaKeys: "Protected media may require a new license."
    case .deviceIDs: "Sites may need to identify your camera or microphone again."
    case .searches: "Previously entered search suggestions may disappear."
    }
  }

  var webKitType: String {
    switch self {
    case .cookies: WKWebsiteDataTypeCookies
    case .localStorage: WKWebsiteDataTypeLocalStorage
    case .indexedDB: WKWebsiteDataTypeIndexedDBDatabases
    case .fileSystem: WKWebsiteDataTypeFileSystem
    case .fetchCache: WKWebsiteDataTypeFetchCache
    case .diskCache: WKWebsiteDataTypeDiskCache
    case .workers: WKWebsiteDataTypeServiceWorkerRegistrations
    case .mediaKeys: WKWebsiteDataTypeMediaKeys
    case .deviceIDs: WKWebsiteDataTypeHashSalt
    case .searches: WKWebsiteDataTypeSearchFieldRecentSearches
    case .webSQL: WKWebsiteDataTypeWebSQLDatabases
    case .legacyCache: WKWebsiteDataTypeOfflineWebApplicationCache
    }
  }
}

/// A sheet owns one profile's inventory and its frozen confirmation. Closing it retires its
/// selections. Already-confirmed operations finish against the originally selected store.
@MainActor @Observable
final class DiskCleanup: Identifiable {
  struct Item: Hashable, Identifiable {
    let site: String
    let category: StorageCategory
    var id: Self { self }
  }

  struct Site: Identifiable {
    let name: String
    let categories: [StorageCategory]
    var id: String { name }
  }

  let profileName: String
  typealias RemoveData = @MainActor (Set<String>, [WKWebsiteDataRecord]) async -> Void
  private let remove: RemoveData
  private let store: WKWebsiteDataStore
  private let didStartRemoval: (Task<Void, Never>) -> Void
  private let loadedPages: @MainActor () -> [PageDriver]
  @ObservationIgnored private var records: [String: [WKWebsiteDataRecord]] = [:]
  @ObservationIgnored private var estimatesTask: Task<Void, Never>?
  private var active = true
  private(set) var sites: [Site] = []
  private(set) var counts: [StorageCategory: Int] = [:]
  private(set) var estimates: [String: Int64] = [:]
  private(set) var selection: Set<Item> = []
  private(set) var preview: [Item]?
  private(set) var isLoading = false
  private(set) var isClearing = false
  private(set) var hasLoaded = false
  private(set) var feedback: String?

  init(
    profileName: String, store: WKWebsiteDataStore, remove: RemoveData? = nil,
    didStartRemoval: @escaping (Task<Void, Never>) -> Void = { _ in },
    loadedPages: @escaping @MainActor () -> [PageDriver]
  ) {
    self.profileName = profileName
    self.remove =
      remove ?? { types, records in await store.removeData(ofTypes: types, for: records) }
    self.store = store
    self.didStartRemoval = didStartRemoval
    self.loadedPages = loadedPages
  }

  func close() {
    active = false
    estimatesTask?.cancel()
    records.removeAll()
    preview = nil
    selection.removeAll()
    sites.removeAll()
    counts.removeAll()
    estimates.removeAll()
  }

  func reload() async {
    guard active, !isLoading, !isClearing, preview == nil else { return }
    isLoading = true
    feedback = nil
    await readInventory()
    isLoading = false
  }

  private func readInventory() async {
    guard active else { return }
    estimatesTask?.cancel()
    estimates.removeAll()
    let types = Set(StorageCategory.allCases.map(\.webKitType))
    let current = await store.dataRecords(ofTypes: types)
    guard active else { return }
    records = Dictionary(grouping: current, by: \.displayName)
    var totals: [StorageCategory: Int] = [:]
    sites = records.keys.sorted().compactMap { name in
      let types = records[name, default: []].reduce(into: Set<String>()) {
        $0.formUnion($1.dataTypes)
      }
      let categories = StorageCategory.allCases.filter { types.contains($0.webKitType) }
      guard !categories.isEmpty else { return nil }
      for category in categories { totals[category, default: 0] += 1 }
      return Site(name: name, categories: categories)
    }
    counts = totals
    selection = selection.filter(contains)
    hasLoaded = true
    measureOpenOrigins()
  }

  /// Estimates are optional. A slow or unresponsive page cannot delay inspection or clearing.
  private func measureOpenOrigins() {
    var origins = Set<String>()
    let pages = loadedPages().filter { page in
      guard let origin = page.storageEstimateOrigin else { return false }
      return origins.insert(origin).inserted
    }
    estimatesTask = Task { [weak self] in
      await withTaskGroup(of: (String, Int64)?.self) { group in
        var remaining = pages.makeIterator()
        func enqueue(_ page: PageDriver) {
          group.addTask { @MainActor in
            guard !Task.isCancelled else { return nil }
            return await page.storageEstimate()
          }
        }
        for _ in 0..<4 {
          if let page = remaining.next() { enqueue(page) }
        }
        for await sample in group {
          guard !Task.isCancelled else {
            group.cancelAll()
            return
          }
          if let (origin, bytes) = sample { self?.estimates[origin] = bytes }
          if let page = remaining.next() { enqueue(page) }
        }
      }
    }
  }

  private func contains(_ item: Item) -> Bool {
    records[item.site]?.contains { $0.dataTypes.contains(item.category.webKitType) } == true
  }

  func setSelected(_ value: Bool, item: Item) {
    guard active, !isLoading, !isClearing, preview == nil, contains(item) else { return }
    feedback = nil
    if value { selection.insert(item) } else { selection.remove(item) }
  }

  func preparePreview() {
    guard active, !isLoading, !isClearing, preview == nil, !selection.isEmpty else { return }
    preview = selection.sorted {
      $0.site == $1.site ? $0.category.title < $1.category.title : $0.site < $1.site
    }
  }

  func cancelPreview() {
    guard !isClearing else { return }
    preview = nil
  }

  func confirm() async {
    guard active, !isClearing, let preview, !preview.isEmpty else { return }
    isClearing = true
    // Removing the union of sites and the union of types would clear unchecked combinations.
    // Capture every batch before yielding so closing the sheet cannot split the confirmed work.
    let batches = Dictionary(grouping: preview, by: \.category).map { category, items in
      let scoped = items.flatMap { records[$0.site, default: []] }.filter {
        $0.dataTypes.contains(category.webKitType)
      }
      return (category.webKitType, scoped)
    }
    let removal = Task { [remove] in
      for (type, scoped) in batches where !scoped.isEmpty {
        await remove([type], scoped)
      }
    }
    didStartRemoval(removal)
    await removal.value
    await readInventory()
    if active {
      let remaining = preview.filter(contains)
      selection = Set(remaining)
      feedback =
        remaining.isEmpty
        ? "The selected data no longer appears in this profile."
        : "\(remaining.count) selected site and category combinations still contain data. Open sites can create data again."
    }
    self.preview = nil
    isClearing = false
  }
}
