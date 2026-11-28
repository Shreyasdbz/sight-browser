// SPDX-License-Identifier: MPL-2.0
import Foundation
import ZIPFoundation
import _CryptoExtras

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// A CRX3 package verified against the expected Store ID and its developer key.
public struct VerifiedCRX: Sendable {
  /// Validation failures do not expose package bytes or key material.
  public enum Rejection: Error {
    case malformed, identityMismatch, invalidSignature, unsafeArchive
  }

  /// Maximum accepted download size in bytes.
  public static let maximumPackageSize = 64 * 1024 * 1024

  // SHA-256 of Chromium's production CRX3 Store publisher SPKI (kPublisherKeyHash).
  private static let storePublisherKeyHash: [UInt8] = [
    0x61, 0xf7, 0xf2, 0xa6, 0xbf, 0xcf, 0x74, 0xcd, 0x0b, 0xc1, 0xfe,
    0x24, 0x97, 0xcc, 0x9b, 0x04, 0x25, 0x4c, 0x65, 0x8f, 0x79, 0xf2,
    0x14, 0x53, 0x92, 0x86, 0x7e, 0xa8, 0x36, 0x63, 0x67, 0xcf,
  ]

  private let archive: Data

  /// The full SHA-256 digest of the verified developer public key.
  public let developerKeyHash: Data

  /// Derives a full key pin from an installed manifest key only if it matches the Store ID.
  public static func developerKeyHash(manifestKey: String, extensionID: String) -> Data? {
    guard let key = Data(base64Encoded: manifestKey), !key.isEmpty else { return nil }
    let hash = Data(SHA256.hash(data: key))
    return Self.extensionID(Data(hash.prefix(16))) == extensionID ? hash : nil
  }

  /// Verifies the signed header and ZIP bytes with SHA-256 RSA PKCS#1 v1.5 or P-256 ECDSA.
  /// A legacy RSA developer key also requires a valid signature from the pinned Store publisher.
  public init(data: Data, listing: ChromeWebStoreListing, developerKeyHash: Data? = nil) throws {
    try self.init(
      data: data, listing: listing, publisherKeyHash: Self.storePublisherKeyHash,
      developerKeyHash: developerKeyHash)
  }

  init(
    data: Data, listing: ChromeWebStoreListing, publisherKeyHash: [UInt8],
    developerKeyHash expectedKeyHash: Data? = nil
  ) throws {
    guard (12...Self.maximumPackageSize).contains(data.count),
      data.prefix(8).elementsEqual([67, 114, 50, 52, 3, 0, 0, 0])
    else { throw Rejection.malformed }
    let headerSize = data.dropFirst(8).prefix(4).enumerated().reduce(0) {
      $0 | Int($1.element) << ($1.offset * 8)
    }
    guard (1...1024 * 1024).contains(headerSize), headerSize < data.count - 12
    else { throw Rejection.malformed }
    let header = try Message(data.dropFirst(12).prefix(headerSize))
    let signedHeader = try header.one(10_000)
    let id = try Message(signedHeader).one(1)
    guard id.count == 16, Self.extensionID(id) == listing.id else {
      throw Rejection.identityMismatch
    }
    let proofList =
      header.values(2).map { ($0, Algorithm.rsa) }
      + header.values(3).map { ($0, Algorithm.ecdsa) }
    guard (1...16).contains(proofList.count) else { throw Rejection.malformed }
    let archive = Data(data.dropFirst(12 + headerSize))
    var hash = SHA256()
    hash.update(data: Data("CRX3 SignedData\0".utf8))
    var size = UInt32(signedHeader.count).littleEndian
    withUnsafeBytes(of: &size) { hash.update(bufferPointer: $0) }
    hash.update(data: signedHeader)
    hash.update(data: archive)
    let digest = hash.finalize()
    var verifiedKeyHash: Data?
    var legacyDeveloperProof = false
    var publisherProof = false
    for (bytes, algorithm) in proofList {
      let proof = try Message(bytes)
      let key = try proof.one(1)
      let signature = try proof.one(2)
      let fingerprint = SHA256.hash(data: key)
      let isDeveloper = fingerprint.prefix(16).elementsEqual(id)
      if !algorithm.verify(key: key, signature: signature, digest: digest) {
        guard isDeveloper, algorithm == .rsa,
          Self.verifyLegacyRSA(key: key, signature: signature, digest: digest)
        else { throw Rejection.invalidSignature }
        legacyDeveloperProof = true
      }
      if isDeveloper {
        let hash = Data(fingerprint)
        guard verifiedKeyHash == nil || verifiedKeyHash == hash else {
          throw Rejection.identityMismatch
        }
        verifiedKeyHash = hash
      }
      if algorithm == .ecdsa, fingerprint.elementsEqual(publisherKeyHash) { publisherProof = true }
    }
    guard let verifiedKeyHash, expectedKeyHash == nil || expectedKeyHash == verifiedKeyHash else {
      throw Rejection.identityMismatch
    }
    guard !legacyDeveloperProof || publisherProof else { throw Rejection.invalidSignature }
    self.archive = archive
    developerKeyHash = verifiedKeyHash
  }

  private static func verifyLegacyRSA(key: Data, signature: Data, digest: SHA256.Digest) -> Bool {
    guard let publicKey = try? _RSA.Signing.PublicKey(unsafeDERRepresentation: key),
      (1024..<2048).contains(publicKey.keySizeInBits)
    else { return false }
    return publicKey.isValidSignature(
      .init(rawRepresentation: signature), for: digest, padding: .insecurePKCS1v1_5)
  }

  /// Extracts into a new directory, rejecting links, unsafe paths, duplicate entries and oversized data.
  public func extract(to directory: URL) throws {
    let files = FileManager.default
    guard !files.fileExists(atPath: directory.path) else { throw Rejection.unsafeArchive }
    let zip = try Archive(data: archive, accessMode: .read)
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    do {
      var seen: Set<String> = []
      var expanded: UInt64 = 0
      var hasManifest = false
      for entry in zip {
        let path = try Self.entryPath(entry)
        let folded = path.precomposedStringWithCanonicalMapping.lowercased()
        guard seen.insert(folded).inserted, seen.count <= 10_000,
          entry.uncompressedSize <= 32 * 1024 * 1024
        else { throw Rejection.unsafeArchive }
        expanded += entry.uncompressedSize
        guard expanded <= 128 * 1024 * 1024 else { throw Rejection.unsafeArchive }
        let destination = directory.appendingPathComponent(path)
        if entry.type == .directory {
          try files.createDirectory(at: destination, withIntermediateDirectories: true)
          continue
        }
        try files.createDirectory(
          at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var bytes = Data()
        let checksum = try zip.extract(entry) { chunk in
          guard bytes.count + chunk.count <= Int(entry.uncompressedSize) else {
            throw Rejection.unsafeArchive
          }
          bytes.append(chunk)
        }
        guard checksum == entry.checksum, bytes.count == Int(entry.uncompressedSize) else {
          throw Rejection.unsafeArchive
        }
        try bytes.write(to: destination, options: .withoutOverwriting)
        if path == "manifest.json" { hasManifest = true }
      }
      guard hasManifest else { throw Rejection.unsafeArchive }
    } catch {
      try? files.removeItem(at: directory)
      throw error
    }
  }

  private static func entryPath(_ entry: Entry) throws -> String {
    guard entry.type != .symlink else { throw Rejection.unsafeArchive }
    let path =
      entry.type == .directory && entry.path.hasSuffix("/")
      ? String(entry.path.dropLast()) : entry.path
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard path.utf8.count <= 1024, components.count <= 32, !path.contains("\\"),
      !path.contains(":"),
      !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else { throw Rejection.unsafeArchive }
    return path
  }

  private static func extensionID(_ bytes: Data) -> String {
    let alphabet = Array("abcdefghijklmnop".utf8)
    return String(
      decoding: bytes.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] },
      as: UTF8.self)
  }

  private enum Algorithm {
    case rsa, ecdsa

    func verify(key: Data, signature: Data, digest: SHA256.Digest) -> Bool {
      switch self {
      case .rsa:
        guard let publicKey = try? _RSA.Signing.PublicKey(derRepresentation: key) else {
          return false
        }
        return publicKey.isValidSignature(
          .init(rawRepresentation: signature), for: digest, padding: .insecurePKCS1v1_5)
      case .ecdsa:
        guard let publicKey = try? P256.Signing.PublicKey(derRepresentation: key),
          let proof = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return publicKey.isValidSignature(proof, for: digest)
      }
    }
  }

  private struct Message {
    private var fields: [UInt64: [Data]] = [:]

    init(_ data: Data) throws {
      var input = data[...]
      while !input.isEmpty {
        let tag = try Self.varint(&input)
        let field = tag >> 3
        guard (1...0x1fff_ffff).contains(field) else { throw Rejection.malformed }
        let size: Int
        switch tag & 7 {
        case 0:
          _ = try Self.varint(&input)
          continue
        case 1: size = 8
        case 2:
          let length = try Self.varint(&input)
          guard length <= input.count else { throw Rejection.malformed }
          size = Int(length)
        case 5: size = 4
        default: throw Rejection.malformed
        }
        guard size <= input.count else { throw Rejection.malformed }
        if tag & 7 == 2 { fields[field, default: []].append(Data(input.prefix(size))) }
        input = input.dropFirst(size)
      }
    }

    func values(_ field: UInt64) -> [Data] { fields[field] ?? [] }

    func one(_ field: UInt64) throws -> Data {
      let values = values(field)
      guard values.count == 1, let value = values.first, !value.isEmpty else {
        throw Rejection.malformed
      }
      return value
    }

    private static func varint(_ input: inout Data.SubSequence) throws -> UInt64 {
      var result: UInt64 = 0
      for index in 0..<10 {
        guard let byte = input.popFirst(), index != 9 || byte <= 1 else {
          throw Rejection.malformed
        }
        result |= UInt64(byte & 127) << (index * 7)
        if byte < 128 { return result }
      }
      throw Rejection.malformed
    }
  }
}
