// SPDX-License-Identifier: MPL-2.0
import SwiftUI

enum SidebarWidth {
  static let standard: CGFloat = 222
  static let minimum: CGFloat = 190
  static let maximum: CGFloat = 440
  static let handle: CGFloat = 9

  static func limits(in window: CGFloat) -> ClosedRange<CGFloat> {
    minimum...max(minimum, min(maximum, window - handle - 400))
  }

  static func fit(_ width: CGFloat, to limits: ClosedRange<CGFloat>) -> CGFloat {
    min(max(width.isFinite ? width : standard, limits.lowerBound), limits.upperBound)
  }
}

/// Keeps the saved preference independent of temporary window constraints.
struct WorkspaceSplitView<Sidebar: View, Content: View>: View {
  let hasRail: Bool
  let autoHide: Bool
  @Binding var revealed: Bool
  let keepsRailOpen: Bool
  let revealWithKeyboard: () -> Void
  @ViewBuilder let sidebar: Sidebar
  @ViewBuilder let content: Content
  @AppStorage("workspace-sidebar-width") private var preferredWidth = Double(SidebarWidth.standard)
  @State private var draggingWidth: CGFloat?
  @State private var pointerInRail = false

  var body: some View {
    GeometryReader { geometry in
      let limits = SidebarWidth.limits(in: geometry.size.width)
      let base = SidebarWidth.fit(preferredWidth, to: limits)
      let width = SidebarWidth.fit(draggingWidth ?? base, to: limits)
      ZStack(alignment: .leading) {
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.leading, hasRail && !autoHide ? width + SidebarWidth.handle : 0)
        if hasRail {
          if !autoHide || revealed {
            HStack(spacing: 0) {
              sidebar.frame(width: width)
              ResizeHandle(width: width, limits: limits) { proposed, commit in
                let fitted = SidebarWidth.fit(proposed, to: limits)
                draggingWidth = commit ? nil : fitted
                if commit && fitted != base { preferredWidth = fitted }
              }
              .frame(width: SidebarWidth.handle)
            }
            .background(.background)
            .onHover { inside in
              pointerInRail = inside
              if autoHide && !inside && !keepsRailOpen { revealed = false }
            }
          } else {
            Button(action: revealWithKeyboard) {
              Rectangle().fill(.clear).frame(width: SidebarWidth.handle)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Reveal Tab Rail")
            .accessibilityLabel("Reveal Tab Rail")
            .accessibilityIdentifier("reveal-rail")
            .onHover { if $0 { revealed = true } }
          }
        }
      }
      .onChange(of: keepsRailOpen) {
        if autoHide && !keepsRailOpen && !pointerInRail { revealed = false }
      }
    }
  }
}

private struct ResizeHandle: NSViewRepresentable {
  let width: CGFloat
  let limits: ClosedRange<CGFloat>
  let resize: (CGFloat, Bool) -> Void

  func makeNSView(context: Context) -> Handle {
    let view = Handle()
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.splitter)
    view.setAccessibilityOrientation(.vertical)
    view.setAccessibilityLabel("Sidebar width")
    view.setAccessibilityIdentifier("sidebar-width")
    view.toolTip = "Drag to resize the sidebar. Double-click to reset."
    return view
  }

  func updateNSView(_ view: Handle, context: Context) {
    view.width = width
    view.resize = resize
    view.setAccessibilityValue(width)
    view.setAccessibilityValueDescription("\(Int(width)) points")
    view.setAccessibilityMinValue(limits.lowerBound)
    view.setAccessibilityMaxValue(limits.upperBound)
  }

  final class Handle: NSView {
    var width: CGFloat = SidebarWidth.standard
    var resize: ((CGFloat, Bool) -> Void)?
    private var dragStart: (x: CGFloat, width: CGFloat)?

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
      NSColor.separatorColor.setFill()
      NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
      let grip = NSRect(x: bounds.midX - 1.5, y: bounds.midY - 14, width: 3, height: 28)
      let focused = window?.firstResponder === self
      (focused ? NSColor.keyboardFocusIndicatorColor : .tertiaryLabelColor).setFill()
      NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func becomeFirstResponder() -> Bool {
      needsDisplay = true
      return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
      needsDisplay = true
      return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      if event.clickCount == 2 {
        dragStart = nil
        resize?(SidebarWidth.standard, true)
      } else {
        dragStart = (event.locationInWindow.x, width)
      }
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start = dragStart else { return }
      resize?(start.width + event.locationInWindow.x - start.x, false)
    }

    override func mouseUp(with event: NSEvent) {
      guard let start = dragStart else { return }
      dragStart = nil
      resize?(start.width + event.locationInWindow.x - start.x, true)
    }

    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
      else { return super.keyDown(with: event) }
      switch event.specialKey {
      case .leftArrow: _ = accessibilityPerformDecrement()
      case .rightArrow: _ = accessibilityPerformIncrement()
      default: super.keyDown(with: event)
      }
    }

    override func accessibilityPerformIncrement() -> Bool {
      resize?(width + 16, true)
      return true
    }

    override func accessibilityPerformDecrement() -> Bool {
      resize?(width - 16, true)
      return true
    }
  }
}
