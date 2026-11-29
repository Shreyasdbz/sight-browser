// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Lets the user review inactive WebKit tabs and compare Sight process memory samples.
struct MemoryCleanupView: View {
  let cleanup: MemoryCleanup
  let dismiss: () -> Void
  @State private var filter = ""
  @State private var sheetHeight: CGFloat = 450

  var body: some View {
    Group {
      if let target = cleanup.target { singleTab(target) }
      else { inventory }
    }
    .interactiveDismissDisabled(cleanup.isReleasing)
    .task { await cleanup.reload() }
  }

  private func singleTab(_ target: MemoryCleanup.Row) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Put Tab to Sleep").font(.title2.bold())
      Text(verbatim: target.title).font(.headline).lineLimit(2)
      if cleanup.preview != nil {
        Text("This tab will reload when you return to it. Unsaved page state may be lost.")
      } else if !cleanup.hasLoaded {
        ProgressView("Checking tab…").controlSize(.small)
      } else if case .protected(let reason) = cleanup.rows.first?.status {
        Text(verbatim: "This tab will stay open. " + reason)
      } else {
        Text("This tab could not be released.")
      }
      HStack {
        Spacer()
        Button(cleanup.preview == nil ? "Done" : "Cancel", action: dismiss).keyboardShortcut(.cancelAction)
        if cleanup.preview != nil {
          Button("Put Tab to Sleep") { Task { await cleanup.confirm() } }.keyboardShortcut(.defaultAction)
        }
      }
      .disabled(cleanup.isReleasing)
    }
    .padding(20)
    .frame(width: 390, alignment: .leading)
  }

  private var inventory: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(cleanup.preview == nil ? "Tab Memory" : "Review Tabs to Release").font(.title2.bold())
        Text(verbatim: cleanup.isPrivate ? "\(cleanup.profileName) profile · Private tabs" :
          "\(cleanup.profileName) profile · Regular tabs").foregroundStyle(.secondary)
      }
      Divider()
      if let preview = cleanup.preview {
        review(preview)
      } else if !cleanup.hasLoaded {
        ProgressView("Checking tabs…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(alignment: .top, spacing: 14) {
          summary.frame(width: 190)
          Divider()
          tabList
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .disabled(cleanup.isLoading || cleanup.isReleasing)
      }
      if let feedback = cleanup.feedback {
        Text(verbatim: feedback).font(.callout).accessibilityIdentifier("memory-feedback")
      }
      Divider()
      footer
    }
    .padding(18)
    .frame(width: 600, height: sheetHeight)
    .onAppear {
      if let window = NSApp.keyWindow {
        let parent = window.sheetParent ?? window
        sheetHeight = min(450, max(320, parent.contentLayoutRect.height - 20))
      }
    }
  }

  private var summary: some View {
    var available = 0
    var protected = 0
    var dormant = 0
    for row in cleanup.rows {
      switch row.status {
      case .available: available += 1
      case .protected: protected += 1
      case .dormant: dormant += 1
      }
    }
    return ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        Text("Sight process memory").font(.headline)
        let largest = max(cleanup.beforeBytes ?? 0, cleanup.footprintBytes ?? 0)
        if let before = cleanup.beforeBytes {
          memorySample("Before release", bytes: before, largest: largest)
        }
        if let current = cleanup.footprintBytes {
          memorySample("Current", bytes: current, largest: largest)
        } else {
          Text("Current measurement unavailable.").font(.callout).foregroundStyle(.secondary)
        }
        Text("Host process across all profiles. WebKit helpers run separately. Per-tab sizes are unavailable.")
          .font(.caption).foregroundStyle(.secondary)
        Divider()
        Text("Tab activity").font(.headline)
        activityCount("Available", count: available)
        activityCount("Protected", count: protected)
        activityCount("Dormant", count: dormant)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func memorySample(_ label: String, bytes: UInt64, largest: UInt64) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: label)
        Spacer()
        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory))
          .monospacedDigit()
      }
      if cleanup.beforeBytes != nil {
        ProgressView(value: Double(bytes), total: Double(max(1, largest)))
          .progressViewStyle(.linear).tint(.teal)
      }
    }
    .font(.callout)
    .accessibilityRepresentation {
      Text("\(label) Sight host memory: \(bytes.formatted()) bytes")
    }
  }

  private func activityCount(_ label: String, count: Int) -> some View {
    VStack(spacing: 2) {
      HStack {
        Text(verbatim: label)
        Spacer()
        Text(count, format: .number).monospacedDigit()
      }
      ProgressView(value: Double(count), total: Double(max(1, cleanup.rows.count)))
        .progressViewStyle(.linear)
    }
    .font(.callout)
    .accessibilityRepresentation {
      Text("\(label): \(count) of \(cleanup.rows.count) tabs")
    }
  }

  private var tabList: some View {
    let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    let rows = cleanup.rows.filter {
      query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.space.localizedCaseInsensitiveContains(query)
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text("Select tabs to release").font(.headline)
      TextField("Filter by tab or Space", text: $filter)
        .textFieldStyle(.roundedBorder).accessibilityIdentifier("memory-tab-filter")
      if rows.isEmpty {
        Text(cleanup.rows.isEmpty ? "No tabs in this browsing mode." : "No matching tabs.")
          .foregroundStyle(.secondary)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 7) {
          ForEach(rows) { row in
            switch row.status {
            case .available:
              Toggle(isOn: Binding(
                get: { cleanup.selection.contains(row.id) },
                set: { cleanup.setSelected($0, id: row.id) }
              )) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: row.title).lineLimit(2)
                  Text(verbatim: row.space).font(.caption).foregroundStyle(.secondary)
                }
              }
              .toggleStyle(.checkbox)
              .focusable(interactions: .edit)
              .onKeyPress(.space) {
                cleanup.setSelected(!cleanup.selection.contains(row.id), id: row.id)
                return .handled
              }
              .accessibilityLabel("Release \(row.title) in \(row.space)")
            case .protected(let reason):
              tabStatus(row, detail: reason, symbol: "lock")
            case .dormant:
              tabStatus(row, detail: "Dormant", symbol: "moon.zzz")
            }
            Divider()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func tabStatus(_ row: MemoryCleanup.Row, detail: String, symbol: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: row.title).lineLimit(2)
        Text(verbatim: "\(row.space) · \(detail)").font(.caption).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func review(_ rows: [MemoryCleanup.Row]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("These tabs will reload when you select them.").font(.headline)
      Text("Their places in your workspace are kept. Unsaved page state may be lost. Sight checks for active work again before releasing each tab.")
        .font(.callout)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(rows) { row in
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: row.title)
              Text(verbatim: row.space).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityIdentifier("memory-release-preview")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var footer: some View {
    HStack {
      if cleanup.preview == nil {
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await cleanup.reload() } }
          .disabled(cleanup.isLoading || cleanup.isReleasing)
        if cleanup.isLoading {
          ProgressView().controlSize(.small)
        } else if !cleanup.selection.isEmpty {
          Text("\(cleanup.selection.count) selected").font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
        Button("Review Selection…") { cleanup.preparePreview() }
          .keyboardShortcut(.defaultAction)
          .disabled(cleanup.selection.isEmpty || cleanup.isLoading || cleanup.isReleasing)
      } else {
        if cleanup.isReleasing { ProgressView("Rechecking tabs…").controlSize(.small) }
        Spacer()
        Button("Cancel") { cleanup.cancelPreview() }.keyboardShortcut(.cancelAction)
        Button("Release Selected Tabs") { Task { await cleanup.confirm() } }
          .keyboardShortcut(.return, modifiers: .command)
      }
    }
    .disabled(cleanup.isReleasing)
  }
}
