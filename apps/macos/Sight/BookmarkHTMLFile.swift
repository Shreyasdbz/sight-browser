// SPDX-License-Identifier: MPL-2.0
import Foundation
import SightCore
import libxml2

/// Reads Netscape-style browser exports as inert HTML. No WebKit page is created.
enum BookmarkHTMLFile {
  enum ReadError: LocalizedError {
    case notAnExport, tooLarge
    var errorDescription: String? {
      switch self {
      case .notAnExport: "Choose a browser bookmark HTML export."
      case .tooLarge: "This export exceeds the 32 MB import limit."
      }
    }
  }

  private static let limit = 32 * 1024 * 1024

  static func read(_ file: URL) throws -> BookmarkImport {
    guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost" else {
      throw ReadError.notAnExport
    }
    let scoped = file.startAccessingSecurityScopedResource()
    defer { if scoped { file.stopAccessingSecurityScopedResource() } }
    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard info.isRegularFile == true else { throw ReadError.notAnExport }
    guard (info.fileSize ?? 0) <= limit else { throw ReadError.tooLarge }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var data = Data()
    while let part = try handle.read(upToCount: 256 * 1024), !part.isEmpty {
      try Task.checkCancellation()
      guard part.count <= limit - data.count else { throw ReadError.tooLarge }
      data.append(part)
    }
    return try parse(data)
  }

  static func parse(_ data: Data) throws -> BookmarkImport {
    guard data.count <= limit else { throw ReadError.tooLarge }
    try Task.checkCancellation()
    let flags =
      HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
    // Most modern exports are UTF-8 even when they omit the encoding declaration.
    // For legacy bytes, let the HTML parser honor the export's charset declaration.
    let encoding = String(data: data, encoding: .utf8) == nil ? nil : "UTF-8"
    guard !data.isEmpty,
      let doc = data.withUnsafeBytes({ bytes in
        htmlReadMemory(
          bytes.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, encoding,
          Int32(flags))
      })
    else { throw ReadError.notAnExport }
    defer { xmlFreeDoc(doc) }

    var file = BookmarkImport()
    // Safari can put its outer DT entries directly under HTML without a wrapping DL.
    let netscape =
      doc.pointee.intSubset.map {
        String(cString: $0.pointee.name).caseInsensitiveCompare("NETSCAPE-Bookmark-file-1")
          == .orderedSame
      } ?? false
    var foundList = false
    var foundTerm = false
    var exportMarker = false
    var folders: [String] = []
    var heading: String?
    var textSize = 0
    func consume(_ value: UnsafeMutablePointer<xmlChar>?) -> String? {
      guard let value else { return nil }
      defer { xmlFree(value) }
      return String(cString: value)
    }
    func walk(_ first: xmlNodePtr?, inList: Bool, inTerm: Bool, folderBytes: Int) throws {
      var next = first
      while let node = next {
        try Task.checkCancellation()
        next = node.pointee.next
        guard node.pointee.type == XML_ELEMENT_NODE else { continue }
        switch String(cString: node.pointee.name) {
        case "dl":
          foundList = true
          let folder = heading
          heading = nil
          if let folder { folders.append(folder) }
          try walk(
            node.pointee.children, inList: true, inTerm: false,
            folderBytes: folderBytes + (folder?.utf8.count ?? 0))
          if folder != nil { folders.removeLast() }
          heading = nil
        case "dt":
          foundTerm = true
          heading = nil
          try walk(node.pointee.children, inList: inList, inTerm: true, folderBytes: folderBytes)
        case "h3" where inList:
          heading = consume(xmlNodeGetContent(node))?.trimmingCharacters(
            in: .whitespacesAndNewlines)
          if heading?.isEmpty == true { heading = nil }
        case "title", "h1":
          if let label = consume(xmlNodeGetContent(node))?.trimmingCharacters(
            in: .whitespacesAndNewlines
          ).lowercased(),
            label == "bookmarks" || label == "favorites"
          {
            exportMarker = true
          }
        case "a" where inList && inTerm:
          if xmlHasProp(node, "add_date") != nil || xmlHasProp(node, "last_modified") != nil {
            exportMarker = true
          }
          let address = consume(xmlGetProp(node, "href"))
          let title = consume(xmlNodeGetContent(node)) ?? ""
          textSize += title.utf8.count + (address?.utf8.count ?? 0) + folderBytes
          guard textSize <= limit else { throw ReadError.tooLarge }
          file.append(address: address, title: title, folderPath: folders)
          heading = nil
        case "dd":
          try walk(node.pointee.children, inList: inList, inTerm: false, folderBytes: folderBytes)
        case "script", "style", "template", "iframe", "noscript": continue
        default:
          try walk(node.pointee.children, inList: inList, inTerm: inTerm, folderBytes: folderBytes)
        }
      }
    }
    try walk(xmlDocGetRootElement(doc), inList: netscape, inTerm: false, folderBytes: 0)
    guard (netscape && (foundList || foundTerm)) || (foundList && exportMarker) else {
      throw ReadError.notAnExport
    }
    return file
  }
}
