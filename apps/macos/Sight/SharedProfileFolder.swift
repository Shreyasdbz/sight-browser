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

  private let verifyDirectory: @Sendable () throws -> Void
  private let root: URL
  private let stateDirectory: URL
  private static let maximumBytes = 64 * 1024 * 1024

  /// The location owner supplies a separate local state directory for each workspace selection.
  init(root: URL, stateDirectory: URL, verifyDirectory: @escaping @Sendable () throws -> Void = {}) throws {
    let shared = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    let state = stateDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    guard root.isFileURL, stateDirectory.isFileURL, !shared.starts(with: state),
      !state.starts(with: shared)
    else { throw FolderError.overlappingFolders }
    self.verifyDirectory = verifyDirectory
    self.root = root
    self.stateDirectory = stateDirectory
  }

  /// Stages offline changes locally before contacting the provider. A failed exchange leaves
  /// both the user's normal session and the prior merge history available for a later retry.
  func prepare(_ local: SharedProfile, online: Bool = true) throws -> SharedProfile {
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
    let merged = try exchange(local, staged: checkpoint?.journal, writer: writer, joiningFrom: original)
    let next = DeviceProfileCheckpoint(journal: merged, observed: local)
    if next != checkpoint { try next.save(to: file) }
    if checkpoint == nil { try? FileManager.default.removeItem(at: file.appendingPathExtension("joining")) }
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

  private func exchange(
    _ local: SharedProfile, staged baseline: ProfileJournal?, writer: UUID, joiningFrom initial: SharedProfile?
  ) throws -> ProfileJournal {
    try verifyDirectory()
    let prefix = "sight-profile-" + (local.id?.uuidString ?? "default") + "-"
    let own = root.appendingPathComponent(prefix + writer.uuidString + ".json")
    let files = FileManager.default
    let children = try coordinatedRead(root, options: .immediatelyAvailableMetadataOnly) {
      directory in
      try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }
    var journal = baseline
    func incorporate(_ item: URL) throws {
      let peer = try ProfileJournal.decode(Self.read(item), for: local.id)
      if journal == nil { journal = peer } else { try journal?.merge(peer) }
    }
    for url in children {
      let name = url.lastPathComponent
      if name.hasPrefix("." + prefix), name.hasSuffix(".json.icloud") {
        try? files.startDownloadingUbiquitousItem(at: url)
        throw FolderError.awaitingDownload
      }
      guard name.hasPrefix(prefix), name.hasSuffix(".json") else { continue }
      let status = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
      if let download = status.ubiquitousItemDownloadingStatus, download != .current {
        try? files.startDownloadingUbiquitousItem(at: url)
        throw FolderError.awaitingDownload
      }
      try coordinatedRead(url) { item in
        try incorporate(item)
        for conflict in NSFileVersion.unresolvedConflictVersionsOfItem(at: item) ?? [] {
          try incorporate(conflict.url)
        }
      }
    }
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

    var coordinationError: NSError?
    var publication: Result<ProfileJournal, Error>?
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
        var data = try merged.encode()
        if let current, data != current {
          try merged.merge(ProfileJournal.decode(current, for: local.id))
          data = try merged.encode()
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
