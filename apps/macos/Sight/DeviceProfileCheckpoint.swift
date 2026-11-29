// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

/// Device-local recovery state. The input snapshot distinguishes still-unapplied remote changes
/// from deliberate edits if the browser exits partway through saving the session and library.
struct DeviceProfileCheckpoint: Equatable {
  var journal: ProfileJournal
  var observed: SharedProfile

  private struct File: Codable {
    let version: Int
    let journal: Data
    let observed: Data
  }

  static func load(_ url: URL, profileID: UUID?) throws -> Self? {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
    let file = try JSONDecoder().decode(File.self, from: data)
    guard file.version == 1 else { throw SessionStoreError.unsupportedVersion(file.version) }
    let observed = try SharedProfile.decode(file.observed)
    guard observed.id == profileID else { throw SessionStoreError.corruptSnapshot }
    return try Self(
      journal: ProfileJournal.decode(file.journal, for: profileID), observed: observed)
  }

  func save(to url: URL) throws {
    let file = try File(version: 1, journal: journal.encode(), observed: observed.encode())
    try JSONEncoder().encode(file).write(to: url, options: .atomic)
  }

  static func file(in directory: URL, profileID: UUID?) -> URL {
    directory.appendingPathComponent((profileID?.uuidString ?? "default") + ".json")
  }

  static func needsJoin(_ id: UUID?, in directory: URL) -> Bool {
    let file = file(in: directory, profileID: id)
    return !FileManager.default.fileExists(atPath: file.path)
      && !FileManager.default.fileExists(atPath: file.appendingPathExtension("joining").path)
  }

  /// Persist the view at folder selection before publishing the binding. If the app quits
  /// before its first exchange, edits made after selection must still win over legacy data.
  static func stageJoin(_ profile: SharedProfile, in directory: URL) throws {
    let checkpoint = file(in: directory, profileID: profile.id)
    let start = checkpoint.appendingPathExtension("joining")
    let files = FileManager.default
    guard needsJoin(profile.id, in: directory) else { return }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    try profile.encode().write(to: start, options: .atomic)
  }

  static func joiningProfile(for checkpoint: URL) throws -> SharedProfile? {
    do {
      return try SharedProfile.decode(Data(contentsOf: checkpoint.appendingPathExtension("joining")))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }

  static func writer(in directory: URL) throws -> UUID {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("writer")
    func read() throws -> UUID {
      let data = try Data(contentsOf: file)
      guard let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else {
        throw SessionStoreError.corruptSnapshot
      }
      return id
    }
    do {
      return try read()
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      let id = UUID()
      let staged = directory.appendingPathComponent(".writer-" + id.uuidString)
      try Data(id.uuidString.utf8).write(to: staged, options: .atomic)
      defer { try? FileManager.default.removeItem(at: staged) }
      do {
        try FileManager.default.linkItem(at: staged, to: file)
        return id
      } catch let error as CocoaError where error.code == .fileWriteFileExists {
        return try read()
      }
    }
  }
}
