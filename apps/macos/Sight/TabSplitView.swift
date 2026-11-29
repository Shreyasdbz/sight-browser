// SPDX-License-Identifier: MPL-2.0
import SightCore
import SwiftUI

/// Keeps each page mounted by tab ID while its position and width change.
struct TabSplitView<Pane: View>: View {
  let split: BrowserSplit
  let selected: UUID?
  let accessibilityLabel: String
  let resize: (UUID, Double) -> Void
  @ViewBuilder let pane: (UUID, Int) -> Pane
  @State private var drag: Drag?

  private struct Drag {
    let left: UUID
    let right: UUID
    let width: CGFloat
  }

  var body: some View {
    GeometryReader { geometry in
      let count = split.tabs.count
      let handles = CGFloat(count - 1) * SidebarWidth.handle
      let viewport = max(1, geometry.size.width - handles)
      let pair = count == 2
      let smallest = CGFloat(split.sizes.min() ?? 1)
      // Add horizontal room only when a saved share would make a pane unreadable.
      let fits = viewport * smallest >= 180
      let available = pair || fits ? viewport : max(CGFloat(count) * 220, 180 / smallest)
      let preferred = split.sizes.map { CGFloat($0) * available }
      let floor = available * CGFloat(BrowserSplit.minimumFraction(for: count))
      let minWidth = max(floor, pair ? min(150, available / 2) : 180)
      let widths = displayedWidths(preferred, minimum: minWidth)
      ScrollViewReader { scroll in
        ScrollView(.horizontal) {
          HStack(spacing: 0) {
            ForEach(split.tabs, id: \.self) { id in
              if let index = split.tabs.firstIndex(of: id) {
                pane(id, index).frame(width: widths[index]).id(id)
                if index + 1 < count {
                  let next = split.tabs[index + 1]
                  let combined = preferred[index] + preferred[index + 1]
                  let maximum = max(minWidth, combined - minWidth)
                  ResizeHandle(width: widths[index], limits: minWidth...maximum,
                               label: pair ? "Split divider" : "Divider between panes \(index + 1) and \(index + 2)",
                               identifier: pair ? "split-divider" : "split-divider-\(index + 1)",
                               help: "Drag to resize the two adjacent panes. Double-click for equal widths.",
                               resetWidth: combined / 2, step: available * 0.05, percentageOf: available,
                               percentageLabel: pair ? "Left pane" : "Pane \(index + 1)") { proposed, commit in
                    let width = min(max(proposed, minWidth), maximum)
                    if commit {
                      drag = nil
                      if abs(width - effective(preferred[index], upper: maximum, minimum: minWidth)) > 0.01 {
                        resize(id, Double(width / available))
                      }
                    } else {
                      drag = Drag(left: id, right: next, width: width)
                    }
                  }
                  .frame(width: SidebarWidth.handle)
                }
              }
            }
          }
          .frame(height: geometry.size.height)
        }
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .onChange(of: selected, initial: true) { if let selected { scroll.scrollTo(selected) } }
        .onChange(of: split.tabs) {
          drag = nil
          if let selected { scroll.scrollTo(selected) }
        }
        .onChange(of: geometry.size.width) { if let selected { scroll.scrollTo(selected) } }
      }
    }
  }

  private func effective(_ width: CGFloat, upper: CGFloat, minimum: CGFloat) -> CGFloat {
    min(max(width, minimum), upper)
  }

  private func displayedWidths(_ preferred: [CGFloat], minimum: CGFloat) -> [CGFloat] {
    var widths = preferred
    if widths.count == 2 {
      widths[0] = effective(widths[0], upper: max(minimum, preferred[0] + preferred[1] - minimum), minimum: minimum)
      widths[1] = preferred[0] + preferred[1] - widths[0]
    }
    if let drag, let i = split.tabs.firstIndex(of: drag.left),
      i + 1 < widths.count, split.tabs[i + 1] == drag.right
    {
      let combined = preferred[i] + preferred[i + 1]
      widths[i] = effective(drag.width, upper: max(minimum, combined - minimum), minimum: minimum)
      widths[i + 1] = combined - widths[i]
    }
    return widths
  }
}
