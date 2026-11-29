// SPDX-License-Identifier: MPL-2.0
import CoreFoundation
import Foundation

/// The passive resource data needed to display one local WebKit archive.
/// Serialized URL responses and subframe archives are never unarchived or passed to the renderer.
struct WebArchiveContents: Sendable {
  struct Resource: Sendable {
    let mimeType: String
    let data: Data
    let encoding: String?

    enum Kind: String, Sendable { case style, image, font }

    var kind: Kind? {
      switch mimeType {
      case "text/css": .style
      case "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif", "image/svg+xml",
        "image/bmp", "image/tiff", "image/x-icon", "image/vnd.microsoft.icon": .image
      case "font/woff", "font/woff2", "font/ttf", "font/otf", "font/collection", "font/sfnt",
        "application/font-woff", "application/x-font-woff", "application/x-font-ttf",
        "application/x-font-opentype", "application/vnd.ms-opentype", "application/font-sfnt": .font
      default: nil
      }
    }
  }

  enum Failure: LocalizedError {
    case invalid, tooLarge, unsupportedDocument

    var errorDescription: String? {
      switch self {
      case .invalid: "Sight couldn’t read this web archive. Try saving the page again."
      case .tooLarge: "This web archive exceeds Sight’s size or resource limits."
      case .unsupportedDocument: "This archive contains a document type or text encoding Sight can’t display."
      }
    }
  }

  static let maximumBytes = 64 * 1024 * 1024
  static let maximumResources = 4_096
  private static let maximumPlistObjects = 160_000

  let mainURL: URL
  let html: String
  let resources: [URL: Resource]

  init(data: Data) throws {
    guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
    try Self.checkContainer(data)
    var format = CFPropertyListFormat.binaryFormat_v1_0
    guard let root = CFPropertyListCreateWithData(nil, data as CFData, 0, &format, nil)?.takeRetainedValue() as? NSDictionary,
      format == .binaryFormat_v1_0 || format == .xmlFormat_v1_0,
      let main = root["WebMainResource"] as? NSDictionary,
      let (url, primary) = Self.resource(main)
    else { throw Failure.invalid }

    mainURL = url
    var included: [URL: Resource] = [:]
    guard primary.data.count <= Self.maximumBytes else { throw Failure.tooLarge }
    var remaining = Self.maximumBytes - primary.data.count
    if let value = root["WebSubresources"] {
      guard let entries = value as? NSArray else { throw Failure.invalid }
      guard entries.count <= Self.maximumResources else { throw Failure.tooLarge }
      for item in entries {
        try Task.checkCancellation()
        guard let entry = item as? NSDictionary, let (resourceURL, resource) = Self.resource(entry),
          let kind = resource.kind, included[resourceURL] == nil else { continue }
        guard resource.data.count <= remaining else { throw Failure.tooLarge }
        if kind == .style {
          guard let css = Self.text(resource) else { continue }
          let length = css.utf8.count
          guard length <= remaining else { throw Failure.tooLarge }
          included[resourceURL] = Resource(mimeType: resource.mimeType, data: Data(css.utf8), encoding: "utf-8")
          remaining -= length
        } else {
          included[resourceURL] = resource
          remaining -= resource.data.count
        }
      }
    }

    switch primary.mimeType {
    case "text/html", "application/xhtml+xml":
      guard let text = Self.text(primary) else { throw Failure.unsupportedDocument }
      html = text
    case "text/plain":
      guard let text = Self.text(primary) else { throw Failure.unsupportedDocument }
      // A short source character may expand to several bytes when represented as HTML.
      var encodedSize = "<pre></pre>".utf8.count
      for byte in text.utf8 {
        encodedSize += byte == 38 ? 5 : (byte == 60 ? 4 : 1)
        guard encodedSize <= Self.maximumBytes else { throw Failure.tooLarge }
      }
      html = "<pre>" + text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;") + "</pre>"
    case _ where primary.kind == .image:
      included[url] = primary
      let attribute = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
      html = "<img src=\"\(attribute)\" alt=\"Archived image\">"
    default:
      throw Failure.unsupportedDocument
    }
    resources = included
  }

  private static func resource(_ record: NSDictionary) -> (URL, Resource)? {
    guard let address = record["WebResourceURL"] as? String, address.utf8.count <= 32_768,
      let url = URL(string: address), let scheme = url.scheme?.lowercased(),
      ["http", "https", "file"].contains(scheme) || address == "about:blank",
      let rawType = record["WebResourceMIMEType"] as? String, rawType.utf8.count <= 256,
      let type = rawType.split(separator: ";", maxSplits: 1).first,
      let bytes = record["WebResourceData"] as? Data else { return nil }
    let encoding = record["WebResourceTextEncodingName"] as? String
    return (url, Resource(mimeType: type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                          data: bytes, encoding: encoding))
  }

  private static func text(_ resource: Resource) -> String? {
    let bytes = resource.data
    if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
      return String(data: bytes, encoding: .utf16)
    }
    if bytes.starts(with: [0xef, 0xbb, 0xbf]) { return String(data: bytes.dropFirst(3), encoding: .utf8) }
    if let name = resource.encoding, !name.isEmpty {
      guard name.utf8.count <= 80 else { return nil }
      let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
      guard cf != kCFStringEncodingInvalidId else { return nil }
      return String(data: bytes, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)))
    }
    return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .windowsCP1252)
  }

  /// Limit property-list metadata as well as file bytes before Foundation builds the object graph.
  private static func checkContainer(_ data: Data) throws {
    if data.starts(with: "bplist00".utf8) {
      guard data.count >= 40 else { throw Failure.invalid }
      let trailer = data.suffix(32)
      let objects = trailer.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
      guard objects <= UInt64(maximumPlistObjects) else { throw Failure.tooLarge }
    } else {
      let parser = XMLParser(data: data)
      let bounds = XMLBounds()
      parser.delegate = bounds
      parser.shouldResolveExternalEntities = false
      parser.externalEntityResolvingPolicy = .never
      guard parser.parse(), bounds.valid else { throw bounds.failure }
    }
  }

  private final class XMLBounds: NSObject, XMLParserDelegate {
    var valid = true
    var failure = Failure.invalid
    private var elements = 0
    private var depth = 0

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
      elements += 1
      depth += 1
      if depth > 64 || elements > WebArchiveContents.maximumPlistObjects {
        valid = false
        failure = .tooLarge
        parser.abortParsing()
      }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
      depth -= 1
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
      valid = false
      parser.abortParsing()
    }
  }
}
