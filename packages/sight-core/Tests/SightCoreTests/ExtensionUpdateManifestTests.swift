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
      "Content script host: https://three.test/*",
    ])
}
