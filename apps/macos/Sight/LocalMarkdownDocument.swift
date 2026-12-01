// SPDX-License-Identifier: MPL-2.0
import AppKit
import Darwin
import ImageIO
import SightCore
import UniformTypeIdentifiers
import WebKit

/// A local document has its own nonpersistent renderer and no network or filesystem base URL.
/// Only trusted, bundled code runs, in an isolated content world. Mermaid uses a separate view
/// and returns a raster image; its generated DOM is never installed in the reading view.
@MainActor
final class LocalMarkdownDocument: NSObject, LocalDocument, WKNavigationDelegate {
  let name: String
  let webView: WKWebView
  private(set) var isReady = false

  private let directory: URL
  private let source: String
  private let openLink: (URL) -> Void
  private let openDocumentLink: (URL) -> Void
  private var documents: [[String]] = []
  private var pendingFragment: String?
  private var textReady = false
  private var showingSource = false
  private var scratchTimeout: Task<Void, Never>?
  private let approveImage: (URL) async -> Bool
  private var images: [String] = []
  private var diagrams: [String] = []
  private var scratch: WKWebView?
  private var isClosed = false
  private var pendingImages = Set<Int>()
  private var scripts: [UUID: ScriptReply] = [:]
  private var imageBytes = 0
  private var renderTask: Task<Void, Never>?
  private static let realm = WKContentWorld.world(name: "SightLocalMarkdown")
  private static let runtime = resource("LocalMarkdown")
  private static let marked = resource("marked.umd", directory: "ThirdParty/Marked")
  private static let mermaid = resource("mermaid.tiny", directory: "ThirdParty/Mermaid")

  init(
    fileURL: URL, source: String, openLink: @escaping (URL) -> Void = { _ in },
    approveImage: @escaping (URL) async -> Bool = { _ in false },
    openDocumentLink: @escaping (URL) -> Void = { _ in }
  ) {
    name = fileURL.lastPathComponent
    directory = Self.documentDirectory(fileURL)
    self.source = source
    self.openLink = openLink
    self.openDocumentLink = openDocumentLink
    self.approveImage = approveImage
    webView = Self.makeView()
    super.init()
    webView.navigationDelegate = self
    webView.loadHTMLString(Self.shell(title: name), baseURL: nil)
  }

  /// Invalidate approvals and pending WebKit calls when this tab or its profile closes.
  func close() {
    isClosed = true
    scratchTimeout?.cancel()
    scratchTimeout = nil
    renderTask?.cancel()
    renderTask = nil
    webView.navigationDelegate = nil
    webView.stopLoading()
    scratch?.navigationDelegate = nil
    scratch?.stopLoading()
    scratch = nil
    for request in scripts.values { request.finish(.failure(CancellationError())) }
  }

  /// Foundation may abbreviate /private/var back to the /var symlink even after resolving it.
  /// Resolve the selected document's parent once so approved children can use strict no-follow reads.
  nonisolated static func documentDirectory(_ file: URL) -> URL {
    let directory = file.deletingLastPathComponent()
    return directory.withUnsafeFileSystemRepresentation { path in
      guard let path, let resolved = realpath(path, nil) else { return directory }
      defer { free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
  }

  private static func makeView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.defaultWebpagePreferences.allowsContentJavaScript = false
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    return WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 680), configuration: config)
  }

  private static func resource(_ name: String, directory: String? = nil) -> String? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: directory)
    else { return nil }
    return try? String(contentsOf: url, encoding: .utf8)
  }

  func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
    guard !isClosed else { return }
    if view === scratch {
      renderTask = Task { [weak self] in await self?.drawDiagrams(in: view) }
    } else if view === webView, !isReady {
      renderTask = Task { [weak self] in await self?.renderText() }
    }
  }

  func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
    if view === scratch {
      finishScratch(view)
    } else if view === webView {
      showSource()
    }
  }

  func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    guard !isClosed, let url = action.request.url else { return .cancel }
    if action.navigationType == .other, action.targetFrame?.isMainFrame == true,
      url.absoluteString == "about:blank"
    {
      return .allow
    }
    guard view === webView, action.navigationType == .linkActivated,
      action.sourceFrame.isMainFrame, action.targetFrame?.isMainFrame == true
    else { return .cancel }
    if url.scheme == "about", url.path == "blank", let fragment = url.fragment {
      scrollToFragment(fragment.removingPercentEncoding ?? fragment)
    } else if url.scheme == "sight-document", url.host == "file",
      let index = Int(url.lastPathComponent), documents.indices.contains(index),
      documents[index].count == 2,
      let candidate = Self.relativeURL(
        documents[index][0], directory: directory, extensions: ["md", "markdown"]),
      var address = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
    {
      let fragment = documents[index][1]
      address.fragment = fragment.isEmpty ? nil : fragment
      if let url = address.url { openDocumentLink(url) }
    } else if url.scheme == "sight-image", url.host == "asset",
      let index = Int(url.lastPathComponent), images.indices.contains(index)
    {
      Task { [weak self] in await self?.loadImage(index) }
    } else if AddressIntent.allowsNavigation(to: url), url.user == nil, url.password == nil {
      openLink(url)
    }
    return .cancel
  }

  /// Reveal an in-document target, including one provided while a newly opened document is loading.
  func scrollToFragment(_ fragment: String) {
    guard !isClosed else { return }
    guard textReady else {
      pendingFragment = fragment
      return
    }
    Task {
      _ = try? await call(
        webView, "const h=document.getElementById(id); h?.focus(); h?.scrollIntoView()",
        ["id": fragment])
    }
  }

  /// Focus and reveal an adjacent semantic heading for keyboard and VoiceOver users.
  func moveHeading(forward: Bool) {
    Task { _ = try? await call(webView, "sightMarkdown.heading(forward)", ["forward": forward]) }
  }

  private final class ScriptReply {
    var continuation: CheckedContinuation<Any?, Error>?
    var timer: Task<Void, Never>?

    func finish(_ result: Result<Any?, Error>) {
      timer?.cancel()
      timer = nil
      continuation?.resume(with: result)
      continuation = nil
    }
  }

  /// Do not let a stalled web process retain the document or keep later sections unavailable.
  private func bounded(_ perform: (@escaping (Result<Any?, Error>) -> Void) -> Void) async throws
    -> Any?
  {
    guard !isClosed, !Task.isCancelled else { throw CancellationError() }
    let id = UUID()
    let reply = ScriptReply()
    scripts[id] = reply
    defer { scripts[id] = nil }
    return try await withCheckedThrowingContinuation { continuation in
      reply.continuation = continuation
      reply.timer = Task { @MainActor [weak reply] in
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        reply?.finish(.failure(URLError(.timedOut)))
      }
      perform { [weak reply] result in reply?.finish(result) }
    }
  }

  private func call(_ view: WKWebView, _ script: String, _ arguments: [String: Any] = [:])
    async throws -> Any?
  {
    try await bounded { complete in
      view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: Self.realm) {
        complete($0.map { $0 as Any? })
      }
    }
  }

  private func install(_ source: String?, in view: WKWebView) async throws {
    guard let source else { throw CocoaError(.fileNoSuchFile) }
    _ = try await bounded { complete in
      view.evaluateJavaScript(source + "\n;void 0", in: nil, in: Self.realm) {
        complete($0.map { $0 as Any? })
      }
    }
  }

  private func renderText() async {
    do {
      // Apply the same cap as the file reader, including to in-memory callers.
      guard source.utf8.count <= 4 * 1024 * 1024 else {
        showSource()
        return
      }
      try await install(Self.marked, in: webView)
      try await install(Self.runtime, in: webView)
      guard
        let result = try await call(
          webView, "return sightMarkdown.render(source)", ["source": source]) as? [String: Any],
        let paths = result["images"] as? [String], let diagrams = result["diagrams"] as? [String]
      else {
        showSource()
        return
      }
      images = paths
      documents = result["documents"] as? [[String]] ?? []
      textReady = true
      if let pendingFragment {
        self.pendingFragment = nil
        scrollToFragment(pendingFragment)
      }
      self.diagrams = diagrams
      guard !diagrams.isEmpty else {
        isReady = true
        return
      }
      let view = Self.makeView()
      scratch = view
      scratchTimeout = Task { [weak self, weak view] in
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        if let view { self?.finishScratch(view) }
      }
      view.navigationDelegate = self
      view.loadHTMLString(Self.shell(title: ""), baseURL: nil)
    } catch {
      print("MARKDOWN-PROBE text fallback", (error as NSError).domain, (error as NSError).code)
      showSource()
    }
  }

  private func finishScratch(_ view: WKWebView) {
    guard scratch === view else { return }
    scratchTimeout?.cancel()
    scratchTimeout = nil
    view.navigationDelegate = nil
    view.stopLoading()
    scratch = nil
    isReady = true
  }

  private func drawDiagrams(in view: WKWebView) async {
    defer { finishScratch(view) }
    do {
      try await install(Self.runtime, in: view)
      try await install(Self.mermaid, in: view)
    } catch { return }
    for (index, diagram) in diagrams.enumerated() {
      guard scratch === view, !Task.isCancelled else { return }
      do {
        guard
          let drawing = try await call(
            view, "return await sightMarkdown.diagram(source, index)",
            ["source": diagram, "index": index]) as? [String: String],
          scratch === view, let png = drawing["png"], let description = drawing["description"],
          let width = drawing["width"].flatMap(Int.init), (1...1800).contains(width)
        else { continue }
        _ = try await call(
          webView, "sightMarkdown.showDiagram(index, png, description, width)",
          ["index": index, "png": png, "description": description, "width": width])
      } catch let error as URLError where error.code == .timedOut {
        return
      } catch { continue }
    }
  }

  private func showSource() {
    // Escape even the plain-text recovery path. Give it no navigable file or network base.
    guard !isClosed, !showingSource else { return }
    showingSource = true
    let escaped = Self.escape(source)
    isReady = true
    webView.loadHTMLString(
      Self.shell(title: name, body: "<p>Showing Markdown source.</p><pre>\(escaped)</pre>"),
      baseURL: nil)
  }

  private func loadImage(_ index: Int) async {
    guard !isClosed, images.indices.contains(index), pendingImages.insert(index).inserted else {
      return
    }
    defer { pendingImages.remove(index) }
    guard let url = Self.imageURL(images[index], directory: directory), await approveImage(url),
      !isClosed
    else { return }
    let data = await Task.detached(priority: .userInitiated) { Self.readImage(at: url) }.value
    guard !isClosed else { return }
    guard let data, imageBytes + data.count <= 16 * 1024 * 1024 else {
      _ = try? await call(
        webView,
        "const link=document.querySelector('[data-image-index=\"'+index+'\"]');if(link)link.textContent='Image unavailable: '+link.dataset.alt",
        ["index": index])
      return
    }
    imageBytes += data.count
    _ = try? await call(
      webView, "sightMarkdown.showImage(index, png)",
      [
        "index": index, "png": "data:image/png;base64," + data.base64EncodedString(),
      ])
  }

  nonisolated static func imageURL(_ path: String, directory: URL) -> URL? {
    relativeURL(path, directory: directory, extensions: ["png", "jpg", "jpeg", "gif", "webp"])
  }

  private nonisolated static func relativeURL(
    _ path: String, directory: URL, extensions: Set<String>
  ) -> URL? {
    let components = path.components(separatedBy: "/")
    guard !path.isEmpty, path.utf8.count <= 1024,
      path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:#?%").union(.controlCharacters))
        == nil,
      !components.contains(""), !components.contains(".."),
      extensions.contains((path as NSString).pathExtension.lowercased())
    else { return nil }
    return components.filter { $0 != "." }.reduce(directory) { $0.appendingPathComponent($1) }
  }

  /// Walk directory descriptors with no-follow, then inspect and read the very same regular-file FD.
  /// Decoding and re-encoding one bounded raster frame removes embedded metadata and animation.
  nonisolated static func readImage(at url: URL) -> Data? {
    guard let handle = LocalDocumentFile.openWithoutFollowingLinks(url) else { return nil }
    defer { try? handle.close() }
    let limit = 8 * 1024 * 1024
    var status = stat()
    guard fstat(handle.fileDescriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
      status.st_size > 0, status.st_size <= limit
    else { return nil }
    guard let bytes = try? handle.read(upToCount: limit + 1), bytes.count <= limit,
      let image = CGImageSourceCreateWithData(bytes as CFData, nil),
      let type = CGImageSourceGetType(image) as String?,
      ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"].contains(type),
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_000_000
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    let output = NSMutableData()
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary),
      let encoder = CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(encoder, thumbnail, nil)
    guard CGImageDestinationFinalize(encoder) else { return nil }
    return output as Data
  }

  private static func escape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  private static func shell(title: String, body: String = "") -> String {
    """
    <!doctype html><html lang="en"><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src 'none'">
    <meta name="referrer" content="no-referrer"><title>\(escape(title))</title>
    <style>
    :root { color-scheme:light dark } * { box-sizing:border-box }
    body { margin:0 auto; padding:clamp(1.5rem,5vw,4rem); max-width:55rem;
      font:1.1rem/1.58 Charter,Georgia,serif; overflow-wrap:anywhere }
    h1,h2,h3,h4,h5,h6 { line-height:1.18; margin:1.5em 0 .55em; text-wrap:balance }
    h1:first-child { margin-top:0 } a { text-underline-offset:.15em }
    pre { white-space:pre-wrap; padding:.8em 1em; background:color-mix(in srgb,CanvasText 6%,Canvas) }
    code { font: .9em ui-monospace,monospace } table { border-collapse:collapse; display:block; overflow-x:auto }
    th,td { text-align:start; border:1px solid GrayText; padding:.3em .65em }
    blockquote { border-inline-start:3px solid GrayText; padding-inline-start:1em; margin-inline-start:0 }
    figure { margin:1.25em 0 } img { max-width:100%; height:auto } summary { cursor:pointer }
    </style></head><body><main>\(body)</main></body></html>
    """
  }
}
