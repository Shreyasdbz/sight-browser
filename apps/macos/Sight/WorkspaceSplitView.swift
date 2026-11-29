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

struct ResizeHandle: NSViewRepresentable {
  let width: CGFloat
  let limits: ClosedRange<CGFloat>
  var label = "Sidebar width"
  var identifier = "sidebar-width"
  var help = "Drag to resize the sidebar. Double-click to reset."
  var resetWidth = SidebarWidth.standard
  var step: CGFloat = 16
  var percentageOf: CGFloat?
  var percentageLabel = "Left pane"
  let resize: (CGFloat, Bool) -> Void

  func makeNSView(context: Context) -> Handle {
    let view = Handle()
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.splitter)
    view.setAccessibilityOrientation(.vertical)
    return view
  }

  func updateNSView(_ view: Handle, context: Context) {
    view.setAccessibilityLabel(label)
    view.setAccessibilityIdentifier(identifier)
    view.toolTip = help
    view.width = width
    view.resize = resize
    view.step = step
    view.resetWidth = resetWidth
    let scale = percentageOf.map { 100 / max(1, $0) } ?? 1
    view.setAccessibilityValue(width * scale)
    let value = Int((width * scale).rounded())
    view.setAccessibilityValueDescription(percentageOf == nil ? "\(value) points" : "\(percentageLabel) \(value) percent")
    view.setAccessibilityMinValue(limits.lowerBound * scale)
    view.setAccessibilityMaxValue(limits.upperBound * scale)
  }

  final class Handle: NSView {
    var width: CGFloat = 0
    var step: CGFloat = 0
    var resetWidth: CGFloat = 0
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
        resize?(resetWidth, true)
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
      resize?(width + step, true)
      return true
    }

    override func accessibilityPerformDecrement() -> Bool {
      resize?(width - step, true)
      return true
    }
  }
}


/// A keyboard reveal needs a real first responder even when Full Keyboard Access is off.
struct RailDismissButton: NSViewRepresentable {
  let takesFocus: Bool
  let action: () -> Void

  final class Button: NSButton {
    var dismiss: (() -> Void)?
    var takesFocus = false
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      requestFocus()
    }

    func requestFocus() {
      guard takesFocus else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.takesFocus, let window = self.window,
          window.makeFirstResponder(self) else { return }
        NSAccessibility.post(element: self, notification: .focusedUIElementChanged)
      }
    }

    @objc func activate() { dismiss?() }
  }

  func makeNSView(context: Context) -> Button {
    let button = Button(title: "Hide Tab Rail", target: nil, action: #selector(Button.activate))
    button.target = button
    button.bezelStyle = .rounded
    button.setAccessibilityIdentifier("hide-rail")
    return button
  }

  func updateNSView(_ button: Button, context: Context) {
    button.dismiss = action
    if button.takesFocus != takesFocus {
      button.takesFocus = takesFocus
      button.requestFocus()
    }
  }
}
