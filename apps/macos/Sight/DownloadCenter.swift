// SPDX-License-Identifier: MPL-2.0
import AppKit
import Observation
import WebKit
#if DEBUG && SIGHT_CHROMIUM_STUDY
import SightCEF
#endif

/// Owns browser transfers and their transient UI state on the main actor.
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

  private enum Engine {
    case webKit(WKDownload)
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    case chromium(SightCEFDownload)
    #endif

    @MainActor var progress: Double? {
      switch self {
      case .webKit(let download): download.progress.totalUnitCount > 0 ? download.progress.fractionCompleted : nil
      #if DEBUG && SIGHT_CHROMIUM_STUDY
      case .chromium(let download): download.progress >= 0 ? download.progress : nil
      #endif
      }
    }

    @MainActor func cancel() {
      switch self {
      case .webKit(let download): download.cancel(nil)
      #if DEBUG && SIGHT_CHROMIUM_STUDY
      case .chromium(let download): download.cancel()
      #endif
      }
    }
  }

  private struct Transfer {
    let engine: Engine
    let tabID: UUID?
    weak var window: NSWindow?
    var panel: NSSavePanel?
  }

  private(set) var items: [Item] = []
  private var active: [UUID: Transfer] = [:]
  #if DEBUG && SIGHT_CHROMIUM_STUDY
  private var publications: [UUID: Task<Void, Never>] = [:]
  #endif
  private let selectDestination: ((String) async -> URL?)?

  init(selectDestination: ((String) async -> URL?)? = nil) {
    self.selectDestination = selectDestination
  }

  func accept(_ download: WKDownload, in window: NSWindow?, isPrivate: Bool, tabID: UUID? = nil) {
    guard identifier(of: download) == nil else { return }
    _ = begin(.webKit(download), in: window, isPrivate: isPrivate, tabID: tabID)
    download.delegate = self
  }

  private func begin(_ engine: Engine, in window: NSWindow?, isPrivate: Bool, tabID: UUID?) -> UUID {
    let id = UUID()
    items.insert(Item(id: id, isPrivate: isPrivate), at: 0)
    active[id] = Transfer(engine: engine, tabID: tabID, window: window)
    return id
  }

  func progress(for id: UUID) -> Double? { active[id]?.engine.progress }

  func hasActiveDownload(for id: UUID) -> Bool {
    active.values.contains { $0.tabID == id }
  }

  func cancel(_ id: UUID) {
    guard let transfer = active.removeValue(forKey: id) else { return }
    transfer.panel?.cancel(nil)
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    publications[id]?.cancel()
    #endif
    transfer.engine.cancel()
    update(id) { $0.state = .cancelled }
  }

  /// Wait for cancelled copies to release their temporary files before the process exits.
  func stopForShutdown() async {
    clear()
    #if DEBUG && SIGHT_CHROMIUM_STUDY
    for publication in Array(publications.values) { await publication.value }
    #endif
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
    return await chooseDestination(for: id, suggestedFilename: suggestedFilename)
  }

  private func chooseDestination(for id: UUID, suggestedFilename: String) async -> URL? {
    guard active[id] != nil else { return nil }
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

  #if DEBUG && SIGHT_CHROMIUM_STUDY
  func accept(_ download: SightCEFDownload, suggestedName: String, in window: NSWindow,
              isPrivate: Bool, tabID: UUID, stillSelected: @escaping () -> Bool) {
    let id = begin(.chromium(download), in: window, isPrivate: isPrivate, tabID: tabID)
    guard let directory = SightCEFDownloadDirectory() else {
      finish(id, as: .failed)
      download.cancel()
      return
    }
    let payload = DownloadPayload(in: directory)
    var destination: URL?
    download.updated = { [weak self] state in
      guard state != .transferring else { return }
      guard let self, active[id] != nil else { return }
      switch state {
      case .completed:
        if let destination { publish(payload, to: destination, for: id) }
        else { finish(id, as: .failed) }
      case .cancelled: finish(id, as: .cancelled)
      default: finish(id, as: .failed)
      }
    }
    Task {
      guard stillSelected(),
        let chosen = await chooseDestination(for: id, suggestedFilename: suggestedName),
        stillSelected(), active[id] != nil
      else {
        finish(id, as: .cancelled)
        download.cancel()
        return
      }
      destination = chosen
      download.start(at: payload.url)
    }
  }

  private func publish(_ payload: DownloadPayload, to destination: URL, for id: UUID) {
    publications[id] = Task {
      defer { publications[id] = nil }
      let copy = Task.detached(priority: .userInitiated) {
        let publication = try DownloadPublication(destination: destination)
        try publication.prepare(from: payload)
        return publication
      }
      do {
        let publication = try await withTaskCancellationHandler {
          try await copy.value
        } onCancel: { copy.cancel() }
        guard !Task.isCancelled, active[id] != nil else { return }
        try publication.publish()
        finish(id, as: .completed)
      } catch {
        finish(id, as: .failed)
      }
    }
  }
  #endif

  func downloadDidFinish(_ download: WKDownload) {
    if let id = identifier(of: download) { finish(id, as: .completed) }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    if let id = identifier(of: download) { finish(id, as: .failed) }
  }

  private func identifier(of download: WKDownload) -> UUID? {
    active.first {
      if case .webKit(let candidate) = $0.value.engine { return candidate === download }
      return false
    }?.key
  }

  private func finish(_ id: UUID, as state: Item.State) {
    guard let transfer = active.removeValue(forKey: id) else { return }
    transfer.panel?.cancel(nil)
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
