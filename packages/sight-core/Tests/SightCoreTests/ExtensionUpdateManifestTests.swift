// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import SightCore

@Test
func storeVersionsUseNumericOrdering() {
  #expect(ExtensionUpdateManifest.compare("1.10", to: "1.2") == .orderedDescending)
  #expect(ExtensionUpdateManifest.compare("1.2", to: "1.10") == .orderedAscending)
  #expect(ExtensionUpdateManifest.compare("1.2.0.0", to: "1.2") == .orderedSame)
  #expect(ExtensionUpdateManifest.compare("65535", to: "65534.65535") == .orderedDescending)
}

@Test(arguments: ["", "0", "01", "1..2", "1.2.3.4.5", "65536", "+1", "1.2-beta"])
func invalidStoreVersionsDoNotCompare(version: String) {
  #expect(ExtensionUpdateManifest.compare(version, to: "1") == nil)
  #expect(ExtensionUpdateManifest.compare("1", to: version) == nil)
}

@Test
func manifestExpansionIncludesOptionalToRequiredAndNewHostDeclarations() throws {
  let installed = try JSONDecoder().decode(
    ExtensionUpdateManifest.self,
    from: Data(
      """
      {"version":"1","optional_permissions":["tabs"],"host_permissions":["https://one.test/*"]}
      """.utf8))
  let updated = try JSONDecoder().decode(
    ExtensionUpdateManifest.self,
    from: Data(
      """
      {"version":"2","key":"abc","permissions":["tabs"],"optional_permissions":["storage"],
       "host_permissions":["https://*.one.test/*"],"optional_host_permissions":["https://two.test/*"],
       "content_scripts":[{"matches":["https://three.test/*"]}]}
      """.utf8))

  #expect(updated.version == "2")
  #expect(updated.key == "abc")
  #expect(installed.additions(over: installed).isEmpty)
  #expect(
    updated.additions(over: installed) == [
      "Required capability: tabs",
      "Optional capability: storage",
      "Required host: https://*.one.test/*",
      "Optional host: https://two.test/*",
      "Content script scope: https://three.test/*",
    ])
}

@Test
func contentScriptReviewTracksFiltersFramesAndWhichScriptRuns() throws {
  func manifest(_ scripts: [[String: Any]]) throws -> ExtensionUpdateManifest {
    let data = try JSONSerialization.data(withJSONObject: [
      "version": "1.0", "content_scripts": scripts,
    ])
    return try JSONDecoder().decode(ExtensionUpdateManifest.self, from: data)
  }
  let site = "https://example.test/*"
  let basic: [String: Any] = ["matches": [site], "js": ["fill.js"]]
  let filtered = basic.merging([
    "exclude_matches": ["https://example.test/work/*"], "include_globs": ["*login*"],
    "exclude_globs": ["*logout*"],
  ]) { _, new in new }
  let frames = basic.merging([
    "all_frames": true, "match_about_blank": true, "match_origin_as_fallback": true,
    "world": "MAIN", "css": ["style.css"],
  ]) { _, new in new }
  let other: [String: Any] = ["matches": [site], "js": ["theme.js"]]
  let installed = try manifest([filtered, other])
  #expect(
    try manifest([other, basic]).additions(over: installed) == [
      "Content script scope: \(site)\n  Scripts: fill.js"
    ])
  for field in ["exclude_matches", "include_globs", "exclude_globs"] {
    var expanded = filtered
    expanded.removeValue(forKey: field)
    #expect(try !manifest([expanded, other]).additions(over: installed).isEmpty)
  }
  let withFrames = try manifest([frames]).additions(over: manifest([basic]))
  #expect(
    withFrames == [
      "Content script scope: \(site)\n  Scripts: fill.js\n  Styles: style.css\n  Includes subframes\n  Includes related blank frames\n  Includes frames with a matching origin\n  Execution world: MAIN"
    ])
  let reordered = try manifest([other, filtered.merging(["all_frames": false]) { _, new in new }])
  #expect(reordered.additions(over: installed).isEmpty)
}
