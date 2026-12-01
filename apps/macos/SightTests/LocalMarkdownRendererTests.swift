// SPDX-License-Identifier: MPL-2.0
import AppKit
import WebKit
import XCTest

@testable import Sight

@MainActor
final class LocalMarkdownRendererTests: XCTestCase {
  private func render(_ source: String) async throws -> LocalMarkdownDocument {
    let document = LocalMarkdownDocument(
      fileURL: URL(fileURLWithPath: "/fixture/guide.md"), source: source)
    let deadline = ContinuousClock.now + .seconds(12)
    while !document.isReady, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(document.isReady)
    return document
  }

  func testSemanticDocumentKeepsOnlyIntendedElementsAndLinks() async throws {
    let document = try await render(
      """
      # Guide
      ## Lists and tables
      - One
      - Two with **A &amp; B**

      | Site | Sample |
      | --- | --- |
      | [Example](https://example.test/) | `&amp;` |

      <script>window.markdownFixtureExecuted = true</script>

      ![My chart](images/chart.png)
      ![Unchosen](https://example.test/image.png)
      ![Neighbor](../neighbor.png)

      [Section](#lists-and-tables) and [Local](file:///fixture/other.md).
      """)
    let result = try await document.webView.evaluateJavaScript(
      """
      ({title:document.title, items:document.querySelectorAll('li').length,
        table:document.querySelector('td').innerText, code:document.querySelector('code').textContent,
        emphasis:document.querySelector('strong').innerText,
        html:document.body.innerText.includes('<script>'),
        active:!!window.markdownFixtureExecuted || !!document.querySelector('script,img,iframe,form'),
        links:[...document.querySelectorAll('a')].map(a=>a.getAttribute('href'))})
      """)
    let values = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(values["title"] as? String, "guide.md")
    XCTAssertEqual(values["items"] as? Int, 2)
    XCTAssertEqual(values["table"] as? String, "Example")
    XCTAssertEqual(values["emphasis"] as? String, "A & B")
    XCTAssertEqual(values["code"] as? String, "&amp;")
    XCTAssertEqual(values["html"] as? Bool, true)
    XCTAssertEqual(values["active"] as? Bool, false)
    XCTAssertEqual(
      values["links"] as? [String],
      ["https://example.test/", "sight-image://asset/0", "#lists-and-tables"])
    document.moveHeading(forward: true)
    try await Task.sleep(for: .milliseconds(100))
    let heading = try await document.webView.evaluateJavaScript("document.activeElement.id")
    XCTAssertEqual(heading as? String, "guide")
  }

  func testLargeProseDocumentRetainsLateHeadingAndDiagram() async throws {
    let paragraph = String(
      repeating: "The project published a change to the reading view. ", count: 8)
    let source =
      String(repeating: paragraph + "\n\n", count: 2050) + """
        # Release summary

        ```mermaid
        flowchart LR
          Draft --> Published
        ```
        """
    XCTAssertGreaterThan(source.utf8.count, 800 * 1024)
    let document = try await render(source)
    defer { document.close() }
    let rendered = try await document.webView.evaluateJavaScript(
      """
      document.querySelector('h1')?.textContent === 'Release summary' &&
      document.querySelector('figure img')?.naturalWidth > 0
      """)
    print("MARKDOWN-PROBE", try await document.webView.evaluateJavaScript("JSON.stringify([document.querySelector('main')?.dataset.probe,document.querySelectorAll('p').length,document.querySelectorAll('h1').length,document.querySelectorAll('figure').length,document.querySelector('figure img')?.naturalWidth,!!document.querySelector('pre')])"))
    XCTAssertEqual(rendered as? Bool, true)
  }

  func testRelativeMarkdownActivationProvidesOnlyTheCandidateAndFragment() async throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
    var candidates: [URL] = []
    let document = LocalMarkdownDocument(
      fileURL: directory.appendingPathComponent("first.md"),
      source: """
        [Read more](sections/next%20file.markdown#details)
        [Outside](../outside.md) [Absolute](/outside.md) [Encoded parent](%2e%2e/outside.md)
        """, openDocumentLink: { candidates.append($0) })
    defer { document.close() }
    let deadline = ContinuousClock.now + .seconds(5)
    while !document.isReady, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(document.isReady)
    XCTAssertTrue(candidates.isEmpty)
    let links = try await document.webView.evaluateJavaScript(
      "Array.from(document.querySelectorAll('a'), a => a.href)")
    XCTAssertEqual(links as? [String], ["sight-document://file/0"])
    _ = try await document.webView.evaluateJavaScript("document.querySelector('a').click()")
    while candidates.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(
      candidates.first?.path, directory.appendingPathComponent("sections/next file.markdown").path)
    XCTAssertEqual(candidates.first?.fragment, "details")
    XCTAssertEqual(candidates.count, 1)
  }

  func testDiagramsRenderAsOfflineRasterWithSourceFallback() async throws {
    let document = try await render(
      """
      ```mermaid
      flowchart TD
        A[Read] --> B[Finish]
      ```

      ```mermaid
      sequenceDiagram
        Alice->>Bob: Hello
      ```

      ```mermaid
      flowchart ? invalid fixture
      ```

      ```mermaid
      %%{init: {"theme":"forest"}}%%
      flowchart TD
        X --> Y
      ```
      """)
    let status = try await document.webView.evaluateJavaScript(
      """
      Array.from(document.querySelectorAll('figure'), f => {
        const image = f.querySelector('img');
        return [image?.getAttribute('src')?.startsWith('data:image/png;base64,') ?? false,
          image?.alt ?? '', f.querySelector('details').open, f.querySelector('code').textContent];
      })
      """)
    let rows = try XCTUnwrap(status as? [[Any]])
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows.map { $0[0] as? Bool }, [true, true, false, false])
    XCTAssertEqual(rows.map { $0[2] as? Bool }, [false, false, true, true])
    XCTAssertTrue((rows[0][1] as? String)?.contains("Read") == true)
    XCTAssertTrue((rows[1][1] as? String)?.contains("Hello") == true)
    XCTAssertTrue((rows[2][3] as? String)?.contains("invalid fixture") == true)
  }

  func testImageReadsExactlyChosenRegularRasterAndRejectsSymlinkComponents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let assets = root.appendingPathComponent("assets", isDirectory: true)
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    let canonical = LocalMarkdownDocument.documentDirectory(
      root.appendingPathComponent("chosen.md"))
    let path = try XCTUnwrap(
      LocalMarkdownDocument.imageURL("assets/sample.png", directory: canonical))
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: path)
    let approved = try XCTUnwrap(LocalMarkdownDocument.readImage(at: path))
    XCTAssertEqual(NSBitmapImageRep(data: approved)?.pixelsWide, 4)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("alias"), withDestinationURL: assets)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("link.png"), withDestinationURL: path)
    for value in ["alias/sample.png", "link.png"] {
      let link = try XCTUnwrap(LocalMarkdownDocument.imageURL(value, directory: canonical))
      XCTAssertNil(LocalMarkdownDocument.readImage(at: link))
    }
    for value in [
      "../sample.png", "/sample.png", "assets/image.svg", "https://example.test/image.png",
      "a%2Fb.png",
    ] {
      XCTAssertNil(LocalMarkdownDocument.imageURL(value, directory: canonical))
    }
    try Data("Plain text".utf8).write(to: path)
    XCTAssertNil(LocalMarkdownDocument.readImage(at: path))
  }
}
