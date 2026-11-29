// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import SightCore

/// Exchanges one writer file per profile and device in an existing user-owned workspace folder.
/// The caller owns the device-local checkpoint and applies the returned journal to the Mac shell.
actor SharedProfileFolder {
  enum FolderError: Error, Equatable {
    case awaitingDownload
    case unreadableRecord
    case recordTooLarge
  }

  private let root: URL
  private let writer: UUID
  private static let maximumBytes = 64 * 1024 * 1024

  init(root: URL, writer: UUID) {
    self.root = root
    self.writer = writer
  }

  func exchange(_ local: SharedProfile, since baseline: ProfileJournal?) throws -> ProfileJournal {
    let prefix = "sight-profile-" + (local.id?.uuidString ?? "default") + "-"
    let own = root.appendingPathComponent(prefix + writer.uuidString + ".json")
    let files = FileManager.default
    let children = try coordinatedRead(root, options: .immediatelyAvailableMetadataOnly) {
      directory in
      try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }
    var journal = baseline
    try journal?.record(local, writer: writer)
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
      merged = try ProfileJournal(
        importing: local, writer: writer, peers: journal.map { [$0] } ?? [])
    }

    var coordinationError: NSError?
    var publication: Result<ProfileJournal, Error>?
    NSFileCoordinator().coordinate(
      writingItemAt: own, options: .forMerging, error: &coordinationError
    ) { item in
      publication = Result {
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
