// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

/// A device-local receipt distinguishes newly edited settings from a partially applied offer.
struct WorkspaceIndexCheckpoint {
  let journal: WorkspaceIndexJournal
  let observed: SharedWorkspaceIndex

  private struct File: Codable {
    let version: Int
    let journal: Data
    let observed: Data
  }

  static func stageJoin(_ index: SharedWorkspaceIndex, in directory: URL) throws {
    let files = FileManager.default
    let joining = directory.appendingPathComponent("index.joining")
    guard !files.fileExists(atPath: directory.appendingPathComponent("index.json").path),
      !files.fileExists(atPath: joining.path)
    else { return }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    try index.encode().write(to: joining, options: .atomic)
  }

  static func dataIfPresent(_ url: URL) throws -> Data? {
    do { return try Data(contentsOf: url) } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile
    { return nil }
  }

  static func load(_ url: URL) throws -> Self? {
    guard let bytes = try dataIfPresent(url) else { return nil }
    let file = try JSONDecoder().decode(File.self, from: bytes)
    guard file.version == 1 else { throw SessionStoreError.unsupportedVersion(file.version) }
    return try Self(
      journal: WorkspaceIndexJournal.decode(file.journal),
      observed: SharedWorkspaceIndex.decode(file.observed))
  }

  func save(_ url: URL) throws {
    let file = try File(version: 1, journal: journal.encode(), observed: observed.encode())
    try JSONEncoder().encode(file).write(to: url, options: .atomic)
  }
}

extension SharedProfileFolder {
  /// Reconciles local changes with per-writer index journals. Only fetch a join baseline
  /// from the provider after it can supply every matching writer and conflict copy.
  func prepareIndex(
    _ local: SharedWorkspaceIndex, joiningFrom initial: SharedWorkspaceIndex?, online: Bool
  ) throws -> SharedWorkspaceIndex? {
    try Task.checkCancellation()
    let writer = try DeviceProfileCheckpoint.writer(in: stateDirectory)
    let file = stateDirectory.appendingPathComponent("index.json")
    let checkpoint = try WorkspaceIndexCheckpoint.load(file)
    var journal = checkpoint?.journal
    if let checkpoint, checkpoint.observed != local {
      try journal?.record(local, since: checkpoint.observed, writer: writer)
      if let journal { try WorkspaceIndexCheckpoint(journal: journal, observed: local).save(file) }
    }
    guard online else { return try journal?.resolved() }

    let joining = stateDirectory.appendingPathComponent("index.joining")
    if checkpoint == nil, let initial {
      try WorkspaceIndexCheckpoint.stageJoin(initial, in: stateDirectory)
    }
    try readRecords(list().indexFiles) { bytes in
      let peer = try WorkspaceIndexJournal.decode(bytes)
      if journal == nil { journal = peer } else { try journal?.merge(peer) }
    }
    let original =
      try checkpoint == nil
      ? WorkspaceIndexCheckpoint.dataIfPresent(joining).map(SharedWorkspaceIndex.decode) ?? local
      : local
    var merged = journal ?? WorkspaceIndexJournal(original, writer: writer)
    if checkpoint == nil {
      try merged.includeLocalProfiles(original, writer: writer)
      try merged.record(local, since: original, writer: writer)
    }
    merged = try publish(
      merged, name: "sight-index-" + writer.uuidString + ".json", encode: { try $0.encode() }
    ) {
      try $0.merge(WorkspaceIndexJournal.decode($1))
    }
    if checkpoint?.observed != local || checkpoint?.journal != merged {
      try WorkspaceIndexCheckpoint(journal: merged, observed: local).save(file)
    }
    if checkpoint == nil { try? FileManager.default.removeItem(at: joining) }
    return try merged.resolved()
  }

  func cachedIndex(for input: SharedWorkspaceIndex) throws -> SharedWorkspaceIndex? {
    let file = stateDirectory.appendingPathComponent("index.json")
    guard let checkpoint = try WorkspaceIndexCheckpoint.load(file), checkpoint.observed == input
    else { return nil }
    return try checkpoint.journal.resolved()
  }

  /// Only acknowledge the projection that the browser actually applied. Missing profile
  /// files keep their place in the journal until the profile can be validated and discovered.
  func acknowledgeIndex(_ observed: SharedWorkspaceIndex) throws {
    let file = stateDirectory.appendingPathComponent("index.json")
    guard let checkpoint = try WorkspaceIndexCheckpoint.load(file) else {
      throw FolderError.unreadableRecord
    }
    let offer = try checkpoint.journal.resolved()
    let ids = Set(observed.profileOrder)
    guard observed.appearance == offer.appearance,
      offer.profileOrder.filter(ids.contains) == observed.profileOrder
    else { throw FolderError.unreadableRecord }
    if checkpoint.observed != observed {
      try WorkspaceIndexCheckpoint(journal: checkpoint.journal, observed: observed).save(file)
    }
  }
}
