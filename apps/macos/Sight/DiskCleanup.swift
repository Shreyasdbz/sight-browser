// SPDX-License-Identifier: MPL-2.0
import Observation
import WebKit

/// Website data categories that can be reviewed for removal from a regular profile.
enum StorageCategory: String, CaseIterable, Identifiable {
  case cookies, localStorage, indexedDB, fileSystem, fetchCache, diskCache, workers
  case mediaKeys, deviceIDs, searches, webSQL, legacyCache

  var id: Self { self }

  var title: String {
    switch self {
    case .cookies: "Cookies"
    case .localStorage: "Local storage"
    case .indexedDB: "IndexedDB storage"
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

  struct DatabaseFootprint {
    let key: String
    let origin: String
    let embeddedUnder: String?
    let bytes: Int64?

    var scope: String { embeddedUnder.map { "Embedded under " + $0 } ?? "First-party storage" }
  }

  struct WorkerRegistration {
    let token: String
    let scopeURL: String
    let embeddedUnder: String?
    var storageScope: String { embeddedUnder.map { "Embedded under " + $0 } ?? "First-party storage" }
  }

  struct Site: Identifiable {
    let name: String
    let categories: [StorageCategory]
    var cookieCount: Int? = nil
    var database: DatabaseFootprint?
    var worker: WorkerRegistration?
    var id: String { worker?.token ?? database?.key ?? name }
    var reviewName: String {
      if let worker { return worker.scopeURL + " · " + worker.storageScope }
      return database.map { name + " · " + $0.scope } ?? name
    }
  }

  let profileName: String
  typealias RemoveData = @MainActor (Set<String>, [WKWebsiteDataRecord]) async -> Void
  /// The removal closure retains the records and engine context that produced this inventory.
  private struct Inventory {
    let sites: [Site]
    var unavailable: Set<StorageCategory> = []
    let remove: @MainActor ([Item]) async -> Bool
  }
  let isChromium: Bool
  private let fetchInventory: @MainActor () async -> Inventory?
  private let didStartRemoval: (Task<Void, Never>) -> Void
  private let loadedPages: @MainActor () -> [PageDriver]
  @ObservationIgnored private var inventory: Inventory?
  @ObservationIgnored private var available = Set<Item>()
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
  private(set) var unavailable: Set<StorageCategory> = []
  var inventoryNotice: String? {
    guard !unavailable.isEmpty else { return nil }
    let names = unavailable.map(\.title).sorted().joined(separator: ", ")
    return "Couldn’t read " + names + ". Try Refresh."
  }
  private(set) var feedback: String?

  init(
    profileName: String, store: WKWebsiteDataStore, remove: RemoveData? = nil,
    didStartRemoval: @escaping (Task<Void, Never>) -> Void = { _ in },
    loadedPages: @escaping @MainActor () -> [PageDriver]
  ) {
    self.profileName = profileName
    isChromium = false
    self.didStartRemoval = didStartRemoval
    self.loadedPages = loadedPages
    let delete = remove ?? { types, records in await store.removeData(ofTypes: types, for: records) }
    fetchInventory = {
      let types = Set(StorageCategory.allCases.map(\.webKitType))
      let current = await store.dataRecords(ofTypes: types)
      let records = Dictionary(grouping: current, by: \.displayName)
      let sites = records.keys.sorted().compactMap { name -> Site? in
        let types = records[name, default: []].reduce(into: Set<String>()) { $0.formUnion($1.dataTypes) }
        let categories = StorageCategory.allCases.filter { types.contains($0.webKitType) }
        return categories.isEmpty ? nil : Site(name: name, categories: categories)
      }
      return Inventory(sites: sites) { items in
        // Clear each category only on the sites reviewed for that category.
        for (category, group) in Dictionary(grouping: items, by: \.category) {
          let scoped = group.flatMap { records[$0.site, default: []] }.filter { $0.dataTypes.contains(category.webKitType) }
          if !scoped.isEmpty { await delete([category.webKitType], scoped) }
        }
        return true
      }
    }
  }

  init(profileName: String, readCookies: @escaping @MainActor () async -> [String: Int]?,
       removeCookies: @escaping @MainActor (Set<String>) async -> Bool,
       readDatabases: @escaping @MainActor () async -> [DatabaseFootprint]?,
       removeDatabases: @escaping @MainActor (Set<String>) async -> Bool,
       visitWorkers: @escaping @MainActor (Set<String>) async -> [WorkerRegistration]?,
       didStartRemoval: @escaping (Task<Void, Never>) -> Void) {
    self.profileName = profileName
    isChromium = true
    self.didStartRemoval = didStartRemoval
    loadedPages = { [] }
    fetchInventory = {
      guard let counts = await readCookies() else { return nil }
      let databases = await readDatabases()
      let registrations = await visitWorkers([])
      let cookies = counts.keys.sorted().map { Site(name: $0, categories: [.cookies], cookieCount: counts[$0]) }
      let footprints = (databases ?? []).sorted { $0.key < $1.key }.map {
        Site(name: $0.origin, categories: [.indexedDB], database: $0)
      }
      let workers = (registrations ?? []).map { Site(name: $0.scopeURL, categories: [.workers], worker: $0) }
        .sorted { $0.reviewName < $1.reviewName }
      var unavailable: Set<StorageCategory> = []
      if databases == nil { unavailable.insert(.indexedDB) }
      if registrations == nil { unavailable.insert(.workers) }
      return Inventory(sites: cookies + footprints + workers, unavailable: unavailable) { items in
        let domains = Set(items.filter { $0.category == .cookies }.map(\.site))
        let keys = Set(items.filter { $0.category == .indexedDB }.map(\.site))
        var removed = true
        if !domains.isEmpty { removed = await removeCookies(domains) }
        if !keys.isEmpty {
          let cleared = await removeDatabases(keys)
          removed = removed && cleared
        }
        let workerIDs = Set(items.filter { $0.category == .workers }.map(\.site))
        if !workerIDs.isEmpty {
          let acknowledged = await visitWorkers(workerIDs) != nil
          removed = removed && acknowledged
        }
        return removed
      }
    }
  }

  func close() {
    active = false
    estimatesTask?.cancel()
    inventory = nil
    unavailable = []
    available.removeAll()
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
    let current = await fetchInventory()
    guard active else { return }
    inventory = current
    sites = current?.sites ?? []
    available.removeAll(keepingCapacity: true)
    var totals: [StorageCategory: Int] = [:]
    for site in sites {
      for category in site.categories {
        totals[category, default: 0] += 1
        available.insert(Item(site: site.id, category: category))
      }
    }
    counts = totals
    selection.formIntersection(available)
    hasLoaded = current != nil
    unavailable = current?.unavailable ?? []
    if current == nil { feedback = "Couldn’t read website data for this profile. Try Refresh." }
    if !isChromium { measureOpenOrigins() }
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
    available.contains(item)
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
    guard active, !isClearing, let preview, !preview.isEmpty, let inventory else { return }
    isClearing = true
    var removalSucceeded = false
    let removal = Task { removalSucceeded = await inventory.remove(preview) }
    didStartRemoval(removal)
    await removal.value
    await readInventory()
    if active && hasLoaded {
      let remaining = preview.filter(contains)
      selection = Set(remaining)
      if unavailable.contains(.indexedDB), preview.contains(where: { $0.category == .indexedDB }) {
        feedback = "Couldn’t verify IndexedDB removal."
      } else if !removalSucceeded {
        feedback = "Chromium couldn’t confirm removal. Review the refreshed list."
      } else if unavailable.contains(.workers), preview.contains(where: { $0.category == .workers }) {
        feedback = "Chromium acknowledged the removal, but couldn’t refresh the service worker list."
      } else if remaining.isEmpty && preview.allSatisfy({ $0.category == .workers }) && isChromium {
        feedback = "Chromium confirmed the selected service workers were unregistered."
      } else {
        feedback = remaining.isEmpty
          ? "The selected data no longer appears in this profile."
          : "\(remaining.count) selected site and category combinations still contain data. Open sites can create data again."
      }
    }
    self.preview = nil
    isClearing = false
  }
}
