// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import WebKit

/// The browser retains this view only while its session-only document tab is open.
@MainActor
protocol LocalDocument: AnyObject {
  var name: String { get }
  var webView: WKWebView { get }
  var isReady: Bool { get }
  func close()
}

/// Only the native file picker, a system open event or an approved Markdown reference supplies the URL.
struct LocalDocumentFile: Sendable {
  enum Kind: Sendable { case markdown, webArchive }
  enum Contents: Sendable { case markdown(String), webArchive(WebArchiveContents) }
  enum ReadError: Error { case unavailable, invalidText, tooLarge }

  let url: URL
  let kind: Kind

  init?(_ url: URL) {
    guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0),
      url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
    else { return nil }
    switch url.pathExtension.lowercased() {
    case "md", "markdown": kind = .markdown
    case "webarchive": kind = .webArchive
    default: return nil
    }
    self.url = url
  }

  /// Bounds the actual descriptor read, including when a file grows after fstat.
  func read(referencedByDocument: Bool = false) throws -> Contents {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let file: FileHandle
    if referencedByDocument {
      guard let opened = Self.openWithoutFollowingLinks(url) else { throw ReadError.unavailable }
      file = opened
    } else {
      let fd = url.withUnsafeFileSystemRepresentation { path in
        path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
      }
      guard fd >= 0 else { throw ReadError.unavailable }
      file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    defer { try? file.close() }
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw ReadError.unavailable
    }
    let limit = kind == .markdown ? 4 * 1024 * 1024 : WebArchiveContents.maximumBytes
    guard info.st_size <= limit else { throw ReadError.tooLarge }
    var bytes = Data()
    while let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - bytes.count)),
      !chunk.isEmpty
    {
      try Task.checkCancellation()
      bytes.append(chunk)
      if bytes.count > limit { throw ReadError.tooLarge }
    }
    if kind == .webArchive { return .webArchive(try WebArchiveContents(data: bytes)) }
    if bytes.starts(with: [0xef, 0xbb, 0xbf]) { bytes.removeFirst(3) }
    guard !bytes.contains(0), let source = String(data: bytes, encoding: .utf8) else {
      throw ReadError.invalidText
    }
    return .markdown(source)
  }

  /// Opens the approved path component by component so a symlink in an untrusted directory
  /// cannot redirect a referenced image or document outside the displayed path.
  static func openWithoutFollowingLinks(_ url: URL) -> FileHandle? {
    let parts = url.pathComponents
    guard url.isFileURL, parts.first == "/", parts.count > 1 else { return nil }
    var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    for index in 1..<parts.count {
      let name = parts[index]
      guard name != ".", name != ".." else {
        close(fd)
        return nil
      }
      let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
      let next = openat(fd, name, index == parts.count - 1 ? flags : flags | O_DIRECTORY)
      close(fd)
      guard next >= 0 else { return nil }
      fd = next
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }
}
