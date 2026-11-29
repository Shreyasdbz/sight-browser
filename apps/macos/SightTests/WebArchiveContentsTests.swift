// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest

@testable import Sight

final class WebArchiveContentsTests: XCTestCase {
  func testLegacyTextEncodingAndOnlyPassiveResourcesSurviveParsing() throws {
    func resource(_ name: String, _ mime: String, _ data: Data) -> [String: Any] {
      ["WebResourceURL": "file:///fixture/" + name, "WebResourceMIMEType": mime,
       "WebResourceTextEncodingName": "windows-1252", "WebResourceData": data]
    }
    let title = Data([0x63, 0x61, 0x66, 0xe9])
    let primary = resource("note", "Text/Plain; charset=windows-1252", Data("< ".utf8) + title + Data(" &".utf8))
    let sheet = resource("layout.css", "text/css", title)
    let entries = [sheet, resource("script.js", "text/javascript", Data("unused".utf8)),
                   resource("frame.html", "text/html", Data("unused".utf8))]
    for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
      let data = try PropertyListSerialization.data(
        fromPropertyList: ["WebMainResource": primary, "WebSubresources": entries], format: format, options: 0)
      let archive = try WebArchiveContents(data: data)
      XCTAssertEqual(archive.html, "<pre>&lt; café &amp;</pre>")
      let url = try XCTUnwrap(URL(string: "file:///fixture/layout.css"))
      XCTAssertEqual(Set(archive.resources.keys), [url])
      let css = try XCTUnwrap(archive.resources[url])
      XCTAssertEqual(String(decoding: css.data, as: UTF8.self), "café")
      XCTAssertEqual(css.encoding, "utf-8")
    }
  }

  func testAnImageArchiveKeepsItsMainResource() throws {
    let address = "https://fixture.invalid/images/leaf.png"
    let bytes = Data([1, 2, 3])
    let data = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": [
      "WebResourceURL": address, "WebResourceMIMEType": "image/png", "WebResourceData": bytes,
    ]], format: .binary, options: 0)
    let archive = try WebArchiveContents(data: data)
    XCTAssertEqual(archive.resources[archive.mainURL]?.data, bytes)
    XCTAssertTrue(archive.html.contains(address))
  }

  func testRejectsUnsupportedPrimaryTypeAndExcessiveXMLNesting() throws {
    let unsupported = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": [
      "WebResourceURL": "https://fixture.invalid/package", "WebResourceMIMEType": "application/zip",
      "WebResourceData": Data(),
    ]], format: .binary, options: 0)
    XCTAssertThrowsError(try WebArchiveContents(data: unsupported)) { error in
      XCTAssertEqual(error as? WebArchiveContents.Failure, .unsupportedDocument)
    }
    let nested = "<plist>" + String(repeating: "<array>", count: 65) + String(repeating: "</array>", count: 65) + "</plist>"
    XCTAssertThrowsError(try WebArchiveContents(data: Data(nested.utf8))) { error in
      XCTAssertEqual(error as? WebArchiveContents.Failure, .tooLarge)
    }
  }
}
