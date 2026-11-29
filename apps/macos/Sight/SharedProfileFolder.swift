// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import SightCore

/// Exchanges one writer file per profile and device in an existing user-owned workspace folder.
/// The device checkpoint survives interruptions between publishing, applying and saving a change.
actor SharedProfileFolder {
  enum FolderError: Error, Equatable {
    case unavailable
    case awaitingDownload
    case unreadableRecord
    case recordTooLarge
    case overlappingFolders
  }

  private let requestDownload: @Sendable (URL) throws -> Void
  private let verifyDirectory: @Sendable () throws -> Void
  private let root: URL
  let stateDirectory: URL
  private static let maximumBytes = 64 * 1024 * 1024

  /// The location owner supplies a separate local state directory for each workspace selection.
  init(
    root: URL, stateDirectory: URL,
    requestDownload: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.startDownloadingUbiquitousItem(at: $0)
    },
    verifyDirectory: @escaping @Sendable () throws -> Void = {}
  ) throws {
    let shared = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    let state = stateDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    guard root.isFileURL, stateDirectory.isFileURL, !shared.starts(with: state),
      !state.starts(with: shared)
    else { throw FolderError.overlappingFolders }
    self.requestDownload = requestDownload
    self.verifyDirectory = verifyDirectory
    self.root = root
    self.stateDirectory = stateDirectory
  }

  func stageMissingBaselines(from join: WorkspaceJoin) async throws {
    for profile in try await join.profiles(needingBaselineIn: stateDirectory) {
      try DeviceProfileCheckpoint.stageJoin(profile, in: stateDirectory)
    }
  }

  /// Stages offline changes locally before contacting the provider. A failed exchange leaves
  /// both the user's normal session and the prior merge history available for a later retry.
  func prepare(_ local: SharedProfile, online: Bool = true, listing: Listing? = nil) throws
    -> SharedProfile
  {
    try Task.checkCancellation()
    let writer = try DeviceProfileCheckpoint.writer(in: stateDirectory)
    let file = checkpointFile(local.id)
    var checkpoint = try DeviceProfileCheckpoint.load(file, profileID: local.id)
    if var pending = checkpoint, pending.observed != local {
      try pending.journal.record(local, since: pending.observed, writer: writer)
      pending.observed = local
      try pending.save(to: file)
      checkpoint = pending
    }
    guard online else { throw FolderError.unavailable }
    var original: SharedProfile?
    if checkpoint == nil, let saved = try DeviceProfileCheckpoint.joiningProfile(for: file) {
      guard saved.id == local.id else { throw SessionStoreError.corruptSnapshot }
      original = saved
    }
    let merged = try exchange(
      local, staged: checkpoint?.journal, writer: writer, joiningFrom: original, listing: listing)
    let next = DeviceProfileCheckpoint(journal: merged, observed: local)
    if next != checkpoint { try next.save(to: file) }
    if checkpoint == nil {
      try? FileManager.default.removeItem(at: file.appendingPathExtension("joining"))
    }
    return try merged.resolved()
  }

  /// Offers the last known good state after a provider failure. Only a successfully staged
  /// input may be recovered, so a failed local write cannot overwrite newer browsing changes.
  func cachedProfile(for input: SharedProfile) throws -> SharedProfile? {
    guard
      let checkpoint = try DeviceProfileCheckpoint.load(
        checkpointFile(input.id), profileID: input.id),
      checkpoint.observed == input
    else { return nil }
    return try checkpoint.journal.resolved()
  }

  func lastAcknowledgedProfile(id: UUID?) throws -> SharedProfile? {
    try DeviceProfileCheckpoint.load(checkpointFile(id), profileID: id)?.observed
  }

  private func checkpointFile(_ id: UUID?) -> URL {
    DeviceProfileCheckpoint.file(in: stateDirectory, profileID: id)
  }

  /// Advance the observed baseline only after both of the normal local stores contain this view.
  func acknowledge(_ durable: SharedProfile) throws -> Bool {
    let file = checkpointFile(durable.id)
    guard var checkpoint = try DeviceProfileCheckpoint.load(file, profileID: durable.id),
      try checkpoint.journal.resolved() == durable
    else { return false }
    if checkpoint.observed != durable {
      checkpoint.observed = durable
      try checkpoint.save(to: file)
    }
    return true
  }

  /// A single provider enumeration can serve every inactive profile in the same pass.
  struct Listing: Sendable {
    fileprivate(set) var indexFiles: [URL] = []
    fileprivate var files: [UUID?: [URL]] = [:]
    var namedIDs: [UUID] { files.keys.compactMap { $0 }.sorted { $0.uuidString < $1.uuidString } }
  }

  func list() throws -> Listing {
    try verifyDirectory()
    let children = try coordinatedRead(root, options: .immediatelyAvailableMetadataOnly) {
      try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
    }
    let prefix = "sight-profile-"
    var listing = Listing()
    for url in children {
      let name = url.lastPathComponent
      let visible =
        name.hasPrefix(".") && name.hasSuffix(".json.icloud")
        ? name.dropFirst().dropLast(".icloud".count) : name[...]
      guard visible.hasSuffix(".json") else { continue }
      if visible.hasPrefix("sight-index-") {
        listing.indexFiles.append(url)
        continue
      }
      guard visible.hasPrefix(prefix) else { continue }
      let scope = visible.dropFirst(prefix.count)
      if scope.hasPrefix("default-") {
        listing.files[nil, default: []].append(url)
      } else if scope.dropFirst(36).first == "-",
        let id = UUID(uuidString: String(scope.prefix(36)))
      {
        listing.files[id, default: []].append(url)
      }
    }
    return listing
  }

  /// Only a validated journal establishes a new profile. Keep its baseline on this Mac so
  /// an immediate first edit remains a new revision even when the folder goes offline.
  func receiveNewProfile(_ id: UUID, from listing: Listing) throws -> SharedProfile {
    let file = checkpointFile(id)
    let cached = try DeviceProfileCheckpoint.load(file, profileID: id)
    guard let journal = try readJournals(id, from: listing, merging: cached?.journal) else {
      throw FolderError.unreadableRecord
    }
    try Task.checkCancellation()
    try verifyDirectory()
    let profile = try journal.resolved()
    _ = try DeviceProfileCheckpoint.writer(in: stateDirectory)
    try DeviceProfileCheckpoint(journal: journal, observed: profile).save(to: file)
    return profile
  }

  private func readJournals(_ id: UUID?, from listing: Listing, merging baseline: ProfileJournal?)
    throws -> ProfileJournal?
  {
    var journal = baseline
    try readRecords(listing.files[id] ?? []) { data in
      let peer = try ProfileJournal.decode(data, for: id)
      if journal == nil { journal = peer } else { try journal?.merge(peer) }
    }
    return journal
  }

  func readRecords(_ urls: [URL], incorporate: (Data) throws -> Void) throws {
    try verifyDirectory()
    try requestPendingDownloads(urls)
    for url in urls {
      try Task.checkCancellation()
      try coordinatedRead(url) { item in
        try incorporate(Self.read(item))
        for conflict in NSFileVersion.unresolvedConflictVersionsOfItem(at: item) ?? [] {
          try incorporate(Self.read(conflict.url))
        }
      }
    }
  }

  /// Request every cloud-only or stale writer before reading this profile or index.
  /// A slow or rejected request must not prevent the provider from fetching its siblings.
  private func requestPendingDownloads(_ urls: [URL]) throws {
    var pending = false
    var firstError: Error?
    for url in urls {
      try Task.checkCancellation()
      do {
        if !url.lastPathComponent.hasSuffix(".json.icloud") {
          let status = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
          guard let download = status.ubiquitousItemDownloadingStatus, download != .current else { continue }
        }
        pending = true
        try requestDownload(url)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        if firstError == nil { firstError = error }
      }
    }
    try Task.checkCancellation()
    if let firstError { throw firstError }
    if pending { throw FolderError.awaitingDownload }
  }

  private func exchange(
    _ local: SharedProfile, staged baseline: ProfileJournal?, writer: UUID,
    joiningFrom initial: SharedProfile?, listing: Listing?
  ) throws -> ProfileJournal {
    let prefix = "sight-profile-" + (local.id?.uuidString ?? "default") + "-"
    let journal = try readJournals(local.id, from: listing ?? list(), merging: baseline)
    var merged: ProfileJournal
    if baseline != nil, let journal {
      merged = journal
    } else {
      // Entries already present when joining follow legacy migration rules. An edit made
      // after choosing the folder is a new operation, even before the first exchange ran.
      let original = initial.flatMap { $0.id == local.id ? $0 : nil } ?? local
      merged = try ProfileJournal(
        importing: original, writer: writer, peers: journal.map { [$0] } ?? [])
      if original != local { try merged.record(local, since: original, writer: writer) }
    }

    return try publish(
      merged, name: prefix + writer.uuidString + ".json", encode: { try $0.encode() }
    ) { result, bytes in
      try result.merge(ProfileJournal.decode(bytes, for: local.id))
    }
  }

  func publish<T>(
    _ journal: T, name: String, encode: (T) throws -> Data, merge: (inout T, Data) throws -> Void
  ) throws -> T {
    let own = root.appendingPathComponent(name)
    var merged = journal
    var coordinationError: NSError?
    var publication: Result<T, Error>?
    NSFileCoordinator().coordinate(
      writingItemAt: own, options: .forMerging, error: &coordinationError
    ) { item in
      publication = Result {
        try Task.checkCancellation()
        try verifyDirectory()
        var current: Data?
        do { current = try Self.read(item) } catch let error as POSIXError
          where error.code == .ENOENT
        {}
        // Recheck inside the write coordination. A restored copy of this writer can appear
        // between listing the folder and replacing our file.
        var data = try encode(merged)
        if let current, data != current {
          try merge(&merged, current)
          data = try encode(merged)
        }
        guard data.count <= Self.maximumBytes else { throw FolderError.recordTooLarge }
        try Task.checkCancellation()
        if data != current { try data.write(to: item, options: .atomic) }
        return merged
      }
    }
    if let coordinationError { throw coordinationError }
    guard let publication else { throw FolderError.unreadableRecord }
    return try publication.get()
  }

  private func coordinatedRead<T>(
    _ url: URL, options: NSFileCoordinator.ReadingOptions = [],
    _ read: (URL) throws -> T
  ) throws -> T {
    var error: NSError?
    var value: Result<T, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: options, error: &error) { item in
      value = Result { try read(item) }
    }
    if let error { throw error }
    guard let value else { throw FolderError.unreadableRecord }
    return try value.get()
  }

  private static func read(_ url: URL) throws -> Data {
    // Open the coordinated item itself. A provider-controlled symlink or pipe must never
    // redirect a read into another folder or block the sync worker.
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
      throw FolderError.unreadableRecord
    }
    guard info.st_size <= Self.maximumBytes else { throw FolderError.recordTooLarge }
    var data = Data()
    while let chunk = try file.read(
      upToCount: min(1024 * 1024, Self.maximumBytes + 1 - data.count)), !chunk.isEmpty
    {
      data.append(chunk)
      guard data.count <= Self.maximumBytes else { throw FolderError.recordTooLarge }
    }
    return data
  }
}
