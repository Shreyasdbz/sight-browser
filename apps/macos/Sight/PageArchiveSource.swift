// SPDX-License-Identifier: MPL-2.0
import CoreServices
import Darwin
import Foundation
import WebKit

/// A Save panel belongs to the document active when it opened, even if the selected tab changes.
@MainActor
struct PageArchiveSource {
  enum Failure: LocalizedError {
    case pageChanged, couldNotSave

    var errorDescription: String? {
      switch self {
      case .pageChanged: "The original page changed or closed. Open Save Page As again for the page you want."
      case .couldNotSave: "Sight couldn’t save the web archive. Try another destination."
      }
    }
  }

  let suggestedFilename: String
  let currentView: () -> WKWebView?

  func save(to destination: URL) async throws {
    guard let view = currentView() else { throw Failure.pageChanged }
    let bytes: Data = try await withCheckedThrowingContinuation { reply in
      view.createWebArchiveData { reply.resume(with: $0) }
    }
    guard currentView() === view else { throw Failure.pageChanged }
    guard !bytes.isEmpty, destination.isFileURL, destination.pathExtension.lowercased() == "webarchive"
    else { throw Failure.couldNotSave }
    try await Task.detached(priority: .userInitiated) {
      try Self.publish(bytes, at: destination)
    }.value
  }

  /// Stage on the destination volume so an incomplete or unmarked archive never replaces the old file.
  private nonisolated static func publish(_ bytes: Data, at destination: URL) throws {
    let scoped = destination.startAccessingSecurityScopedResource()
    defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
    let files = FileManager.default
    let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: destination, create: true)
    defer { try? files.removeItem(at: directory) }
    var staged = directory.appendingPathComponent("Page.webarchive")
    try bytes.write(to: staged, options: .withoutOverwriting)
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
    var provenance = URLResourceValues()
    provenance.quarantineProperties = [
      kLSQuarantineAgentNameKey as String: "Sight",
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
    ]
    try staged.setResourceValues(provenance)
    let result = staged.withUnsafeFileSystemRepresentation { source in
      destination.withUnsafeFileSystemRepresentation { target in
        guard let source, let target else { return Int32(-1) }
        return Darwin.rename(source, target)
      }
    }
    guard result == 0 else { throw Failure.couldNotSave }
  }
}
