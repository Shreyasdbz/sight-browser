// SPDX-License-Identifier: MPL-2.0
import CoreServices
import Darwin
import Foundation

/// CEF writes to a unique file in the user's temporary directory. Its parent must survive cancellation.
final class DownloadPayload: Sendable {
  let url: URL
  init(in directory: URL) {
    url = directory.appendingPathComponent("sight-download-" + UUID().uuidString)
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}

/// A completed file, quarantined on the destination volume and ready for exclusive publication.
final class DownloadPublication: Sendable {
  private let directory: URL
  private let destination: URL
  private let scoped: Bool
  private var staged: URL { directory.appendingPathComponent("payload") }

  init(destination: URL) throws {
    self.destination = destination
    scoped = destination.startAccessingSecurityScopedResource()
    do {
      directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: destination, create: true)
    } catch {
      if scoped { destination.stopAccessingSecurityScopedResource() }
      throw error
    }
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
    if scoped { destination.stopAccessingSecurityScopedResource() }
  }

  /// Copy bytes only. Chromium's file may carry source and referrer metadata.
  /// Bound memory and observe cancellation when saving large files to another volume.
  func prepare(from payload: DownloadPayload) throws {
    let source = try FileHandle(forReadingFrom: payload.url)
    defer { try? source.close() }
    let fd = open(staged.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    while true {
      try Task.checkCancellation()
      guard let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
      try output.write(contentsOf: chunk)
    }
    try output.close()
    var file = staged
    var values = URLResourceValues()
    values.quarantineProperties = [
      kLSQuarantineAgentNameKey as String: "Sight",
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
    ]
    try file.setResourceValues(values)
    // Some external filesystems cannot retain quarantine metadata.
    guard getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) > 0 else {
      throw CocoaError(.fileWriteUnknown)
    }
  }

  /// Publish only after the owner has rechecked cancellation. A new file or symlink wins the race.
  func publish() throws {
    guard renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
