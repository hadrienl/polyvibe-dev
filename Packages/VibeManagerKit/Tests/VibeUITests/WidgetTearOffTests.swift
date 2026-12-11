import AppKit
import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation
@testable import VibeUI

/// Pulling a widget off its toolbar button or its popover's header, in windows never shown.
@MainActor
@Suite("Pulling a widget off the toolbar", .serialized, .timeLimit(.minutes(1)))
struct WidgetTearOffTests {
  @MainActor
  private final class Pointer {
    let tearOff = WidgetTearOff()
    let window: NSWindow
    let button = NSView(frame: NSRect(x: 100, y: 10, width: 28, height: 28))
    let header = NSView(frame: NSRect(x: 0, y: 100, width: 300, height: 30))
    var place = NSPoint.zero
    var isPressed = true
    var began: [WidgetTearOff.Source] = []
    var moved: [NSPoint] = []
    var ended = 0
    var accepts = true

    init() {
      _ = NSApplication.shared
      window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView?.addSubview(button)
      window.contentView?.addSubview(header)
      tearOff.follows = false
      tearOff.button = { [unowned self] in self.button }
      tearOff.header = { [unowned self] in self.header }
      tearOff.pointer = { [unowned self] in self.place }
      tearOff.isPressed = { [unowned self] in self.isPressed }
      tearOff.began = { [unowned self] source, _ in
        self.began.append(source)
        return self.accepts
      }
      tearOff.moved = { [unowned self] in self.moved.append($0) }
      tearOff.ended = { [unowned self] in self.ended += 1 }
    }

    func press(_ x: CGFloat, _ y: CGFloat) {
      let location = NSPoint(x: x, y: y)
      place = window.convertPoint(toScreen: location)
      tearOff.pressed(at: location, in: window)
    }

    func drag(by x: CGFloat, _ y: CGFloat) {
      place = NSPoint(x: place.x + x, y: place.y + y)
      tearOff.follow()
    }

    func release() {
      isPressed = false
      tearOff.follow()
    }
  }

  @Test("From the header, past a click's wobble, then it follows until it is let go")
  func header() {
    let pointer = Pointer()
    pointer.press(60, 115)
    pointer.drag(by: 3, 3)
    #expect(pointer.began.isEmpty)
    pointer.drag(by: 10, -10)
    #expect(pointer.began == [.header])
    pointer.drag(by: 50, 0)
    #expect(pointer.moved == [pointer.place])
    pointer.release()
    #expect(pointer.ended == 1)
    pointer.isPressed = true
    pointer.drag(by: 50, 0)
    #expect(pointer.moved.count == 1)
  }

  @Test("From the button, once out of it; a click, and a drag within it, pull nothing")
  func button() {
    let pointer = Pointer()
    pointer.press(114, 24)
    pointer.drag(by: 12, 0)
    #expect(pointer.began.isEmpty)
    pointer.release()
    #expect(pointer.ended == 0)
    pointer.isPressed = true
    pointer.press(114, 24)
    pointer.drag(by: 0, -60)
    #expect(pointer.began == [.button])
  }

  @Test("Elsewhere, on the edge that resizes, or refused, nothing follows")
  func nothing() {
    let pointer = Pointer()
    pointer.press(350, 60)
    pointer.drag(by: 100, 100)
    pointer.press(2, 115)
    pointer.drag(by: 100, 100)
    #expect(pointer.began.isEmpty)
    pointer.accepts = false
    pointer.press(60, 115)
    pointer.drag(by: 100, 100)
    pointer.drag(by: 10, 10)
    #expect(pointer.began == [.header])
    #expect(pointer.moved.isEmpty)
  }

  @Test(
    "Pulled off its button, the widget floats under the pointer, is kept there, and the press does nothing more"
  )
  func floats() async throws {
    _ = NSApplication.shared
    let session = WorkSession(name: "One", status: .closed)
    let model = AppModel(
      repository: WorkspaceRepository(sessions: [session]),
      notesStore: InMemorySessionNotesStore())
    await model.load()
    model.select(session.id)
    let controller = NotesPanelController(model: model, frameName: "VibeNotesPanel-\(UUID())")
    var shown: [NSRect] = []
    controller.showPanel = { panel, _ in shown.append(panel.frame) }
    controller.tearOff.follows = false
    defer {
      controller.panel?.close()
      UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(controller.frameName)")
    }

    #expect(controller.tearOff.began(.button, NSPoint(x: 600, y: 500)))
    let panel = try #require(controller.panel)
    #expect(model.notesPresentation.placement == .panel)
    // Where the pointer is, before it is on screen.
    #expect(shown == [panel.frame])
    #expect(abs(panel.frame.midX - 600) <= 1)
    #expect(panel.frame.maxY == 512)
    controller.tearOff.moved(NSPoint(x: 650, y: 450))
    #expect(abs(panel.frame.midX - 650) <= 1)
    #expect(panel.frame.maxY == 462)

    model.toggleNotes()
    #expect(model.notesPresentation.isPanelShown)
    controller.tearOff.ended()
    while model.notesPresentation.ignoresPress { await Task.yield() }
    model.toggleNotes()
    #expect(!model.notesPresentation.isShown)
  }

  @Test("A popover closed since its header was pressed is not pulled off; Escape leaves the panel")
  func closedMeanwhile() async throws {
    _ = NSApplication.shared
    let session = WorkSession(name: "One", status: .closed)
    let model = AppModel(
      repository: WorkspaceRepository(sessions: [session]),
      notesStore: InMemorySessionNotesStore())
    await model.load()
    model.select(session.id)
    let controller = NotesPanelController(model: model, frameName: "VibeNotesPanel-\(UUID())")
    controller.showPanel = { _, _ in }
    defer {
      controller.panel?.close()
      UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(controller.frameName)")
    }
    #expect(!controller.tearOff.began(.header, .zero))
    #expect(controller.panel == nil)

    model.detachNotes()
    let panel = try #require(controller.panel)
    panel.cancelOperation(nil)
    #expect(model.notesPresentation.isPanelShown)
    #expect(model.notesPresentation.placement == .panel)
  }

  @Test("The simulators' floating window is the same one whichever the session")
  func devicesStay() {
    let layout = AppModel(repository: WorkspaceRepository(sessions: [])).layout
    let presentation = DevicesPresentation(layout: layout)
    let first = SessionID()
    let second = SessionID()
    presentation.show(for: first, placement: .panel)
    let shown = presentation.active
    presentation.selectionChanged(to: second)
    #expect(presentation.active == shown)
    presentation.toggle(for: second)
    #expect(!presentation.isShown)
  }

  @Test("A widget the session does not offer is not pulled off")
  func unavailable() async {
    let model = AppModel(repository: WorkspaceRepository(sessions: []))
    await model.load()
    for controller in [
      NotesPanelController(model: model, frameName: UUID().uuidString),
      AsidePanelController(model: model, frameName: UUID().uuidString),
      DevicesPanelController(model: model, frameName: UUID().uuidString),
    ] {
      #expect(!controller.tearOff.began(.button, .zero))
      #expect(controller.panel == nil)
    }
  }
}
