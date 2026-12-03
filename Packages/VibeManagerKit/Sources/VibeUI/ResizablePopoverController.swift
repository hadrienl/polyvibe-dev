import AppKit
import SwiftUI

/// The content of a toolbar popover the user resizes from its edges, as a window: NSPopover gives
/// none of its own. The top edge stays under the button.
@MainActor
final class ResizablePopoverController: NSViewController {
  /// Called once the edge is let go, with the size it was left at.
  private let didResize: (CGSize) -> Void
  /// The most room the popover has where it opens.
  private let room: () -> CGSize
  private let host: NSHostingController<AnyView>
  private weak var popover: NSPopover?
  /// The size the user wants, whatever the room here.
  private var kept: CGSize

  init(
    _ content: some View, in popover: NSPopover, size: CGSize, room: @escaping () -> CGSize,
    didResize: @escaping (CGSize) -> Void
  ) {
    self.popover = popover
    kept = size
    self.room = room
    self.didResize = didResize
    host = NSHostingController(
      rootView: AnyView(content.frame(maxWidth: .infinity, maxHeight: .infinity)))
    // The popover's size is the user's, not the content's.
    host.sizingOptions = []
    super.init(nibName: nil, bundle: nil)
    popover.contentSize = PopoverResize.bounded(size, in: room())
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let view = NSView(frame: NSRect(origin: .zero, size: popover?.contentSize ?? .zero))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.width, .height]
    view.addSubview(host.view)
    for edge in PopoverEdge.allCases {
      let handle = PopoverEdgeView(edge: edge)
      handle.frame = edge.frame(in: view.bounds)
      handle.autoresizingMask = edge.autoresizingMask
      handle.dragged = { [weak self] in self?.drag(edge, to: $0) }
      handle.ended = { [weak self] in self?.endDrag(edge) }
      view.addSubview(handle)
    }
    self.view = view
  }

  /// The content's frame on the screen: the popover moves as it widens.
  private var screenFrame: NSRect {
    guard let window = view.window else { return .zero }
    return window.convertToScreen(view.convert(view.bounds, to: nil))
  }

  private func drag(_ edge: PopoverEdge, to mouse: NSPoint) {
    guard let popover, popover.isShown else { return }
    // Each size is taken at once: animated, the edge would trail behind the pointer.
    popover.animates = false
    PopoverResize.drag(
      edge, to: mouse, room: room(), size: { popover.contentSize },
      frame: { [unowned self] in self.screenFrame }, apply: { popover.contentSize = $0 })
  }

  /// Only what the edge drags is kept: the rest may be cut by the screen it is on.
  func endDrag(_ edge: PopoverEdge) {
    guard let popover else { return }
    popover.animates = true
    if edge.side != nil { kept.width = popover.contentSize.width }
    if edge.movesBottom { kept.height = popover.contentSize.height }
    didResize(kept)
  }
}

/// How a popover follows the edge being dragged.
@MainActor
enum PopoverResize {
  static let minimum = CGSize(width: 260, height: 160)

  static func bounded(_ size: CGSize, in room: CGSize) -> CGSize {
    CGSize(
      width: max(minimum.width, min(size.width, room.width)),
      height: max(minimum.height, min(size.height, room.height)))
  }

  /// AppKit keeps the popover centered under its button, or against the edge of the screen: an edge
  /// moves by half of what the width gains, by all of it, or not at all. What it did says which.
  static func drag(
    _ edge: PopoverEdge, to mouse: NSPoint, room: CGSize, size: @escaping () -> CGSize,
    frame: @escaping () -> NSRect, apply: @escaping (CGSize) -> Void
  ) {
    if edge.movesBottom {
      var next = size()
      next.height = frame().maxY - mouse.y
      apply(bounded(next, in: room))
    }
    guard let side = edge.side else { return }
    let missing = {
      side == .left ? frame().minX - mouse.x : mouse.x - frame().maxX
    }
    let start = size()
    let wanted = missing()
    guard abs(wanted) >= 1 else { return }
    let widen = { (delta: CGFloat) in
      apply(bounded(CGSize(width: start.width + delta, height: start.height), in: room))
    }
    widen(wanted)
    let gained = size().width - start.width
    let moved = wanted - missing()
    guard abs(gained) >= 0.5 else { return }
    // This side is held by the screen: the popover would only grow on the other.
    guard abs(moved) >= 0.5 else { return apply(start) }
    // Between the two, reaching the edge of the screen or leaving it, what it moved says little.
    if abs(missing()) >= 1 { widen(wanted * min(max(gained / moved, 1), 2)) }
  }
}

enum PopoverEdge: CaseIterable {
  case left, right, bottom, bottomLeft, bottomRight

  enum Side { case left, right }

  var side: Side? {
    switch self {
    case .left, .bottomLeft: .left
    case .right, .bottomRight: .right
    case .bottom: nil
    }
  }

  var movesBottom: Bool { self != .left && self != .right }

  private static let thickness: CGFloat = 6
  private static let corner: CGFloat = 14

  func frame(in bounds: NSRect) -> NSRect {
    let side = Self.thickness
    let corner = Self.corner
    return switch self {
    case .left:
      NSRect(x: 0, y: corner, width: side, height: bounds.height - corner)
    case .right:
      NSRect(x: bounds.maxX - side, y: corner, width: side, height: bounds.height - corner)
    case .bottom:
      NSRect(x: corner, y: 0, width: bounds.width - 2 * corner, height: side)
    case .bottomLeft:
      NSRect(x: 0, y: 0, width: corner, height: corner)
    case .bottomRight:
      NSRect(x: bounds.maxX - corner, y: 0, width: corner, height: corner)
    }
  }

  var autoresizingMask: NSView.AutoresizingMask {
    switch self {
    case .left: [.height, .maxXMargin]
    case .right: [.height, .minXMargin]
    case .bottom: [.width, .maxYMargin]
    case .bottomLeft: [.maxXMargin, .maxYMargin]
    case .bottomRight: [.minXMargin, .maxYMargin]
    }
  }

  @MainActor
  var cursor: NSCursor {
    if #available(macOS 15, *) {
      let position: NSCursor.FrameResizePosition =
        switch self {
        case .left: .left
        case .right: .right
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
      return .frameResize(position: position, directions: .all)
    }
    return movesBottom ? .resizeUpDown : .resizeLeftRight
  }
}

private final class PopoverEdgeView: NSView {
  let edge: PopoverEdge
  var dragged: (NSPoint) -> Void = { _ in }
  var ended: () -> Void = {}
  /// Where the pointer took the edge, relative to it: the edge does not jump under the pointer.
  private var grip = NSSize.zero
  private var hasDragged = false

  init(edge: PopoverEdge) {
    self.edge = edge
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: edge.cursor)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    window?.invalidateCursorRects(for: self)
  }

  override func mouseDown(with event: NSEvent) {
    hasDragged = false
    guard let window, let content = superview else { return }
    let frame = window.convertToScreen(content.convert(content.bounds, to: nil))
    let mouse = NSEvent.mouseLocation
    grip = NSSize(
      width: mouse.x - (edge.side == .left ? frame.minX : frame.maxX),
      height: mouse.y - frame.minY)
  }

  override func mouseDragged(with event: NSEvent) {
    hasDragged = true
    // The screen's place: the window moves under the pointer as it widens.
    let mouse = NSEvent.mouseLocation
    dragged(NSPoint(x: mouse.x - grip.width, y: mouse.y - grip.height))
  }

  override func mouseUp(with event: NSEvent) {
    if hasDragged { ended() }
  }
}
