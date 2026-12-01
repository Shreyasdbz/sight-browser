// SPDX-License-Identifier: MPL-2.0
import AppKit
import SightCore
import SwiftUI

struct SidebarRowPayload: Equatable {
  enum Siblings: Equatable {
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
}

/// AppKit supplies the source object only for a drag originating in this process.
/// Other apps and web pages see an empty marker without tab, URL or profile data.
final class WorkspaceDragSource: NSView, NSDraggingSource {
  static let marker = NSPasteboard.PasteboardType("com.sightbrowser.workspace-row")
  private(set) var item: SidebarRowPayload?
  private var finish: ((NSRect?) -> Void)?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func begin(_ item: SidebarRowPayload, started: () -> Void, finished: @escaping (NSRect?) -> Void) {
    guard self.item == nil, let window, let event = NSApp.currentEvent,
      event.type == .leftMouseDragged, event.window === window, window.attachedSheet == nil else { return }
    NSLog("SightSplitProbe begin")
    let marker = NSPasteboardItem()
    marker.setData(Data(), forType: Self.marker)
    let drag = NSDraggingItem(pasteboardWriter: marker)
    let point = convert(event.locationInWindow, from: nil)
    let image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
    drag.setDraggingFrame(NSRect(x: point.x - 12, y: point.y - 10, width: 24, height: 20), contents: image)
    self.item = item
    finish = finished
    started()
    beginDraggingSession(with: [drag], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = false
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .withinApplication ? .move : []
  }

  func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
    NSLog("SightSplitProbe end operation=%lu", operation.rawValue)
    let outside = operation.isEmpty && NSEvent.pressedMouseButtons & 1 == 0
      && NSApp.currentEvent?.type == .leftMouseUp
      && !NSApp.orderedWindows.contains { $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(point) }
    let finished = finish
    finish = nil
    item = nil
    let screen = outside ? NSScreen.screens.first { $0.frame.contains(point) } : nil
    let frame = screen.flatMap { screen in
      window.map { Self.tearOffFrame(at: point, size: $0.frame.size, visible: screen.visibleFrame) }
    }
    finished?(frame)
  }

  private static func tearOffFrame(at point: NSPoint, size: NSSize, visible: NSRect) -> NSRect {
    let width = min(size.width, visible.width), height = min(size.height, visible.height)
    // Put the title bar under the pointer while keeping the new window on its display.
    let x = min(max(visible.minX, point.x - 80), visible.maxX - width)
    let y = min(max(visible.minY, point.y + 16 - height), visible.maxY - height)
    return NSRect(x: x, y: y, width: width, height: height)
  }
}

struct RowDragAnchor: NSViewRepresentable {
  final class Handle { weak var source: WorkspaceDragSource? }
  let handle: Handle
  func makeNSView(context: Context) -> WorkspaceDragSource {
    let source = WorkspaceDragSource()
    handle.source = source
    return source
  }
  func updateNSView(_ view: WorkspaceDragSource, context: Context) {}
}

struct SidebarRowDrag: ViewModifier {
  let payload: SidebarRowPayload
  @Binding var dragged: SidebarRowPayload?
  let anchor: RowDragAnchor.Handle
  let started: () -> Void
  let finished: (NSRect?) -> Void
  let reorder: (WorkspaceRow) -> Bool

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      .simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { _ in
        anchor.source?.begin(payload) {
          dragged = payload
          started()
        } finished: { frame in
          dragged = nil
          finished(frame)
        }
      })
      .overlay {
        if let dragged, dragged.canDrop(onto: payload) {
          WorkspaceDropSurface(item: dragged) { _ in reorder(dragged.row) }.accessibilityHidden(true)
        }
      }
  }
}

struct PaneDrop: ViewModifier {
  let dragged: SidebarRowPayload?
  let accepts: (SidebarRowPayload) -> Bool
  let place: (SidebarRowPayload, Bool) -> Bool
  func body(content: Content) -> some View {
    content.overlay {
      if let item = dragged, accepts(item) {
        WorkspaceDropSurface(item: item, marksEdge: true) { before in
          dragged == item && accepts(item) && place(item, before)
        }.accessibilityHidden(true)
      }
    }
  }
}

/// Mount above the native page only during a Sight drag. Regular clicks keep their responder.
struct WorkspaceDropSurface: NSViewRepresentable {
  let item: SidebarRowPayload
  var marksEdge = false
  let place: (Bool) -> Bool

  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) {
    view.item = item
    view.marksEdge = marksEdge
    view.place = place
  }

  final class Surface: NSView {
    var item: SidebarRowPayload?
    var marksEdge = false
    var place: ((Bool) -> Bool)?
    private var before: Bool? { didSet { if before != oldValue { needsDisplay = true } } }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { registerForDraggedTypes([WorkspaceDragSource.marker]) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard NSApp.currentEvent?.type == .leftMouseDragged else { return nil }
      return super.hitTest(point)
    }

    private func accepts(_ sender: NSDraggingInfo) -> Bool {
      guard let source = sender.draggingSource as? WorkspaceDragSource, let item else { return false }
      return source.item == item && window?.attachedSheet == nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard accepts(sender) else { before = nil; return [] }
      before = convert(sender.draggingLocation, from: nil).x < bounds.midX
      return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { before = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard accepts(sender) else { return false }
      let before = convert(sender.draggingLocation, from: nil).x < bounds.midX
      let result = place?(before) ?? false
      NSLog("SightSplitProbe drop pane=%d before=%d placed=%d", marksEdge, before, result)
      return result
    }

    override func draggingEnded(_ sender: NSDraggingInfo) { before = nil }

    override func draw(_ dirtyRect: NSRect) {
      guard let before else { return }
      NSColor.controlAccentColor.set()
      if marksEdge {
        NSRect(x: before ? 0 : bounds.maxX - 4, y: 0, width: 4, height: bounds.height).fill()
      } else {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        outline.lineWidth = 2
        outline.stroke()
      }
    }
  }
}
