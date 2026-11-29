// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Reviews the active engine’s website data before clearing the selected records.
struct DiskCleanupView: View {
  let cleanup: DiskCleanup
  let dismiss: () -> Void
  @State private var filter = ""
  @State private var sheetHeight: CGFloat = 450

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(cleanup.preview == nil ? (cleanup.isChromium ? "Chromium Website Data" : "Website Data") : "Review Website Data to Clear")
          .font(.title2.bold())
        Text(verbatim: "\(cleanup.profileName) profile").foregroundStyle(.secondary)
      }
      Divider()
      if let preview = cleanup.preview {
        review(preview)
      } else if !cleanup.hasLoaded && cleanup.feedback != nil && !cleanup.isLoading {
        ContentUnavailableView("Website data unavailable", systemImage: "externaldrive.badge.exclamationmark")
      } else if !cleanup.hasLoaded {
        ProgressView("Reading website data…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        inventory
      }
      if let notice = cleanup.inventoryNotice {
        Text(verbatim: notice).font(.callout)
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
          if cleanup.isChromium {
            databaseSummary
            Divider()
            cookieSummary
            if !cleanup.unavailable.contains(.workers) {
              Divider()
              VStack(alignment: .leading, spacing: 4) {
                Text("Service workers").font(.headline)
                let count = cleanup.counts[.workers, default: 0]
                Text(count == 1 ? "1 registration reported" : "\(count.formatted()) registrations reported")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
          } else {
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
        let sites = query.isEmpty ? cleanup.sites : cleanup.sites.filter { $0.reviewName.localizedCaseInsensitiveContains(query) }
        if sites.isEmpty {
          Text(cleanup.sites.isEmpty ? (cleanup.isChromium ? "No website data reported." : "No website data found.") : "No matching sites.")
            .foregroundStyle(.secondary)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
              ForEach(sites) { site in
                VStack(alignment: .leading, spacing: 5) {
                  HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: site.name).font(.headline).textSelection(.enabled)
                      .accessibilityAddTraits(.isHeader)
                    if let count = site.cookieCount {
                      Spacer()
                      Text(verbatim: cookieLabel(count)).font(.caption).foregroundStyle(.secondary)
                    }
                  }
                  if let worker = site.worker {
                    Text(verbatim: worker.storageScope).font(.caption).foregroundStyle(.secondary)
                  }
                  if let database = site.database {
                    Text(verbatim: database.scope).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: database.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Size unknown")
                      .font(.caption).monospacedDigit()
                  }
                  ForEach(site.categories) { category in
                    let item = DiskCleanup.Item(site: site.id, category: category)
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
                    .accessibilityLabel("\(category.title) for \(site.reviewName)")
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

  private func cookieLabel(_ count: Int) -> String {
    count == 1 ? "1 cookie" : "\(count.formatted()) cookies"
  }

  private var databaseSummary: some View {
    let ranked = cleanup.sites.filter { $0.database?.bytes != nil }.sorted {
      let lhs = $0.database?.bytes ?? 0, rhs = $1.database?.bytes ?? 0
      return lhs == rhs ? $0.id < $1.id : lhs > rhs
    }
    return VStack(alignment: .leading, spacing: 6) {
      Text("IndexedDB disk usage").font(.headline)
      if ranked.isEmpty { Text("No measured storage.").font(.caption).foregroundStyle(.secondary) }
      ForEach(ranked.prefix(5)) { site in
        if let bytes = site.database?.bytes {
          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: site.reviewName).font(.caption)
            Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption)
            ProgressView(value: Double(bytes), total: Double(max(1, ranked.first?.database?.bytes ?? 0)))
              .progressViewStyle(.linear)
          }
          .accessibilityRepresentation {
            Text("\(site.reviewName), \(bytes) bytes of IndexedDB storage")
          }
        }
      }
    }
  }

  private var cookieSummary: some View {
    let ranked = cleanup.sites.filter { $0.cookieCount != nil }.sorted {
      let first = $0.cookieCount ?? 0, second = $1.cookieCount ?? 0
      return first == second ? $0.name < $1.name : first > second
    }
    let total = ranked.reduce(0) { $0 + ($1.cookieCount ?? 0) }
    let domains = ranked.count == 1 ? "1 domain" : "\(ranked.count.formatted()) domains"
    let largest = max(1, ranked.first?.cookieCount ?? 0)
    return VStack(alignment: .leading, spacing: 8) {
      Text(ranked.count > 5 ? "Top 5 cookie domains" : "Cookies by domain").font(.headline)
      Text(verbatim: "\(cookieLabel(total)) across \(domains)")
        .font(.subheadline).foregroundStyle(.secondary)
      ForEach(ranked.prefix(5)) { site in
        let count = site.cookieCount ?? 0
        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline) {
            Text(verbatim: site.name)
            Spacer()
            Text(count, format: .number).monospacedDigit()
          }
          .font(.caption)
          ProgressView(value: Double(count), total: Double(largest)).progressViewStyle(.linear)
        }
        .accessibilityRepresentation { Text(verbatim: "\(site.name), \(cookieLabel(count))") }
      }
    }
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
    let names = Dictionary(uniqueKeysWithValues: cleanup.sites.map { ($0.id, $0.reviewName) })
    let consequences = Set(items.map { $0.category.consequence }).sorted()
    return VStack(alignment: .leading, spacing: 10) {
      Text("Clearing the selected data cannot be undone.").font(.headline)
      if cleanup.isChromium {
        let categories = Set(items.map(\.category))
        if categories.contains(.cookies) {
          Text("Cookie domains beginning with a dot include subdomains.").font(.callout)
        }
        if categories.contains(.indexedDB) {
          Text("IndexedDB removal applies to the listed storage scopes.").font(.callout)
        }
        if categories.contains(.workers) {
          Text("Each selected service worker will be unregistered for the listed URL scope and site.").font(.callout)
        }
      } else {
        Text("Each site group includes its subdomains. Clearing a category affects the whole group.").font(.callout)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(consequences, id: \.self) { consequence in
            Text(verbatim: consequence).font(.callout)
          }
          Divider()
          ForEach(groups.keys.sorted(), id: \.self) { site in
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: names[site] ?? site).font(.headline)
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
