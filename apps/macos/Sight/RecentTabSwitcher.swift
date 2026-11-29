// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI

/// One Control-Tab gesture. Its order and labels are frozen until release.
struct RecentTabGesture {
  struct Row: Identifiable {
    let id: UUID
    let title: String
    let isPrivate: Bool
  }

  let spaceID: UUID
  let rows: [Row]
  private(set) var index = 0
  var current: Row { rows[index] }

  init?(space: BrowserSpace, recent: [UUID]) {
    guard let origin = space.selectedID, space.tabs.count > 1 else { return nil }
    let tabs = Dictionary(uniqueKeysWithValues: space.tabs.filter { !$0.isUnopenedPin }.map { ($0.id, $0) })
    guard tabs.count > 1, tabs[origin] != nil else { return nil }
    let privateWindow = tabs[origin]?.isPrivate == true
    var included = Set<UUID>()
    spaceID = space.id
    rows = ([origin] + recent + space.tabs.map(\.id)).compactMap { id in
      guard let tab = tabs[id], included.insert(id).inserted else { return nil }
      let title = tab.isPrivate && !privateWindow ? "Private Tab"
        : tab.displayTitle.flatMap { $0.isEmpty ? nil : $0 } ?? tab.url?.host ?? (tab.isLocalDocument ? "Local Document" : "New Tab")
      return Row(id: id, title: title, isPrivate: tab.isPrivate)
    }
  }

  mutating func step(backwards: Bool) {
    index = (index + (backwards ? rows.count - 1 : 1)) % rows.count
  }
}

struct RecentTabSwitcher: View {
  let gesture: RecentTabGesture
  let choose: (UUID) -> Void
  @State private var visible = false

  var body: some View {
    ZStack {
      if visible {
        VStack(alignment: .leading, spacing: 6) {
          Text("Recent Tabs").font(.headline).padding(.horizontal, 8)
          ScrollViewReader { scroll in
            ScrollView {
              LazyVStack(spacing: 2) {
                ForEach(gesture.rows) { row in
                  let highlighted = row.id == gesture.current.id
                  Button { choose(row.id) } label: {
                    HStack {
                      Image(systemName: row.isPrivate ? "eye.slash" : "macwindow")
                      Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
                      Spacer()
                      if highlighted { Image(systemName: "checkmark") }
                    }
                    .padding(.horizontal, 8).frame(height: 32)
                    .background(highlighted ? Color.accentColor.opacity(0.22) : .clear,
                                in: .rect(cornerRadius: 6))
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel(Text(verbatim: row.title))
                  .accessibilityAddTraits(highlighted ? .isSelected : [])
                  .id(row.id)
                }
              }
            }
            .onChange(of: gesture.index, initial: true) {
              scroll.scrollTo(gesture.current.id)
              if NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow {
                NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                  .announcement: "\(gesture.current.title), \(gesture.index + 1) of \(gesture.rows.count)",
                  .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
              }
            }
          }
          .frame(height: CGFloat(min(gesture.rows.count, 8)) * 34)
        }
        .padding(10).frame(width: 340)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .shadow(radius: 7)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent-tab-switcher")
      }
    }
    .task {
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      visible = true
    }
  }
}
