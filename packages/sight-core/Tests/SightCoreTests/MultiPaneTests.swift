// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Suite struct MultiPaneTests {
  @Test func paneOrderWidthsFocusAndWorkspaceOrderAreIndependent() throws {
    var session = BrowserSession()
    let a = session.open()
    let b = session.open()
    let c = session.open()
    let d = session.open()
    let e = session.open()
    let privateTab = session.open(isPrivate: true)
    let order = session.tabs.map(\.id)
    session.select(a)
    #expect(session.addSplitTab(b, beside: a) == false)
    #expect(session.moveSplitTab(b, to: 1) == false)
    #expect(session.resizeSplitDivider(after: a, to: 0.3) == false)
    #expect(session.pairSelected(with: b) == true)
    #expect(session.addSplitTab(privateTab, beside: a) == false)
    #expect(session.addSplitTab(c, beside: e) == false)
    #expect(session.addSplitTab(c, beside: b, before: true) == true)
    #expect(session.activeSplit?.tabs == [a, c, b])
    #expect(session.splitCandidates.map(\.id) == [d, e])
    #expect(session.resizeSelectedSplit(to: 0.7) == false)
    #expect(session.addSplitTab(d, beside: c) == true)
    #expect(session.activeSplit?.tabs == [a, c, d, b])
    #expect(session.activeSplit?.sizes == [0.25, 0.25, 0.25, 0.25])
    #expect(session.splitCandidates.isEmpty)
    #expect(session.addSplitTab(e, beside: a) == false)
    #expect(session.resizeSplitDivider(after: c, to: 42) == true)
    #expect(session.resizeSplitDivider(after: c, to: 0.4) == false)
    #expect(session.resizeSplitDivider(after: c, to: .nan) == false)
    #expect(session.resizeSplitDivider(after: b, to: 0.3) == false)
    #expect(session.resizeSplitDivider(after: e, to: 0.3) == false)
    let widths = try #require(session.activeSplit?.sizes)
    #expect(widths[0] == 0.25 && widths[3] == 0.25)
    #expect(widths[1] == 0.4 && abs(widths[2] - 0.1) < 1e-15)
    #expect(session.moveSplitTab(c, to: 3) == true)
    #expect(session.activeSplit?.tabs == [a, d, b, c])
    #expect(session.activeSplit?.sizes == [widths[0], widths[2], widths[3], widths[1]])
    #expect(session.moveSplitTab(c, to: 4) == false)
    #expect(session.moveSplitTab(e, to: 0) == false)
    #expect(session.moveSplitTab(a, to: 0) == false)
    #expect(session.removeSplitTab(e) == false)
    session.select(d)
    #expect(session.removeSplitTab(d) == true)
    #expect(session.selectedID == b)
    #expect(session.activeSplit?.tabs == [a, b, c])
    #expect(session.tab(d)?.id == d)
    let afterRemoval = try #require(session.activeSplit?.sizes)
    #expect(abs(afterRemoval[2] / afterRemoval[0] - 0.4 / 0.25) < 1e-12)
    let other = session.createSpace("Other")!
    session.moveTab(a, toSpace: other)
    #expect(session.selectedID == b)
    #expect(session.activeSplit?.tabs == [b, c])
    session.select(c)
    session.close(c)
    #expect(session.selectedID == b && session.activeSplit == nil)
    #expect(session.reopenLast() == c && session.activeSplit == nil)
    session.moveTab(a, toSpace: session.selectedSpaceID)
    #expect(Set(session.tabs.map(\.id)) == Set(order))
  }

  @Test func literalV3PairSurvivesWithoutAnyFormatChange() throws {
    let archive = """
      {"session":{"closed":[],"selectedSpaceID":"00000000-0000-0000-0000-000000000001","spaces":[{"groups":[],"id":"00000000-0000-0000-0000-000000000001","name":"Personal","selectedID":"00000000-0000-0000-0000-000000000003","splits":[{"fraction":0.63,"left":"00000000-0000-0000-0000-000000000003","right":"00000000-0000-0000-0000-000000000002"}],"tabs":[{"metadata":{"id":"00000000-0000-0000-0000-000000000002"}},{"metadata":{"id":"00000000-0000-0000-0000-000000000003"}}]}]},"version":3}
      """
    let bytes = Data(archive.utf8)
    let session = try WorkspaceArchive.decode(bytes)
    #expect(session.activeSplit?.sizes == [0.63, 0.37])
    #expect(session.activeSplit?.tabs == session.tabs.map(\.id).reversed())
    #expect(try WorkspaceArchive.encode(session) == bytes)
  }

  @Test func privateGroupsNeverPromoteArchiveVersionOrReachBackups() async throws {
    var session = BrowserSession()
    let a = session.open()
    let b = session.open()
    let c = session.open()
    let d = session.open()
    let firstPrivate = session.open(isPrivate: true)
    let secondPrivate = session.open(isPrivate: true)
    let thirdPrivate = session.open(isPrivate: true)
    let fourthPrivate = session.open(isPrivate: true)
    #expect(session.pairSelected(with: firstPrivate) == true)
    #expect(session.addSplitTab(secondPrivate, beside: firstPrivate) == true)
    #expect(session.addSplitTab(thirdPrivate, beside: secondPrivate) == true)
    #expect(session.resizeSplitDivider(after: secondPrivate, to: 0.319572) == true)
    let plain = try WorkspaceArchive.encode(session)
    #expect(String(decoding: plain, as: UTF8.self).contains(#""version":2"#))
    session.select(b)
    #expect(session.pairSelected(with: a) == true)
    let pairOnly = try WorkspaceArchive.encode(session)
    #expect(String(decoding: pairOnly, as: UTF8.self).contains(#""version":3"#))
    #expect(session.addSplitTab(c, beside: b, before: true) == true)
    #expect(session.addSplitTab(d, beside: a) == true)
    #expect(session.resizeSplitDivider(after: b, to: 0.362) == true)
    #expect(session.moveSplitTab(b, to: 3) == true)
    let regularSplit = session.activeSplit
    let secondSpace = session.createSpace("Other")!
    session.selectSpace(secondSpace)
    let e = session.open()
    let f = session.open()
    #expect(session.pairSelected(with: e) == true)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SessionStore(directory: directory)
    try await store.save(session)
    session.select(b)
    try await store.save(session)
    for bytes in [
      try WorkspaceArchive.encode(session),
      try Data(contentsOf: directory.appendingPathComponent("session.json")),
      try Data(contentsOf: directory.appendingPathComponent("session.previous.json")),
    ] {
      let text = String(decoding: bytes, as: UTF8.self)
      #expect(text.contains(#""version":4"#))
      #expect(!text.contains("0.319572"))
      for id in [firstPrivate, secondPrivate, thirdPrivate, fourthPrivate] {
        #expect(!text.localizedCaseInsensitiveContains(id.uuidString))
      }
      let restored = try WorkspaceArchive.decode(bytes)
      #expect(restored.spaces[0].splits == [regularSplit])
      #expect(restored.spaces[1].splits.first?.tabs == [f, e])
      #expect(try WorkspaceArchive.encode(restored) == bytes)
    }
  }

  @Test func groupArchiveRejectsAmbiguityAndNormalizesExtremeFiniteWeights() throws {
    var session = BrowserSession()
    let a = session.open()
    let b = session.open()
    let c = session.open()
    let other = session.createSpace("Other")!
    session.selectSpace(other)
    let foreign = session.open()
    session.select(a)
    #expect(session.pairSelected(with: b) == true)
    #expect(session.addSplitTab(c, beside: b) == true)
    let original = try WorkspaceArchive.encode(session)
    let ids = [a, b, c].map(\.uuidString)
    let valid: [String: Any] = ["tabs": ids, "sizes": [0.2, 0.5, 0.3]]
    func decode(_ splits: [[String: Any]], version: Int = 4) throws -> BrowserSession {
      var envelope = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
      var workspace = try #require(envelope["session"] as? [String: Any])
      var spaces = try #require(workspace["spaces"] as? [[String: Any]])
      spaces[0]["splits"] = splits
      workspace["spaces"] = spaces
      envelope["session"] = workspace
      envelope["version"] = version
      return try WorkspaceArchive.decode(JSONSerialization.data(withJSONObject: envelope))
    }
    for records: [[String: Any]] in [
      [valid, valid], [["tabs": [ids[0], ids[1], ids[0]], "sizes": [1, 1, 1]]],
      [["tabs": [ids[0], ids[1], foreign.uuidString], "sizes": [1, 1, 1]]],
      [["tabs": ids, "sizes": [0.5, 0.5]]], [["tabs": ids, "sizes": ["NaN", 1, 1]]],
      [["tabs": [ids[0]], "sizes": [1]]],
      [["tabs": ids + ids, "sizes": Array(repeating: 1, count: 6)]],
      [["tabs": ids, "sizes": [1, 1, 1], "left": ids[0]]],
    ] {
      #expect(throws: SessionStoreError.corruptSnapshot) { try decode(records) }
    }
    for oldVersion in [2, 3] {
      #expect(throws: SessionStoreError.corruptSnapshot) {
        try decode([valid], version: oldVersion)
      }
    }
    for weights in [
      [Double.greatestFiniteMagnitude, 1, Double.greatestFiniteMagnitude], [-3, -2, 0],
    ] {
      let split = try #require(decode([["tabs": ids, "sizes": weights]]).activeSplit)
      #expect(abs(split.sizes.reduce(0, +) - 1) < 1e-12)
      #expect(split.sizes.allSatisfy { $0 >= 0.1 })
    }
    var narrow = try decode([["tabs": ids, "sizes": [0.1, 0.8, 0.1]]])
    #expect(narrow.removeSplitTab(c) == true)
    #expect(narrow.activeSplit?.sizes == [0.2, 0.8])
    #expect(narrow.moveSplitTab(a, to: 1) == true)
    #expect(try WorkspaceArchive.decode(WorkspaceArchive.encode(narrow)) == narrow)
    #expect(narrow.separateSelectedSplit() == true)
    #expect(narrow.selectedSpace.splits.isEmpty)
  }
}
