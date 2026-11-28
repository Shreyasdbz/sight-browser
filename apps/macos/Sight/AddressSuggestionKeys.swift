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
