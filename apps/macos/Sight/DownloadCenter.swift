// SPDX-License-Identifier: MPL-2.0
import AppKit
import Observation
import WebKit

/// Owns WebKit transfers and their transient UI state on the main actor.
@MainActor
@Observable
final class DownloadCenter: NSObject, WKDownloadDelegate {
  struct Item: Identifiable {
    enum State: String {
      case choosing = "Choose a destination"
      case transferring = "Downloading"
      case completed = "Saved"
      case cancelled = "Cancelled"
      case failed = "Could not save"
    }

    let id: UUID
    let isPrivate: Bool
    var name = "Download"
    var state = State.choosing
  }

  private struct Transfer {
    let download: WKDownload
    let tabID: UUID?
    weak var window: NSWindow?
    var panel: NSSavePanel?
  }

  private(set) var items: [Item] = []
  private var active: [UUID: Transfer] = [:]
  private let selectDestination: ((String) async -> URL?)?

  init(selectDestination: ((String) async -> URL?)? = nil) {
    self.selectDestination = selectDestination
  }

  func accept(_ download: WKDownload, in window: NSWindow?, isPrivate: Bool, tabID: UUID? = nil) {
    guard identifier(of: download) == nil else { return }
    let id = UUID()
    items.insert(Item(id: id, isPrivate: isPrivate), at: 0)
    active[id] = Transfer(download: download, tabID: tabID, window: window)
    download.delegate = self
  }

  func progress(for id: UUID) -> Double { active[id]?.download.progress.fractionCompleted ?? 0 }

  func hasActiveDownload(for id: UUID) -> Bool {
    active.values.contains { $0.tabID == id }
  }

  func cancel(_ id: UUID) {
    guard let transfer = active.removeValue(forKey: id) else { return }
    transfer.panel?.cancel(nil)
    transfer.download.cancel(nil)
    update(id) { $0.state = .cancelled }
  }

  func clear(privateOnly: Bool = false) {
    let removed = items.filter { !privateOnly || $0.isPrivate }
    for item in removed { cancel(item.id) }
    items.removeAll { !privateOnly || $0.isPrivate }
  }

  func download(
    _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
  ) async -> URL? {
    guard let id = identifier(of: download) else { return nil }
    let name = Self.safeName(suggestedFilename)
    update(id) { $0.name = name }
    let destination: URL?
    if let selectDestination {
      destination = await selectDestination(name)
    } else if let window = active[id]?.window, window.attachedSheet == nil {
      let panel = NSSavePanel()
      panel.title = "Save Download"
      panel.message = "Choose a new file. Sight does not replace existing files."
      panel.nameFieldStringValue = name
      active[id]?.panel = panel
      destination = await withCheckedContinuation { reply in
        panel.beginSheetModal(for: window) { result in
          reply.resume(returning: result == .OK ? panel.url : nil)
        }
      }
      active[id]?.panel = nil
    } else {
      destination = nil
    }
    guard active[id] != nil else { return nil }
    guard let destination else {
      finish(id, as: .cancelled)
      return nil
    }
    guard destination.isFileURL,
      !FileManager.default.fileExists(atPath: destination.path),
      (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil
    else {
      finish(id, as: .failed)
      return nil
    }
    update(id) { $0.state = .transferring }
    return destination
  }

  func downloadDidFinish(_ download: WKDownload) {
    if let id = identifier(of: download) { finish(id, as: .completed) }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    if let id = identifier(of: download) { finish(id, as: .failed) }
  }

  private func identifier(of download: WKDownload) -> UUID? {
    active.first { $0.value.download === download }?.key
  }

  private func finish(_ id: UUID, as state: Item.State) {
    guard active.removeValue(forKey: id) != nil else { return }
    update(id) { $0.state = state }
  }

  private func update(_ id: UUID, _ transform: (inout Item) -> Void) {
    if let index = items.firstIndex(where: { $0.id == id }) { transform(&items[index]) }
  }

  static func safeName(_ suggested: String) -> String {
    let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
    let clean = suggested.components(separatedBy: unsafe).joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var name = ""
    var remaining = 180
    for character in clean {
      let count = String(character).utf8.count
      guard count <= remaining else { break }
      name.append(character)
      remaining -= count
    }
    return name.isEmpty ? "Download" : name
  }
}
