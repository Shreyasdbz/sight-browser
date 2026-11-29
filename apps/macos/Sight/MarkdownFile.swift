// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation

/// Only a native open event or file picker supplies the URL. No document path enters the workspace archive.
enum MarkdownFile {
  static func accepts(_ url: URL) -> Bool {
    url.isFileURL && !url.hasDirectoryPath && !url.path.utf8.contains(0)
      && ["md", "markdown"].contains(url.pathExtension.lowercased())
      && (url.host == nil || url.host == "" || url.host?.lowercased() == "localhost")
      && url.user == nil && url.password == nil && url.port == nil && url.query == nil
      && url.fragment == nil
  }

  enum ReadError: Error { case unavailable, invalidText, tooLarge }

  /// Reads a bounded UTF-8 regular file from the opened descriptor, tolerating an optional BOM.
  static func read(_ url: URL, referencedByDocument: Bool = false) throws -> String {
    guard accepts(url) else { throw ReadError.unavailable }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let file: FileHandle
    if referencedByDocument {
      guard let opened = openWithoutFollowingLinks(url) else { throw ReadError.unavailable }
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
    let limit = 4 * 1024 * 1024
    guard info.st_size <= limit else { throw ReadError.tooLarge }
    var bytes = Data()
    while let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - bytes.count)),
      !chunk.isEmpty
    {
      try Task.checkCancellation()
      bytes.append(chunk)
      if bytes.count > limit { throw ReadError.tooLarge }
    }
    if bytes.starts(with: [0xef, 0xbb, 0xbf]) { bytes.removeFirst(3) }
    guard !bytes.contains(0), let source = String(data: bytes, encoding: .utf8) else {
      throw ReadError.invalidText
    }
    return source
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
