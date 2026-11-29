// SPDX-License-Identifier: MPL-2.0
import ImageIO
import SightCore
import SwiftUI
import WebKit

/// Reads a declared icon from an already loaded, regular pin home. Dormant pins never start a page.
@MainActor
enum PinIcon {
  static func read(from webView: WKWebView, home: URL) async -> NSImage? {
    guard webView.configuration.websiteDataStore.isPersistent,
      let origin = WebOrigin(home), let page = webView.url, WebOrigin(page) == origin
    else { return nil }
    let script = """
      const link = document.querySelector('link[rel~="icon" i]');
      if (!link || location.origin !== expected) return null;
      const url = new URL(link.href);
      const limit = 128 * 1024;
      if (url.protocol === 'data:') {
        const match = /^data:image\\/(?:png|jpeg|gif|webp|x-icon|vnd.microsoft.icon);base64,([a-z0-9+/=]+)$/i.exec(url.href.slice(0, limit * 2 + 1));
        return url.href.length <= limit * 2 && match ? match[1] : null;
      }
      if (url.origin !== expected || url.username || url.password) return null;
      const response = await fetch(url, {mode: 'same-origin', credentials: 'omit', redirect: 'error',
        referrerPolicy: 'no-referrer', cache: 'force-cache', signal: AbortSignal.timeout(3000)});
      if (!response.ok || !response.body) return null;
      const reader = response.body.getReader();
      const parts = [];
      let length = 0;
      for (;;) {
        const {done, value} = await reader.read();
        if (done) break;
        length += value.length;
        if (length > limit) { await reader.cancel(); return null; }
        for (let i = 0; i < value.length; i += 4096)
          parts.push(String.fromCharCode(...value.subarray(i, i + 4096)));
      }
      return btoa(parts.join(''));
      """
    guard let value = try? await webView.callAsyncJavaScript(
      script, arguments: ["expected": origin.displayName], in: nil, contentWorld: .defaultClient
    ) as? String, !Task.isCancelled, webView.url == page,
      value.utf8.count <= 175_000, let bytes = Data(base64Encoded: value)
    else { return nil }
    return thumbnail(bytes)
  }

  static func thumbnail(_ data: Data) -> NSImage? {
    guard data.count <= 128 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "com.microsoft.ico"].contains(type),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int,
      (1...4096).contains(width), (1...4096).contains(height),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 48
      ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
  }
}

struct PinTile: View {
  struct Identity: Hashable {
    let profile: UUID?
    let tab: UUID
    let home: URL
  }

  static func label(for pin: BrowserPin) -> String {
    let saved = pin.savedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard saved.isEmpty else { return saved }
    let host = pin.home.host ?? pin.home.absoluteString
    return host.hasPrefix("www.") && host.count > 4 ? String(host.dropFirst(4)) : host
  }

  let browser: BrowserController
  let tab: BrowserTab
  let home: URL
  let selected: Bool

  private struct Source: Equatable {
    let profile: UUID?
    let tab: UUID
    let url: URL?
    let loading: Bool
    let isPrivate: Bool
  }
  @State private var icon: NSImage?

  var body: some View {
    let status = browser.status(for: tab.id)
    let source = Source(profile: browser.profile.id, tab: tab.id, url: status.committedURL,
                        loading: status.isLoading, isPrivate: browser.isPrivateSelection)
    Group {
      if let icon {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: 19, height: 19)
      } else {
        Text(String((tab.customName ?? tab.pin.map(Self.label) ?? "?").prefix(1)).uppercased())
          .font(.system(size: 17, weight: .semibold, design: .rounded))
      }
    }
    .frame(maxWidth: .infinity, minHeight: 39)
    .background(.primary.opacity(selected ? 0.15 : 0.065), in: .rect(cornerRadius: 8))
    .overlay { if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 1.5) } }
    .task(id: source) {
      guard !source.isPrivate, !tab.isPrivate, !source.loading, icon == nil,
        let page = browser.page(for: tab.id),
        let loaded = await PinIcon.read(from: page.webView, home: home), !Task.isCancelled
      else { return }
      icon = loaded
    }
  }
}
