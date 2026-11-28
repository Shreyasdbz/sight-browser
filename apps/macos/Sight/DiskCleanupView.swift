// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Reviews WebKit's site groups and the categories selected for removal in one regular profile.
struct DiskCleanupView: View {
  let cleanup: DiskCleanup
  let dismiss: () -> Void
  @State private var filter = ""
  @State private var sheetHeight: CGFloat = 450

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(cleanup.preview == nil ? "Website Data" : "Review Website Data to Clear")
          .font(.title2.bold())
        Text(verbatim: "\(cleanup.profileName) profile").foregroundStyle(.secondary)
      }
      Divider()
      if let preview = cleanup.preview {
        review(preview)
      } else if !cleanup.hasLoaded && cleanup.isLoading {
        ProgressView("Reading website data…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        inventory
      }
      if let feedback = cleanup.feedback {
        Text(verbatim: feedback).font(.callout).accessibilityIdentifier("disk-feedback")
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
    .interactiveDismissDisabled(cleanup.isClearing)
    .task { await cleanup.reload() }
  }

  private var inventory: some View {
    HStack(alignment: .top, spacing: 14) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          VStack(alignment: .leading, spacing: 4) {
            Text("Sites by category").font(.headline)
            Text("\(cleanup.sites.count) site groups").font(.subheadline).foregroundStyle(.secondary)
            Text("Site and category sizes are unknown.").font(.caption).foregroundStyle(.secondary)
          }
          ForEach(StorageCategory.allCases.filter { cleanup.counts[$0, default: 0] > 0 }) { category in
            let count = cleanup.counts[category, default: 0]
            VStack(spacing: 3) {
              HStack(alignment: .firstTextBaseline) {
                Text(verbatim: category.title)
                Spacer()
                Text(count, format: .number).monospacedDigit()
              }
              ProgressView(value: Double(count), total: Double(max(1, cleanup.sites.count)))
                .progressViewStyle(.linear)
            }
            .font(.callout)
            .accessibilityRepresentation {
              Text("\(category.title), \(count) of \(cleanup.sites.count) site groups")
            }
          }
          Divider()
          quotaEstimates
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(width: 198)
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        Text("Select data to clear").font(.headline)
        TextField("Filter sites", text: $filter)
          .textFieldStyle(.roundedBorder).accessibilityIdentifier("disk-site-filter")
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let sites = query.isEmpty ? cleanup.sites : cleanup.sites.filter { $0.name.localizedCaseInsensitiveContains(query) }
        if sites.isEmpty {
          Text(cleanup.sites.isEmpty ? "No website data found." : "No matching sites.")
            .foregroundStyle(.secondary)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
              ForEach(sites) { site in
                VStack(alignment: .leading, spacing: 5) {
                  Text(verbatim: site.name).font(.headline).textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                  ForEach(site.categories) { category in
                    let item = DiskCleanup.Item(site: site.name, category: category)
                    Toggle(category.title, isOn: Binding(
                      get: { cleanup.selection.contains(item) },
                      set: { cleanup.setSelected($0, item: item) }
                    ))
                    .toggleStyle(.checkbox)
                    .focusable(interactions: .edit)
                    .onKeyPress(.space) {
                      cleanup.setSelected(!cleanup.selection.contains(item), item: item)
                      return .handled
                    }
                    .accessibilityLabel("\(category.title) for \(site.name)")
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
              }
            }
          }
        }
        Spacer(minLength: 0)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .disabled(cleanup.isLoading || cleanup.isClearing)
  }

  private var quotaEstimates: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Loaded origin estimates").font(.headline)
      Text("Estimated quota-managed storage for open pages.")
        .font(.caption).foregroundStyle(.secondary)
      if cleanup.estimates.isEmpty {
        Text("No estimates available.").font(.callout).foregroundStyle(.secondary)
      } else {
        let origins = cleanup.estimates.keys.sorted { first, second in
          let a = cleanup.estimates[first, default: 0], b = cleanup.estimates[second, default: 0]
          return a == b ? first < second : a > b
        }
        let largest = cleanup.estimates.values.max() ?? 0
        ForEach(origins, id: \.self) { origin in
          let bytes = cleanup.estimates[origin, default: 0]
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: origin).font(.caption).textSelection(.enabled)
            Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
              .font(.callout).monospacedDigit()
            ProgressView(value: Double(bytes), total: Double(max(1, largest)))
              .progressViewStyle(.linear).tint(.teal)
          }
          .accessibilityRepresentation {
            Text("\(origin), estimated quota-managed storage \(bytes.formatted()) bytes")
          }
        }
      }
    }
  }

  private func review(_ items: [DiskCleanup.Item]) -> some View {
    let groups = Dictionary(grouping: items, by: \.site)
    let consequences = Set(items.map { $0.category.consequence }).sorted()
    return VStack(alignment: .leading, spacing: 10) {
      Text("Clearing the selected data cannot be undone.").font(.headline)
      Text("Each site group includes its subdomains. Clearing a category affects the whole group.")
        .font(.callout)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(consequences, id: \.self) { consequence in
            Text(verbatim: consequence).font(.callout)
          }
          Divider()
          ForEach(groups.keys.sorted(), id: \.self) { site in
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: site).font(.headline)
              Text(verbatim: (groups[site] ?? []).map { $0.category.title }.sorted().joined(separator: ", "))
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityIdentifier("disk-removal-preview")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder private var footer: some View {
    HStack {
      if cleanup.preview == nil {
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await cleanup.reload() } }
          .disabled(cleanup.isLoading || cleanup.isClearing)
        if cleanup.isLoading {
          ProgressView().controlSize(.small)
        } else if !cleanup.selection.isEmpty {
          Text("\(cleanup.selection.count) selected").font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
        Button("Review Selection…") { cleanup.preparePreview() }
          .keyboardShortcut(.defaultAction)
          .disabled(cleanup.selection.isEmpty || cleanup.isLoading || cleanup.isClearing)
      } else {
        if cleanup.isClearing { ProgressView("Clearing…").controlSize(.small) }
        Spacer()
        Button("Cancel") { cleanup.cancelPreview() }.keyboardShortcut(.cancelAction)
        Button("Clear Selected Data", role: .destructive) { Task { await cleanup.confirm() } }
          .keyboardShortcut(.return, modifiers: .command)
      }
    }
    .disabled(cleanup.isClearing)
  }
}
