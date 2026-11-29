// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore

/// Device-local identity of a directory. A replacement at the same path is a different workspace.
struct WorkspaceDirectoryID: Codable, Equatable, Sendable {
  let volume: String
  let inode: UInt64

  init(_ url: URL) throws {
    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .volumeUUIDStringKey])
    guard values.isDirectory == true else { throw CocoaError(.fileReadNoSuchFile) }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let number = attributes[.systemFileNumber] as? NSNumber else {
      throw CocoaError(.fileReadUnknown)
    }
    volume = values.volumeUUIDString ?? String(describing: attributes[.systemNumber] ?? "")
    inode = number.uint64Value
  }
}

/// Resolves a bookmark or the device's iCloud Drive off the UI thread. The binding and all
/// checkpoint generations stay under the local application-support directory.
actor WorkspaceLocation {
  struct CloudDrive {
    let url: URL
    let account: NSObject?

    static func current() -> Self {
      let files = FileManager.default
      return Self(
        url: files.homeDirectoryForCurrentUser
          .appendingPathComponent(
            "Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true),
        account: files.ubiquityIdentityToken as? NSObject)
    }

    func contains(_ folder: URL) -> Bool {
      folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(
        with: url.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
    }
  }

  struct Destination: Sendable {
    let url: URL
    let generation: UUID
    let custom: Bool
    let unavailable: LocationError?
    let folder: SharedProfileFolder
  }

  enum LocationError: Error {
    case differentDirectory, differentAccount, needsDrive, localStorageOverlap, missingFolder
  }

  private struct Binding: Codable {
    let version: Int
    let generation: UUID
    let directory: WorkspaceDirectoryID
    let bookmark: Data
    let path: String
    let custom: Bool
    let account: Data?
  }

  private let local: URL
  private let cloud: @Sendable () -> CloudDrive?
  private var record: URL { local.appendingPathComponent("workspace-location.json") }

  init(local: URL, cloud: @escaping @Sendable () -> CloudDrive? = { CloudDrive.current() }) {
    self.local = local
    self.cloud = cloud
  }

  func resolve(joiningFrom initial: WorkspaceJoin? = nil, index: SharedWorkspaceIndex? = nil) async throws
    -> Destination?
  {
    if let existing = try boundDestination(index: index) { return existing }
    guard let drive = cloud(), drive.account != nil else { return nil }
    if let initial {
      let profiles = try await initial.profiles()
      // The account or selected folder can change while inactive sessions are read.
      if let existing = try boundDestination(index: index) { return existing }
      guard let current = cloud(), let account = current.account, account.isEqual(drive.account) else { return nil }
      return try bindCloud(current, initial: profiles, index: index)
    }
    return try bindCloud(drive, initial: [], index: index)
  }

  private func boundDestination(index: SharedWorkspaceIndex?) throws -> Destination? {
    let binding: Binding
    do {
      binding = try JSONDecoder().decode(Binding.self, from: Data(contentsOf: record))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
    guard binding.version == 1 else { throw CocoaError(.fileReadUnknown) }
    if let index {
      try WorkspaceIndexCheckpoint.stageJoin(index, in: stateDirectory(binding.generation))
    }
    let previousURL = URL(fileURLWithPath: binding.path, isDirectory: true)
    let drive = cloud()
    if let reason = try Self.accountIssue(binding.account, at: previousURL, drive: drive) {
      return try destination(previousURL, binding, unavailable: reason)
    }
    var stale = false
    let url: URL
    do {
      if binding.custom {
        url = try URL(
          resolvingBookmarkData: binding.bookmark, options: [.withoutUI, .withoutMounting],
          relativeTo: nil, bookmarkDataIsStale: &stale)
      } else {
        guard let drive, binding.account != nil else { throw CocoaError(.fileReadCorruptFile) }
        url = drive.url.appendingPathComponent("Sight", isDirectory: true)
      }
      guard try WorkspaceDirectoryID(url) == binding.directory else {
        return try destination(previousURL, binding, unavailable: .differentDirectory)
      }
    } catch {
      return try destination(previousURL, binding, unavailable: .missingFolder)
    }
    // A bookmark can follow a directory moved from local storage into Drive.
    if url.path != previousURL.path,
      let reason = try Self.accountIssue(binding.account, at: url, drive: drive)
    {
      return try destination(url, binding, unavailable: reason)
    }
    let resolved = try destination(url, binding)
    if stale || resolved.url.path != binding.path {
      try save(
        makeBinding(
          url, id: binding.directory, generation: binding.generation,
          account: binding.account, custom: binding.custom))
    }
    return resolved
  }

  func choose(
    _ url: URL, joiningFrom initial: [SharedProfile] = [], index: SharedWorkspaceIndex? = nil
  ) throws -> Destination {
    var account: NSObject?
    if let drive = cloud(), drive.contains(url) {
      guard let identity = drive.account else { throw LocationError.needsDrive }
      account = identity
    }
    return try bind(url, account: account, custom: true, initial: initial, index: index)
  }

  func useCloud(joiningFrom initial: [SharedProfile] = [], index: SharedWorkspaceIndex? = nil)
    throws -> Destination
  {
    guard let drive = cloud() else { throw LocationError.needsDrive }
    return try bindCloud(drive, initial: initial, index: index)
  }

  private func bindCloud(_ drive: CloudDrive, initial: [SharedProfile], index: SharedWorkspaceIndex?)
    throws -> Destination
  {
    guard let account = drive.account else { throw LocationError.needsDrive }
    _ = try WorkspaceDirectoryID(drive.url)
    let url = drive.url.appendingPathComponent("Sight", isDirectory: true)
    // Never manufacture an unavailable Drive or re-create a previously bound workspace.
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    } catch let error as CocoaError where error.code == .fileWriteFileExists {}
    guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
      throw LocationError.differentDirectory
    }
    return try bind(url, account: account, custom: false, initial: initial, index: index)
  }

  private func bind(
    _ input: URL, account: NSObject?, custom: Bool, initial: [SharedProfile],
    index: SharedWorkspaceIndex?
  ) throws
    -> Destination
  {
    let url = input.standardizedFileURL.resolvingSymlinksInPath()
    let id = try WorkspaceDirectoryID(url)
    var generation = UUID()
    if FileManager.default.fileExists(atPath: record.path) {
      let previous = try JSONDecoder().decode(Binding.self, from: Data(contentsOf: record))
      guard previous.version == 1 else { throw CocoaError(.fileReadUnknown) }
      if previous.directory == id, try Self.matches(account, archived: previous.account) {
        generation = previous.generation
      }
    }
    let archive = try account.map { token in
      guard let coding = type(of: token) as? NSSecureCoding.Type, coding.supportsSecureCoding else {
        throw CocoaError(.coderInvalidValue)
      }
      return try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }
    let binding = try makeBinding(
      url, id: id, generation: generation, account: archive, custom: custom)
    let target = try destination(url, binding)
    for profile in initial {
      try DeviceProfileCheckpoint.stageJoin(profile, in: stateDirectory(generation))
    }
    if let index { try WorkspaceIndexCheckpoint.stageJoin(index, in: stateDirectory(generation)) }
    try save(binding)
    return target
  }

  private static func accountIssue(_ archived: Data?, at url: URL, drive: CloudDrive?) throws
    -> LocationError?
  {
    if let archived {
      guard let account = drive?.account else { return .needsDrive }
      return try matches(account, archived: archived) ? nil : .differentAccount
    }
    guard let drive, drive.contains(url) else { return nil }
    // An older manual selection has no evidence of which Drive account it belonged to.
    return drive.account == nil ? .needsDrive : .differentAccount
  }

  private static func matches(_ current: NSObject?, archived: Data?) throws -> Bool {
    guard let current, let archived else { return current == nil && archived == nil }
    let previous = try NSKeyedUnarchiver.unarchivedObject(
      ofClasses: [type(of: current), NSString.self, NSData.self, NSUUID.self, NSNumber.self],
      from: archived)
    return current.isEqual(previous)
  }

  private func destination(_ input: URL, _ binding: Binding, unavailable: LocationError? = nil)
    throws -> Destination
  {
    let url = input.standardizedFileURL.resolvingSymlinksInPath()
    if unavailable == nil, try WorkspaceDirectoryID(url) != binding.directory {
      throw LocationError.differentDirectory
    }
    // Compare actual filesystem identities as macOS volumes may be case-insensitive.
    for (ancestor, descendant) in [(url, local), (local, url)] {
      if let ancestorID = try? WorkspaceDirectoryID(ancestor) {
        var path = descendant.standardizedFileURL.resolvingSymlinksInPath()
        while path.path != "/" {
          if (try? WorkspaceDirectoryID(path)) == ancestorID {
            throw LocationError.localStorageOverlap
          }
          path.deleteLastPathComponent()
        }
      }
    }
    let state = stateDirectory(binding.generation)
    return try Destination(
      url: url, generation: binding.generation, custom: binding.custom, unavailable: unavailable,
      folder: SharedProfileFolder(root: url, stateDirectory: state, verifyDirectory: { [cloud] in
        if let reason = try Self.accountIssue(binding.account, at: url, drive: cloud()) {
          throw reason
        }
        guard try WorkspaceDirectoryID(url) == binding.directory else {
          throw LocationError.differentDirectory
        }
      }))
  }

  private func stateDirectory(_ generation: UUID) -> URL {
    local.appendingPathComponent("WorkspaceSync", isDirectory: true)
      .appendingPathComponent(generation.uuidString, isDirectory: true)
  }

  private func makeBinding(
    _ url: URL, id: WorkspaceDirectoryID, generation: UUID, account: Data?, custom: Bool
  ) throws -> Binding {
    let bookmark = try url.bookmarkData(
      options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    return Binding(
      version: 1, generation: generation, directory: id, bookmark: bookmark, path: url.path,
      custom: custom, account: account)
  }

  private func save(_ binding: Binding) throws {
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    try JSONEncoder().encode(binding).write(to: record, options: .atomic)
  }
}
