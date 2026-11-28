// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
import ZIPFoundation
import _CryptoExtras

@testable import SightCore

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

@Test(arguments: [false, true])
func verifiedCRXInstallsOnlyUntamperedPackages(rsa: Bool) throws {
  let base = try makeDirectory()
  defer { try? FileManager.default.removeItem(at: base) }
  let zip = try makeZIP(in: base, paths: ["manifest.json", "scripts/main.js", "empty/"])
  let (data, listing) = try makeCRX(zip, rsaKeySize: rsa ? .bits2048 : nil)
  let verified = try VerifiedCRX(data: data, listing: listing)
  #expect(verified.developerKeyHash.count == 32)
  let withPin = try VerifiedCRX(
    data: data, listing: listing, developerKeyHash: verified.developerKeyHash)
  #expect(withPin.developerKeyHash == verified.developerKeyHash)
  var wrongPin = verified.developerKeyHash
  wrongPin[31] ^= 1
  #expect(throws: VerifiedCRX.Rejection.identityMismatch) {
    try VerifiedCRX(data: data, listing: listing, developerKeyHash: wrongPin)
  }
  let target = base.appendingPathComponent("staging")
  try verified.extract(to: target)
  #expect(try Data(contentsOf: target.appendingPathComponent("manifest.json")) == Data("{}".utf8))
  #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("empty").path))
  #expect(throws: VerifiedCRX.Rejection.unsafeArchive) { try verified.extract(to: target) }

  var corrupt = data
  corrupt[corrupt.count - 1] ^= 1
  #expect(throws: VerifiedCRX.Rejection.invalidSignature) {
    try VerifiedCRX(data: corrupt, listing: listing)
  }
  let other = try makeCRX(zip).1
  #expect(throws: VerifiedCRX.Rejection.identityMismatch) {
    try VerifiedCRX(data: data, listing: other)
  }
  let (wrongSigner, wrongSignerListing) = try makeCRX(zip, mismatch: true)
  #expect(throws: VerifiedCRX.Rejection.identityMismatch) {
    try VerifiedCRX(data: wrongSigner, listing: wrongSignerListing)
  }
}

@Test
func manifestKeyBackfillRequiresTheMatchingID() throws {
  let key = P256.Signing.PrivateKey().publicKey.derRepresentation
  let hash = Data(SHA256.hash(data: key))
  let alphabet = Array("abcdefghijklmnop")
  let id = String(hash.prefix(16).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] })
  let encoded = key.base64EncodedString()
  #expect(VerifiedCRX.developerKeyHash(manifestKey: encoded, extensionID: id) == hash)
  #expect(VerifiedCRX.developerKeyHash(manifestKey: encoded, extensionID: "") == nil)
  #expect(VerifiedCRX.developerKeyHash(manifestKey: "", extensionID: id) == nil)
  #expect(VerifiedCRX.developerKeyHash(manifestKey: "!", extensionID: id) == nil)
}

@Test
func verifiedCRXRequiresPinnedPublisherForLegacyDeveloperKeys() throws {
  let base = try makeDirectory()
  defer { try? FileManager.default.removeItem(at: base) }
  let zip = try makeZIP(in: base, paths: ["manifest.json"])
  let publisher = P256.Signing.PrivateKey()
  let pin = Array(SHA256.hash(data: publisher.publicKey.derRepresentation))
  let legacyKeySize = _RSA.Signing.KeySize(bitCount: 1024)
  let (valid, listing) = try makeCRX(zip, rsaKeySize: legacyKeySize, publisher: publisher)
  let verified = try VerifiedCRX(data: valid, listing: listing, publisherKeyHash: pin)
  try verified.extract(to: base.appendingPathComponent("verified"))

  #expect(throws: VerifiedCRX.Rejection.invalidSignature) {
    try VerifiedCRX(data: valid, listing: listing)
  }
  let (legacyOnly, legacyListing) = try makeCRX(zip, rsaKeySize: legacyKeySize)
  #expect(throws: VerifiedCRX.Rejection.invalidSignature) {
    try VerifiedCRX(data: legacyOnly, listing: legacyListing, publisherKeyHash: pin)
  }
  let (tampered, tamperedListing) = try makeCRX(
    zip, rsaKeySize: legacyKeySize, publisher: publisher, corruptPublisherProof: true)
  #expect(throws: VerifiedCRX.Rejection.invalidSignature) {
    try VerifiedCRX(data: tampered, listing: tamperedListing, publisherKeyHash: pin)
  }
}

@Test(arguments: [
  ["../escape", "manifest.json"], ["/root", "manifest.json"],
  ["manifest.json", "MANIFEST.JSON"], ["manifest.json", "link"], ["not-a-manifest"],
])
func verifiedCRXRejectsUnsafeArchives(paths: [String]) throws {
  let base = try makeDirectory()
  defer { try? FileManager.default.removeItem(at: base) }
  let zip = try makeZIP(in: base, paths: paths)
  let (data, listing) = try makeCRX(zip)
  let verified = try VerifiedCRX(data: data, listing: listing)
  let target = base.appendingPathComponent("staging")
  #expect(throws: VerifiedCRX.Rejection.unsafeArchive) { try verified.extract(to: target) }
  #expect(!FileManager.default.fileExists(atPath: target.path))
  #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escape").path))
}

@Test
func verifiedCRXRejectsMalformedEnvelopes() throws {
  let url = try #require(
    URL(
      string:
        "https://chromewebstore.google.com/detail/abcdefghijklmnopabcdefghijklmnop"))
  let listing = try #require(ChromeWebStoreListing(url: url))
  let prefix = Data([67, 114, 50, 52, 3, 0, 0, 0])
  for header in [
    Data(), Data([0]), Data([13]), Data([14]), Data([9, 0]),
    Data([8, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 13, 0, 0, 0, 0]),
    Data([10, 8, 0]), Data(repeating: 255, count: 10),
    field(10_000, field(1, Data([1]))),
  ] {
    #expect(throws: VerifiedCRX.Rejection.self) {
      try VerifiedCRX(data: prefix + le(header.count) + header + Data([0]), listing: listing)
    }
  }
  #expect(throws: VerifiedCRX.Rejection.malformed) {
    try VerifiedCRX(data: Data("Cr24".utf8), listing: listing)
  }
}

private func makeDirectory() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  return dir
}

private func makeZIP(in base: URL, paths: [String]) throws -> Data {
  let url = base.appendingPathComponent("payload.zip")
  do {
    let archive = try Archive(url: url, accessMode: .create)
    for path in paths {
      let type: Entry.EntryType =
        path.hasSuffix("/") ? .directory : path == "link" ? .symlink : .file
      let bytes = Data((type == .file ? "{}" : type == .symlink ? "../escape" : "").utf8)
      try archive.addEntry(
        with: path, type: type, uncompressedSize: Int64(bytes.count),
        compressionMethod: .deflate
      ) { position, count in Data(bytes.dropFirst(Int(position)).prefix(count)) }
    }
  }
  return try Data(contentsOf: url)
}

private func makeCRX(
  _ archive: Data, rsaKeySize: _RSA.Signing.KeySize? = nil, mismatch: Bool = false,
  publisher: P256.Signing.PrivateKey? = nil, corruptPublisherProof: Bool = false
) throws -> (Data, ChromeWebStoreListing) {
  let key: Data
  let sign: (Data) throws -> Data
  if let rsaKeySize {
    let privateKey = try _RSA.Signing.PrivateKey(unsafeKeySize: rsaKeySize)
    key = privateKey.publicKey.derRepresentation
    sign = { try privateKey.signature(for: $0, padding: .insecurePKCS1v1_5).rawRepresentation }
  } else {
    let privateKey = P256.Signing.PrivateKey()
    key = privateKey.publicKey.derRepresentation
    sign = { try privateKey.signature(for: $0).derRepresentation }
  }
  let id = mismatch ? Data(repeating: 1, count: 16) : Data(SHA256.hash(data: key).prefix(16))
  let alphabet = Array("abcdefghijklmnop")
  let idString = String(id.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] })
  let url = try #require(URL(string: "https://chromewebstore.google.com/detail/\(idString)"))
  let listing = try #require(ChromeWebStoreListing(url: url))
  let signedHeader = field(1, id)
  let message = Data("CRX3 SignedData\0".utf8) + le(signedHeader.count) + signedHeader + archive
  let proof = field(1, key) + field(2, try sign(message))
  var header = field(rsaKeySize == nil ? 3 : 2, proof) + field(10_000, signedHeader)
  if let publisher {
    var signature = try publisher.signature(for: message).derRepresentation
    if corruptPublisherProof { signature[signature.count - 1] ^= 1 }
    header += field(3, field(1, publisher.publicKey.derRepresentation) + field(2, signature))
  }
  return (Data([67, 114, 50, 52, 3, 0, 0, 0]) + le(header.count) + header + archive, listing)
}

private func le(_ value: Int) -> Data {
  var word = UInt32(value).littleEndian
  return withUnsafeBytes(of: &word) { Data($0) }
}

private func field(_ number: UInt64, _ bytes: Data) -> Data {
  varint((number << 3) | 2) + varint(UInt64(bytes.count)) + bytes
}

private func varint(_ value: UInt64) -> Data {
  var next = value
  var bytes = Data()
  while next >= 128 {
    bytes.append(UInt8(next & 127) | 128)
    next >>= 7
  }
  bytes.append(UInt8(next))
  return bytes
}
