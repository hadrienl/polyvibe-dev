import AppKit
import Foundation
import SwiftUI
import Testing
import VibeApplication

@testable import VibeUI

/// Dragging an edge of a toolbar popover, as AppKit moves it.
@MainActor
@Suite("Resizing a toolbar popover")
struct PopoverResizeTests {
  /// Centered under its button, and held within the screen.
  @MainActor
  private final class Popover {
    var size = CGSize(width: 400, height: 440)
    let button: CGFloat
    let screen: CGFloat = 2000
    let top: CGFloat = 1200

    init(button: CGFloat) { self.button = button }

    var frame: NSRect {
      let x = min(max(button - size.width / 2, 0), screen - size.width)
      return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }

    func drag(_ edge: PopoverEdge, to mouse: NSPoint) {
      PopoverResize.drag(
        edge, to: mouse, room: CGSize(width: 1800, height: 1000), size: { self.size },
        frame: { self.frame }, apply: { self.size = $0 })
    }
  }

  @Test("Centered, either side follows the pointer, the other mirrors it")
  func centered() {
    let popover = Popover(button: 1000)
    popover.drag(.left, to: NSPoint(x: 750, y: 900))
    #expect(popover.frame.minX == 750)
    #expect(popover.frame.maxX == 1250)
    popover.drag(.right, to: NSPoint(x: 1200, y: 900))
    #expect(popover.frame.maxX == 1200)
    #expect(popover.size.height == 440)
  }

  @Test("Against the screen, the free side follows and the held one does nothing")
  func held() {
    let popover = Popover(button: 1950)
    popover.drag(.left, to: NSPoint(x: 1500, y: 900))
    #expect(popover.frame.minX == 1500)
    #expect(popover.frame.maxX == 2000)
    popover.drag(.right, to: NSPoint(x: 2100, y: 900))
    #expect(popover.size.width == 500)
  }

  @Test("Reaching the edge of the screen, or leaving it, it does not leap")
  func crossing() {
    let reaching = Popover(button: 1799)
    reaching.drag(.right, to: NSPoint(x: 2013, y: 900))
    #expect(reaching.frame.maxX == 2000)
    #expect(reaching.size.width <= 430)

    let leaving = Popover(button: 1800)
    leaving.size.width = 420
    for _ in 0..<3 { leaving.drag(.right, to: NSPoint(x: 1970, y: 900)) }
    #expect(leaving.frame.maxX == 1970)
    #expect(leaving.size.width == 340)
  }

  @Test("A corner moves both, the top staying under the button")
  func corner() {
    let popover = Popover(button: 1000)
    popover.drag(.bottomRight, to: NSPoint(x: 1300, y: 600))
    #expect(popover.frame == NSRect(x: 700, y: 600, width: 600, height: 600))
  }

  @Test("It goes no smaller than its minimum, no larger than its room")
  func bounds() {
    let popover = Popover(button: 1000)
    popover.drag(.bottomLeft, to: NSPoint(x: 990, y: 1190))
    #expect(popover.size == PopoverResize.minimum)
    popover.drag(.bottom, to: NSPoint(x: 1000, y: -500))
    #expect(popover.size.height == 1000)
  }

  @Test("A popover opens at the size kept, with its edges over its content")
  func opens() throws {
    _ = NSApplication.shared
    let popover = NSPopover()
    var kept: [CGSize] = []
    let controller = ResizablePopoverController(
      Text(verbatim: "Content"), in: popover, size: CGSize(width: 520, height: 4000),
      room: { CGSize(width: 1800, height: 900) }, didResize: { kept.append($0) })
    popover.contentViewController = controller
    #expect(popover.contentSize == CGSize(width: 520, height: 900))
    let view = controller.view
    view.setFrameSize(NSSize(width: 600, height: 500))
    #expect(view.subviews.count == 1 + PopoverEdge.allCases.count)
    #expect(view.subviews.first?.frame == view.bounds)
    for edge in PopoverEdge.allCases {
      let frame = edge.frame(in: view.bounds)
      #expect(view.hitTest(NSPoint(x: frame.midX, y: frame.midY)) !== view.subviews.first)
      #expect(view.subviews.contains { $0.frame == frame })
    }
    #expect(kept.isEmpty)
    // Cut to the room here: a side dragged keeps the height wanted.
    popover.contentSize = CGSize(width: 560, height: 900)
    controller.endDrag(.left)
    #expect(kept == [CGSize(width: 560, height: 4000)])
    controller.endDrag(.bottom)
    #expect(kept.last == CGSize(width: 560, height: 900))
  }
}

extension PopoverResizeTests {
  @Test("The notes and the aside each keep their own size")
  func keptApart() async {
    let model = AppModel(repository: WorkspaceRepository(sessions: []))
    model.asidePresentation.keepPopoverSize(CGSize(width: 600, height: 700))
    #expect(model.asidePresentation.popoverSize == CGSize(width: 600, height: 700))
    #expect(model.notesPresentation.popoverSize == CGSize(width: 380, height: 440))
  }
}
