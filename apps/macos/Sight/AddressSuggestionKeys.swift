// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// A field editor consumes arrow keys before SwiftUI's onKeyPress. Intercept only
/// suggestion commands while this field has matches, leaving IME input and chords alone.
struct AddressSuggestionKeys: NSViewRepresentable {
  enum Command { case next, previous, dismiss }
  let perform: (Command) -> Void

  func makeNSView(context: Context) -> Observer { Observer() }

  func updateNSView(_ view: Observer, context: Context) { view.perform = perform }

  final class Observer: NSView {
    var perform: ((Command) -> Void)?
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
        switch event.specialKey {
        case .downArrow: self.perform?(.next)
        case .upArrow: self.perform?(.previous)
        default:
          guard event.charactersIgnoringModifiers == "\u{1b}" else { return event }
          self.perform?(.dismiss)
        }
        return nil
      }
    }
  }
}
