// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import XCTest

@testable import Sight

final class DownloadPublicationTests: XCTestCase {
  func testPublicationPreservesBytesAndOmitsOriginMetadata() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appendingPathComponent("notes.txt")
    let payload = DownloadPayload(in: directory)
    let bytes = Data(repeating: 0x36, count: (1 << 20) + 17)
    try bytes.write(to: payload.url)
    let origin = Data("https://fixture.invalid/private".utf8)
    let whereFrom = "com.apple.metadata:kMDItemWhereFroms"
    XCTAssertEqual(origin.withUnsafeBytes {
      setxattr(payload.url.path, whereFrom, $0.baseAddress, $0.count, 0, 0)
    }, 0)

    let prepared = try DownloadPublication(destination: destination)
    try prepared.prepare(from: payload)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    try prepared.publish()
    XCTAssertEqual(try Data(contentsOf: destination), bytes)
    XCTAssertGreaterThan(getxattr(destination.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    XCTAssertEqual(getxattr(destination.path, whereFrom, nil, 0, 0, 0), -1)
    XCTAssertEqual(errno, ENOATTR)
  }

  func testMissingDestinationDirectoryDoesNotPublish() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appendingPathComponent("gone/file.txt")
    let payload = DownloadPayload(in: directory)
    try Data("fixture".utf8).write(to: payload.url)
    XCTAssertThrowsError(try {
      let prepared = try DownloadPublication(destination: destination)
      try prepared.prepare(from: payload)
      try prepared.publish()
    }())
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
  }

  func testFileOrSymlinkCreatedAfterApprovalWinsPublicationRace() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let payload = DownloadPayload(in: directory)
    try Data("attachment".utf8).write(to: payload.url)

    let occupied = directory.appendingPathComponent("existing.txt")
    let first = try DownloadPublication(destination: occupied)
    try first.prepare(from: payload)
    let original = Data("keep me".utf8)
    try original.write(to: occupied)
    XCTAssertThrowsError(try first.publish())
    XCTAssertEqual(try Data(contentsOf: occupied), original)

    let link = directory.appendingPathComponent("link.txt")
    let second = try DownloadPublication(destination: link)
    try second.prepare(from: payload)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "absent")
    XCTAssertThrowsError(try second.publish())
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "absent")
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("absent").path))
  }
}
