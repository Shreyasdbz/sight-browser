// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarRowPayload: Codable, Equatable, Transferable {
  enum Siblings: Codable, Equatable {
    case tabs, pins(UUID?), groups(UUID?)
  }

  let window: UUID
  let profile: UUID?
  let space: UUID
  let siblings: Siblings
  let row: WorkspaceRow

  func canDrop(onto target: Self) -> Bool {
    window == target.window && profile == target.profile && space == target.space
      && siblings == target.siblings && row != target.row
  }

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: UTType(exportedAs: "com.sightbrowser.workspace-row"))
      .visibility(.ownProcess)
  }
}

/// A pane accepts only the current window's tab drag. The transfer type never leaves Sight.
struct PaneDrop: ViewModifier {
  @Binding var dragged: SidebarRowPayload?
  let accepts: (SidebarRowPayload) -> Bool
  let place: (SidebarRowPayload, Bool) -> Bool
  func body(content: Content) -> some View {
    content.overlay {
      if let item = dragged, accepts(item) {
        PaneDropSurface(item: item) { before in
          defer { dragged = nil }
          return dragged == item && accepts(item) && place(item, before)
        } finished: {
          if dragged == item { dragged = nil }
        }
        .accessibilityHidden(true)
      }
    }
  }
}

/// WebKit handles native drag events before an enclosing SwiftUI drop destination.
/// Install this view only during Sight's row drag and never take ordinary mouse clicks.
private struct PaneDropSurface: NSViewRepresentable {
  let item: SidebarRowPayload
  let place: (Bool) -> Bool
  let finished: () -> Void

  func makeNSView(context: Context) -> Surface { Surface() }

  func updateNSView(_ view: Surface, context: Context) {
    view.item = item
    view.place = place
    view.finished = finished
  }

  final class Surface: NSView {
    static let pasteboardType = NSPasteboard.PasteboardType("com.sightbrowser.workspace-row")
    var item: SidebarRowPayload?
    var place: ((Bool) -> Bool)?
    var finished: (() -> Void)?
    private var sequence: Int?
    private var before: Bool? { didSet { if before != oldValue { needsDisplay = true } } }
    private var mouseMonitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
      mouseMonitor = nil
      guard window != nil else { return }
      registerForDraggedTypes([Self.pasteboardType])
      mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
        // A drag cancelled outside every pane may never deliver draggingEnded here.
        self?.finished?()
        return event
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard NSApp.currentEvent?.type == .leftMouseDragged else { return nil }
      return super.hitTest(point)
    }

    private func accepts(_ sender: NSDraggingInfo) -> Bool {
      guard sender.draggingSource != nil, let item, sender.draggingPasteboard.pasteboardItems?.count == 1,
        let data = sender.draggingPasteboard.data(forType: Self.pasteboardType), data.count <= 4096,
        let source = try? JSONDecoder().decode(SidebarRowPayload.self, from: data)
      else { return false }
      return source == item
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard accepts(sender) else { return [] }
      sequence = sender.draggingSequenceNumber
      return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard sequence == sender.draggingSequenceNumber else { return [] }
      before = convert(sender.draggingLocation, from: nil).x < bounds.midX
      return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
      sequence = nil
      before = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard accepts(sender) else { return false }
      return place?(convert(sender.draggingLocation, from: nil).x < bounds.midX) ?? false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
      sequence = nil
      before = nil
      finished?()
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let before else { return }
      NSColor.controlAccentColor.setFill()
      NSRect(x: before ? 0 : bounds.maxX - 4, y: 0, width: 4, height: bounds.height).fill()
    }
  }
}

struct SidebarRowDrag: ViewModifier {
  let payload: SidebarRowPayload
  @Binding var dragged: SidebarRowPayload?
  @State private var hovered = false
  let reorder: (WorkspaceRow) -> Bool

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      .onDrag {
        dragged = payload
        let provider = NSItemProvider()
        provider.register(payload)
        return provider
      }
      .overlay {
        if hovered && dragged?.canDrop(onto: payload) == true {
          RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .dropDestination(for: SidebarRowPayload.self) { items, _ in
        defer { dragged = nil }
        guard items.count == 1, let item = items.first, item.canDrop(onto: payload) else { return false }
        return reorder(item.row)
      } isTargeted: { hovered = $0 }
  }
}
