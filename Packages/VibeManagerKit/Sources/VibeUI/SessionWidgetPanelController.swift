import AppKit
import SwiftUI
import VibeDomain

/// A widget's floating window — the notes' (#578), the aside's (#677): a utility panel above the
/// application's windows, moved and resized as any window. It hides while another application is in
/// front, like every panel.
final class SessionWidgetPanel: NSPanel {
  init(identifier: String) {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
      styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
    level = .floating
    hidesOnDeactivate = true
    // Typed into: it takes the keyboard on a click, not only when a field asks for it.
    becomesKeyOnlyIfNeeded = false
    isReleasedWhenClosed = false
    minSize = NSSize(width: 260, height: 220)
    collectionBehavior = [.fullScreenAuxiliary]
    isExcludedFromWindowsMenu = true
    setAccessibilityIdentifier(identifier)
  }

  // The workspace window stays the main one: its menus and ⇧⌘W still talk to the session.
  override var canBecomeMain: Bool { false }

  /// Escape leaves it on screen: only its button and ⌘W close it, and put the widget back under the
  /// toolbar's.
  override func cancelOperation(_ sender: Any?) {}
}

/// Puts on screen what `SessionWidgetPresentation.active` says, and nothing else: the popover under
/// the toolbar's button or the floating panel, for one session.
///
/// Both are AppKit's, owned here rather than by SwiftUI bindings, so that a change is one
/// synchronous step: the window showing the previous request closes and lets go of its editor,
/// then a new one opens on the next request's session. Each window is built for one session and
/// never retargeted — its title and its document are that session's for as long as it is open;
/// the panel following the selection is a new panel, at the same place.
///
/// The panel's place and size are AppKit's to keep, under its frame name: the user finds it where
/// they left it, from one launch to the next.
@MainActor
public class SessionWidgetPanelController: NSObject, NSWindowDelegate {
  /// Where AppKit keeps the panel's place. A name a test gives its own controller: AppKit lends a
  /// name to one window at a time, and tests run side by side.
  let frameName: String

  let model: AppModel
  private let presentation: SessionWidgetPresentation
  /// What the windows' accessibility identifiers start with, for the UI tests.
  private let identifier: String
  private(set) var panel: SessionWidgetPanel?
  /// Under the toolbar's button, as the simulators' list.
  let toolbarPopover = ToolbarPopover()
  var popover: NSPopover? { toolbarPopover.popover }
  /// The widget pulled off its button or its popover's header.
  let tearOff = WidgetTearOff()
  /// Where the panel about to open goes: under the pointer that pulled it off.
  private var tornOffFrame: ((SessionWidgetPanel) -> NSRect)?
  /// The pointer in the panel being pulled, from its top left.
  private var grip = CGSize.zero
  /// The request the window on screen shows; `nil` with nothing on screen, including a popover
  /// waiting for the toolbar's button to be back in the toolbar.
  private(set) var displayed: SessionWidgetPresentation.Request?
  /// Puts the panel on screen, with the keyboard or without. Tests keep it off the screen and read
  /// the panel instead.
  var showPanel: (SessionWidgetPanel, Bool) -> Void = { panel, takesKeyboard in
    if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
  }

  init(
    model: AppModel, presentation: SessionWidgetPresentation, identifier: String, frameName: String
  ) {
    self.model = model
    self.presentation = presentation
    self.identifier = identifier
    self.frameName = frameName
    super.init()
    presentation.returnFromPanel = { [weak self] in self?.returnKeyboard() }
    presentation.focusPanel = { [weak self] in
      guard let panel = self?.panel, panel.isVisible, !panel.isKeyWindow else { return }
      panel.makeKey()
    }
    presentation.changed = { [weak self] in self?.update() }
    presentation.pressEndsClosingClick = { [weak self] in
      self?.toolbarPopover.pressEndsClosingClick() ?? false
    }
    toolbarPopover.identifier = "\(identifier)-popover"
    // A click elsewhere, or Escape outside the editor.
    toolbarPopover.didClose = { [weak self] in
      guard let self, let request = self.displayed else { return }
      self.presentation.dismiss(request.id)
    }
    connectTearOff()
    update()
  }

  /// What the popover holds, the panel, and the panel's title bar: each widget's own.
  func popoverContent(for session: WorkSession) -> AnyView { AnyView(EmptyView()) }
  func panelContent(for session: WorkSession, retitle: @escaping (String) -> Void) -> AnyView {
    AnyView(EmptyView())
  }
  var reattachButton: AnyView { AnyView(EmptyView()) }
  func title(of name: String) -> String { name }
  /// Whether the selected session has the widget.
  var isOffered: Bool { false }
  /// Detach to a Floating Window.
  func detach() {}

  // MARK: Pulled off the toolbar

  private func connectTearOff() {
    tearOff.button = { [weak self] in self?.presentation.anchor }
    tearOff.header = { [weak self] in
      self?.presentation.isPopoverShown == true ? self?.presentation.header : nil
    }
    tearOff.began = { [weak self] in self?.tear(from: $0, at: $1) ?? false }
    tearOff.moved = { [weak self] in self?.pull(to: $0) }
    tearOff.ended = { [weak self] in
      guard let self else { return }
      self.panel?.saveFrame(usingName: self.frameName)
      self.presentation.tornOff()
    }
    tearOff.start()
  }

  /// The floating window, under the pointer: the popover's size where its header was held, the size
  /// it was left at otherwise.
  private func tear(from source: WidgetTearOff.Source, at pointer: NSPoint) -> Bool {
    let canTear =
      switch source {
      case .button: presentation.isShown || isOffered
      // It may have closed since the press.
      case .header: presentation.isPopoverShown
      }
    guard canTear else { return false }
    // The press that pulls the widget off is not a click on its button, wherever it ends.
    presentation.tearing()
    var content: NSRect?
    if source == .header, let view = popover?.contentViewController?.view, let window = view.window
    {
      content = window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    tornOffFrame = { panel in
      var frame = panel.frame
      if let content {
        frame.size = panel.frameRect(forContentRect: content).size
      }
      let held = content.map { pointer.x - $0.minX } ?? frame.width / 2
      frame.origin.x = pointer.x - min(max(held, 0), frame.width)
      // In its title bar.
      frame.origin.y = pointer.y + 12 - frame.height
      return frame
    }
    let shown = panel
    detach()
    tornOffFrame = nil
    guard let panel else {
      presentation.tornOff()
      return false
    }
    // Already floating, it comes under the pointer.
    if panel === shown {
      panel.setFrameOrigin(
        NSPoint(x: pointer.x - panel.frame.width / 2, y: pointer.y + 12 - panel.frame.height))
    }
    grip = CGSize(
      width: pointer.x - panel.frame.minX, height: panel.frame.maxY - pointer.y)
    return true
  }

  private func pull(to pointer: NSPoint) {
    guard let panel else { return }
    var top = pointer.y + grip.height
    // Its title bar stays under the menu bar.
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
      top = min(top, screen.visibleFrame.maxY)
    }
    panel.setFrameTopLeftPoint(NSPoint(x: pointer.x - grip.width, y: top))
  }

  private func update() {
    let request = presentation.active
    guard request != displayed else { return }
    let wasKey = panel?.isKeyWindow == true
    // Put away, the popover fades as the simulators' does; replaced, it goes at once.
    // At once too when its button left the toolbar.
    let button = toolbarPopover.anchor
    closeCurrent(animated: request == nil && (button == nil || button?.window != nil))
    guard let request,
      let session = model.sessions.first(where: { $0.id == request.sessionID })
    else { return }
    switch request.placement {
    case .panel:
      displayed = request
      let panel = makePanel(session: session)
      self.panel = panel
      if let tornOffFrame { panel.setFrame(tornOffFrame(panel), display: false) }
      showPanel(panel, request.activates || wasKey)
    case .popover:
      toolbarPopover.anchor = presentation.anchor
      displayed = request
      if !toolbarPopover.show(
        popoverContent(for: session),
        sizing: ToolbarPopover.Sizing(size: presentation.popoverSize) { [weak presentation] in
          presentation?.keepPopoverSize($0)
        })
      {
        displayed = nil
      }
    }
  }

  /// The workspace window's content, for a popover whose button is in no window. Tests give
  /// their own.
  var workspaceContent: () -> NSView? {
    get { toolbarPopover.fallbackView }
    set { toolbarPopover.fallbackView = newValue }
  }

  /// Closes whatever is on screen and destroys its editor: hidden but alive, an editor would still
  /// answer focus requests, and bring its window back.
  private func closeCurrent(animated: Bool) {
    displayed = nil
    toolbarPopover.close(animated: animated)
    if let panel {
      self.panel = nil
      panel.delegate = nil
      if panel.isKeyWindow { returnKeyboard() }
      // Its place written, and its name given up: the window kept alive below would still hold
      // it, and AppKit gives a name to one window at a time — the replacement would open where
      // the first panel was, and never write where it is moved to.
      panel.saveFrame(usingName: frameName)
      panel.setFrameAutosaveName("")
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
      // The Reattach button, in the panel's title bar, closing its own window.
      DispatchQueue.main.async { withExtendedLifetime(panel) {} }
    }
  }

  /// The panel and everything in it, never shown here: tests read it without a window on screen.
  func makePanel(session: WorkSession) -> SessionWidgetPanel {
    let panel = SessionWidgetPanel(identifier: "\(identifier)-panel")
    panel.delegate = self
    panel.contentView = NSHostingView(
      rootView: panelContent(for: session) { [weak self, weak panel] name in
        guard let self else { return }
        panel?.title = self.title(of: name)
      })
    let accessory = NSTitlebarAccessoryViewController()
    let button = NSHostingView(rootView: reattachButton)
    button.frame.size = button.fittingSize
    accessory.view = button
    accessory.layoutAttribute = .trailing
    panel.addTitlebarAccessoryViewController(accessory)
    panel.title = title(of: session.name)
    if !panel.setFrameUsingName(frameName) {
      place(panel)
    }
    panel.setFrameAutosaveName(frameName)
    return panel
  }

  /// The first time: at the top right of the workspace window, over the conversation.
  private func place(_ panel: SessionWidgetPanel) {
    guard let main = NSApp.mainWindow else {
      panel.center()
      return
    }
    let size = panel.frame.size
    panel.setFrameOrigin(
      NSPoint(x: main.frame.maxX - size.width - 24, y: main.frame.maxY - size.height - 72))
  }

  /// The workspace window takes the keyboard back: Escape in the panel's editor, a second Edit
  /// Notes, the panel put away.
  private func returnKeyboard() {
    let workspace = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
    workspace?.makeKeyAndOrderFront(nil)
  }

  // MARK: NSWindowDelegate

  /// Its own button, or ⌘W.
  public func windowWillClose(_ notification: Notification) {
    guard let closing = notification.object as? NSWindow, closing === panel,
      let request = displayed
    else { return }
    // Already closing: `closeCurrent` must not close it again from its own delegate.
    closing.delegate = nil
    closing.contentView = nil
    panel = nil
    displayed = nil
    presentation.panelClosed(request.id)
  }

  public func windowDidBecomeKey(_ notification: Notification) {
    if notification.object as? NSWindow === panel { presentation.isPanelKey = true }
  }

  public func windowDidResignKey(_ notification: Notification) {
    if notification.object as? NSWindow === panel { presentation.isPanelKey = false }
  }
}
