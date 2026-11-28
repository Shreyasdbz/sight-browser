// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Suite struct SplitTests {
  @Test func independentPairsFollowSelectionWithoutReorderingTabs() throws {
    var session = BrowserSession()
    #expect(session.activeSplit == nil)
    #expect(!session.canPairSelected(with: UUID()))
    #expect(session.pairSelected(with: UUID()) == false)
    #expect(session.separateSelectedSplit() == false)
    #expect(session.resizeSelectedSplit(to: 0.6) == false)
    let a = session.open()
    let b = session.open()
    let c = session.open()
    let d = session.open()
    let unpaired = session.open()
    let privateA = session.open(isPrivate: true)
    let privateB = session.open(isPrivate: true)
    let order = session.tabs.map(\.id)

    session.select(a)
    #expect(session.splitCandidates.map(\.id) == [b, c, d, unpaired])
    #expect(session.splitCandidates.map(\.id) == order.filter { session.canPairSelected(with: $0) })
    #expect(!session.canPairSelected(with: a))
    #expect(!session.canPairSelected(with: privateA))
    #expect(session.canPairSelected(with: d))
    #expect(session.pairSelected(with: d) == true)
    #expect(session.selectedID == a)
    #expect(session.pairSelected(with: c) == false)
    #expect(session.activeSplit?.fraction == 0.5)
    session.select(d)
    #expect(session.splitCandidates.map(\.id) == [b, c, unpaired])
    #expect(session.activeSplit?.left == a)
    #expect(session.resizeSelectedSplit(to: 8) == true)
    #expect(session.activeSplit?.fraction == 0.8)
    #expect(session.resizeSelectedSplit(to: 1) == false)
    #expect(session.resizeSelectedSplit(to: .nan) == false)
    #expect(session.resizeSelectedSplit(to: .infinity) == false)
    #expect(session.resizeSelectedSplit(to: -1) == true)
    #expect(session.activeSplit?.fraction == 0.2)

    session.select(b)
    #expect(session.splitCandidates.map(\.id) == [c, unpaired])
    #expect(session.pairSelected(with: a) == false)
    #expect(session.pairSelected(with: c) == true)
    session.select(privateA)
    #expect(session.splitCandidates.map(\.id) == [privateB])
    #expect(session.pairSelected(with: unpaired) == false)
    #expect(session.pairSelected(with: privateB) == true)
    #expect(session.selectedSpace.splits.count == 3)
    session.select(unpaired)
    #expect(session.activeSplit == nil)
    #expect(session.separateSelectedSplit() == false)
    session.select(privateB)
    #expect(session.separateSelectedSplit() == true)
    #expect(session.selectedID == privateB)
    #expect(session.selectedSpace.splits.count == 2)
    #expect(session.tabs.map(\.id) == order)

    let newSpace = session.createSpace("Elsewhere")
    let another = try #require(newSpace)
    session.selectSpace(another)
    _ = session.open()
    #expect(!session.canPairSelected(with: unpaired))
  }

  @Test func removingAMemberDissolvesOnlyItsPairAndRetainsPinCloseBehavior() throws {
    var session = BrowserSession()
    let home = URL(string: "https://example.test/home")!
    let a = session.open(url: home)
    session.pinTab(a)
    let b = session.open()
    let c = session.open()
    let d = session.open()
    session.select(a)
    #expect(session.pairSelected(with: d) == true)
    session.select(b)
    #expect(session.pairSelected(with: c) == true)

    session.update(a, url: URL(string: "https://example.test/changed"), title: "Changed")
    session.select(a)
    session.close(a)
    #expect(session.selectedID == d)
    #expect(session.tab(a)?.url == home)
    #expect(session.tab(a)?.pin?.home == home)
    #expect(session.selectedSpace.splits.count == 1)
    #expect(!session.canReopen)

    session.select(b)
    let newSpace = session.createSpace("Other")
    let another = try #require(newSpace)
    session.moveTab(b, toSpace: another)
    #expect(session.selectedID == c)
    #expect(session.activeSplit == nil)
    session.select(a)
    #expect(session.pairSelected(with: d) == true)
    session.select(c)
    session.close(d)
    #expect(session.selectedID == c)
    #expect(session.selectedSpace.splits.isEmpty)
    #expect(session.reopenLast() == d)
    #expect(session.activeSplit == nil)
  }

  @Test func regularPairsRoundTripBySpaceAndPrivatePairsNeverReachExportOrEitherSnapshot()
    async throws
  {
    var session = BrowserSession()
    let firstSpace = session.selectedSpaceID
    let a = session.open()
    let b = session.open()
    #expect(session.pairSelected(with: a) == true)
    #expect(session.resizeSelectedSplit(to: 0.67) == true)
    let privateA = session.open(isPrivate: true)
    let privateB = session.open(isPrivate: true)
    #expect(session.pairSelected(with: privateA) == true)
    #expect(session.resizeSelectedSplit(to: 0.376) == true)
    let newSpace = session.createSpace("Other")
    let other = try #require(newSpace)
    session.selectSpace(other)
    let c = session.open()
    let d = session.open()
    #expect(session.pairSelected(with: c) == true)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    try await store.save(session)
    session.select(a)
    try await store.save(session)
    let exported = try WorkspaceArchive.encode(session)
    for bytes in [
      exported,
      try Data(contentsOf: directory.appendingPathComponent("session.json")),
      try Data(contentsOf: directory.appendingPathComponent("session.previous.json")),
    ] {
      let text = String(decoding: bytes, as: UTF8.self).lowercased()
      #expect(!text.contains(privateA.uuidString.lowercased()))
      #expect(!text.contains(privateB.uuidString.lowercased()))
      #expect(!text.contains("0.376"))
      #expect(text.contains(#""version":3"#))
      let restored = try WorkspaceArchive.decode(bytes)
      #expect(
        restored.spaces.first { $0.id == firstSpace }?.splits == [
          BrowserSplit(left: b, right: a, fraction: 0.67)
        ])
      #expect(restored.spaces.first { $0.id == other }?.splits == [BrowserSplit(left: d, right: c)])
    }
    let decoded = try WorkspaceArchive.decode(exported)
    #expect(try await store.load() == .restored(decoded))

    var privateOnly = BrowserSession()
    let p = privateOnly.open(isPrivate: true)
    _ = privateOnly.open(isPrivate: true)
    #expect(privateOnly.pairSelected(with: p) == true)
    let plain = try WorkspaceArchive.encode(privateOnly)
    #expect(plain == (try WorkspaceArchive.encode(BrowserSession())))
    #expect(String(decoding: plain, as: UTF8.self).contains(#""version":2"#))
    #expect(try WorkspaceArchive.decode(plain).selectedSpace.splits.isEmpty)
  }

  @Test func invalidReferencesAreRejectedAndImportedFractionsAreClamped() throws {
    var session = BrowserSession()
    let a = session.open()
    let b = session.open()
    let c = session.open()
    let newSpace = session.createSpace("Other")
    let other = try #require(newSpace)
    session.selectSpace(other)
    let foreign = session.open()
    session.select(a)
    #expect(session.pairSelected(with: b) == true)
    let original = try WorkspaceArchive.encode(session)

    func pair(_ left: UUID, _ right: UUID, _ fraction: Double = 0.5) -> [String: Any] {
      ["left": left.uuidString, "right": right.uuidString, "fraction": fraction]
    }
    func archive(_ pairs: [[String: Any]]) throws -> Data {
      var envelope = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
      var workspace = try #require(envelope["session"] as? [String: Any])
      var spaces = try #require(workspace["spaces"] as? [[String: Any]])
      spaces[0]["splits"] = pairs
      workspace["spaces"] = spaces
      envelope["session"] = workspace
      return try JSONSerialization.data(withJSONObject: envelope)
    }
    for invalid in [
      [pair(a, a)], [pair(a, foreign)], [pair(UUID(), a)], [pair(a, b), pair(c, b)],
      [pair(a, b), pair(b, a)],
    ] {
      #expect(throws: SessionStoreError.corruptSnapshot) {
        try WorkspaceArchive.decode(archive(invalid))
      }
    }
    #expect(try WorkspaceArchive.decode(archive([pair(a, b, 100)])).activeSplit?.fraction == 0.8)
    #expect(try WorkspaceArchive.decode(archive([pair(a, b, -1)])).activeSplit?.fraction == 0.2)
  }
}
