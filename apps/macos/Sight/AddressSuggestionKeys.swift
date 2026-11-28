// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// A field editor consumes arrow keys before SwiftUI's onKeyPress. Intercept only
/// suggestion commands while this field has matches, leaving IME input and chords alone.
struct AddressSuggestionKeys: NSViewRepresentable {
  enum Command {
    case next
    case previous
    case dismiss
    case accept
  }
  let perform: (Command) -> Bool

  func makeNSView(context: Context) -> Observer { Observer() }

  func updateNSView(_ view: Observer, context: Context) { view.perform = perform }

  final class Observer: NSView {
    var perform: ((Command) -> Bool)?
    private var monitor: Any?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      guard let newWindow else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
        [weak self, weak newWindow] event in
        guard let self, let newWindow, event.window === newWindow,
          let editor = newWindow.firstResponder as? NSTextView, editor.isFieldEditor,
          !editor.hasMarkedText(),
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return event }
        let command: Command
        switch event.specialKey {
        case .downArrow: command = .next
        case .upArrow: command = .previous
        default:
          switch event.charactersIgnoringModifiers {
          case "\u{1b}": command = .dismiss
          case "\r", "\u{3}": command = .accept
          default: return event
          }
        }
        return self.perform?(command) == true ? nil : event
      }
    }
  }
}

/// A menu can restore its previous responder after SwiftUI has mounted the
/// overlay. Target the actual editor when the field attaches and tracking ends.
struct OverlayAddressField: NSViewRepresentable {
  @Binding var text: String
  let focusRequest: Int
  let initialSelection: NSRange?
  let submit: () -> Void

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.delegate = field
    field.target = field
    field.action = #selector(Field.accept)
    field.placeholderString = "Address or search"
    field.setAccessibilityLabel("Address or search")
    field.setAccessibilityIdentifier("address")
    field.bezelStyle = .roundedBezel
    field.cell?.sendsActionOnEndEditing = false
    field.lineBreakMode = .byTruncatingTail
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    field.edited = { text = $0 }
    field.submit = submit
    if field.stringValue != text { field.stringValue = text }
    if field.request != focusRequest {
      let alreadyMounted = field.request != nil
      field.transferredSelection = alreadyMounted ? nil : initialSelection
      field.request = focusRequest
      field.scheduleFocus(selectAll: alreadyMounted)
    }
  }

  final class Field: NSTextField, NSTextFieldDelegate {
    var request: Int?
    var transferredSelection: NSRange?
    var edited: ((String) -> Void)?
    var submit: (() -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
      NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
      if let window {
        NotificationCenter.default.addObserver(
          self, selector: #selector(resumeFocus), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(
          self, selector: #selector(resumeFocus), name: NSMenu.didEndTrackingNotification, object: nil)
        scheduleFocus()
      }
    }

    @objc private func resumeFocus() { scheduleFocus() }

    func scheduleFocus(selectAll: Bool = false) {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window, window.isKeyWindow, window.attachedSheet == nil,
          !isHiddenOrHasHiddenAncestor else { return }
        if currentEditor() == nil { window.makeFirstResponder(self) }
        guard let editor = currentEditor() else { return }
        if selectAll {
          editor.selectAll(nil)
        } else if let range = transferredSelection {
          let end = editor.string.utf16.count
          if range.location <= end && range.length <= end - range.location { editor.selectedRange = range }
          transferredSelection = nil
        }
      }
    }

    @objc func accept() { submit?() }
    func controlTextDidChange(_ note: Notification) { edited?(stringValue) }
  }
}
