// SPDX-License-Identifier: MPL-2.0
import Darwin
import Foundation
import Observation

/// One profile and browsing mode's memory review. Rows retain metadata, never web views.
@MainActor @Observable
final class MemoryCleanup: Identifiable {
  enum Status: Equatable {
    case available
    case protected(String)
    case dormant
  }

  struct Document: Equatable {
    let instance: UUID
    let generation: Int
  }

  struct Row: Identifiable {
    let id: UUID
    let title: String
    let space: String
    let document: Document?
    var status: Status
  }

  let target: Row?
  let profileName: String
  let isPrivate: Bool
  private weak var browser: BrowserController?
  private(set) var rows: [Row] = []
  private(set) var selection: Set<UUID> = []
  private(set) var preview: [Row]?
  private(set) var footprintBytes: UInt64?
  private(set) var beforeBytes: UInt64?
  private(set) var feedback: String?
  private(set) var hasLoaded = false
  private(set) var isLoading = false
  private(set) var isReleasing = false

  init(browser: BrowserController, target: Row? = nil) {
    self.target = target
    self.browser = browser
    profileName = browser.profile.name
    isPrivate = browser.isPrivateSelection
  }

  func close() {
    browser = nil
    rows.removeAll()
    selection.removeAll()
    preview = nil
  }

  func reload() async {
    guard !isLoading, !isReleasing, preview == nil else { return }
    feedback = nil
    await readInventory()
    if let target {
      setSelected(true, id: target.id)
      preparePreview()
    }
  }

  private func readInventory() async {
    guard let browser, browser.memoryCleanup === self else { return }
    isLoading = true
    defer { isLoading = false }
    let previous = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
      row.document.map { (row.id, $0) }
    })
    var inventory = target.map { [$0] } ?? browser.memoryRows(for: self)
    // Bounded parallelism lets ordinary pages answer while another renderer is busy.
    let indices = inventory.indices.filter { inventory[$0].status == .available }
    await withTaskGroup(of: (Int, Status).self) { group in
      var remaining = indices.makeIterator()
      func enqueue(_ index: Int) {
        let row = inventory[index]
        group.addTask { @MainActor in
          let status = await browser.checkMemoryRow(row, in: self, releasing: false)
          return (index, status)
        }
      }
      for _ in 0..<4 {
        if let i = remaining.next() { enqueue(i) }
      }
      for await (index, status) in group {
        guard browser.memoryCleanup === self, !Task.isCancelled else { group.cancelAll(); return }
        inventory[index].status = status
        if let i = remaining.next() { enqueue(i) }
      }
    }
    guard browser.memoryCleanup === self, !Task.isCancelled else { return }
    rows = inventory
    let stillEligible = inventory.compactMap { row -> UUID? in
      row.status == .available && previous[row.id] == row.document ? row.id : nil
    }
    selection.formIntersection(stillEligible)
    footprintBytes = Self.footprint()
    hasLoaded = true
  }

  func setSelected(_ value: Bool, id: UUID) {
    guard browser != nil, !isLoading, !isReleasing, preview == nil,
      rows.contains(where: { $0.id == id && $0.status == .available }) else { return }
    feedback = nil
    if value { selection.insert(id) } else { selection.remove(id) }
  }

  func preparePreview() {
    guard browser != nil, !isLoading, !isReleasing, preview == nil, !selection.isEmpty else { return }
    preview = rows.filter { selection.contains($0.id) && $0.status == .available }
  }

  func cancelPreview() {
    guard !isReleasing else { return }
    preview = nil
  }

  func confirm() async {
    guard let browser, browser.memoryCleanup === self, !isReleasing, let preview, !preview.isEmpty else { return }
    isReleasing = true
    defer { isReleasing = false }
    beforeBytes = Self.footprint()
    var released = 0
    for var row in preview {
      guard browser.memoryCleanup === self else { return }
      row.status = await browser.checkMemoryRow(row, in: self, releasing: true)
      guard browser.memoryCleanup === self else { return }
      if row.status == .dormant { released += 1 }
      if target != nil {
        if released == 1 { browser.closeMemoryCleanup() }
        else {
          rows = [row]
          self.preview = nil
          selection.removeAll()
        }
        return
      }
    }
    guard browser.memoryCleanup === self else { return }
    self.preview = nil
    selection.removeAll()
    await readInventory()
    guard browser.memoryCleanup === self else { return }
    let skipped = preview.count - released
    let outcome = released == 1 ? "1 tab released." : "\(released) tabs released."
    feedback = skipped == 0 ? outcome : outcome + " \(skipped) kept or already closed after rechecking activity."
  }

  /// Darwin's physical footprint covers this process across profiles. WebKit helpers have their own processes.
  private static func footprint() -> UInt64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? info.phys_footprint : nil
  }
}
