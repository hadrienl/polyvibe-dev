#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeApplication
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// Where native terminals are put. An element has one parent, and SwiftCrossUI makes a new slot
  /// each time a view appears: a terminal leaves the slot it was in for the one that shows it.
  @MainActor
  enum TerminalSlots {
    private struct Placed {
      weak var slot: WinUI.ContentControl?
    }
    private static var places: [ObjectIdentifier: Placed] = [:]
    /// What each slot holds.
    private static var contents: [ObjectIdentifier: ObjectIdentifier] = [:]

    static func makeSlot() -> WinUI.ContentControl {
      let slot = WinUI.ContentControl()
      slot.isTabStop = false
      slot.horizontalContentAlignment = .stretch
      slot.verticalContentAlignment = .stretch
      slot.horizontalAlignment = .stretch
      slot.verticalAlignment = .stretch
      return slot
    }

    static func put(_ element: WinUI.FrameworkElement?, in slot: WinUI.ContentControl) {
      let slotID = ObjectIdentifier(slot)
      guard let element else {
        if let held = contents.removeValue(forKey: slotID) { places[held] = nil }
        slot.content = nil
        return
      }
      let id = ObjectIdentifier(element)
      if contents[slotID] == id, places[id]?.slot === slot { return }
      release(id)
      if let held = contents[slotID] { places[held] = nil }
      slot.content = element
      places[id] = Placed(slot: slot)
      contents[slotID] = id
    }

    static func release(_ view: WindowsTerminalView) { release(ObjectIdentifier(view.root)) }

    /// A slot that goes lets go of what it holds.
    static func dismantle(_ slot: WinUI.ContentControl) { put(nil, in: slot) }

    /// Gives the keyboard to a field just made, once it is in the window.
    static func focus(_ field: WinUI.Control) {
      NativeHooks.afterDelay(seconds: 0.05) { _ = try? field.focus(.programmatic) }
    }

    /// Names the button SwiftCrossUI wrapped in containers.
    static func labelButton(_ label: String, in element: WinUI.FrameworkElement) {
      var current = element
      for _ in 0..<8 {
        guard let panel = current as? WinUI.Panel, let children = panel.children,
          children.count > 0, let child = children[0] as? WinUI.FrameworkElement
        else { break }
        current = child
      }
      NativeAccessibility.setLabel(label, of: current)
    }

    private static func release(_ id: ObjectIdentifier) {
      guard let slot = places.removeValue(forKey: id)?.slot else { return }
      contents[ObjectIdentifier(slot)] = nil
      slot.content = nil
    }
  }

  /// A terminal, as large as the place it is given.
  struct TerminalSlot: WinUIElementRepresentable {
    let screen: TerminalsScreen
    let place: TerminalsScreen.SlotPlace

    func makeWinUIElement(context _: Context) -> WinUI.ContentControl { TerminalSlots.makeSlot() }

    func updateWinUIElement(_ slot: WinUI.ContentControl, context: Context) {
      let view = screen.terminal(in: place).flatMap { screen.mount($0) }?.shownView()
      view?.follow(dark: context.environment.colorScheme == .dark)
      TerminalSlots.put(view?.root, in: slot)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.ContentControl, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 200)
    }

    static func dismantleWinUIElement(_ slot: WinUI.ContentControl, coordinator _: Void) {
      MainActor.assumeIsolated { TerminalSlots.dismantle(slot) }
    }
  }

  /// The conversation, or the agent's terminal in its place: the conversation's native view stays
  /// where it is, hidden, with its scroll position.
  struct SessionContent: WinUIElementRepresentable {
    let screen: TerminalsScreen
    let conversation: ConversationScreen

    @MainActor
    final class Coordinator {
      let slot = TerminalSlots.makeSlot()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWinUIElement(context: Context) -> WinUI.Grid {
      let grid = WinUI.Grid()
      grid.children.append(conversation.native.page)
      grid.children.append(context.coordinator.slot)
      return grid
    }

    func updateWinUIElement(_: WinUI.Grid, context: Context) {
      let isDark = context.environment.colorScheme == .dark
      screen.isDark = isDark
      if let themes = screen.themes {
        conversation.native.applyTheme(isDark ? themes.dark : themes.light)
      }
      let view = screen.terminal(in: .session).flatMap { screen.mount($0) }?.shownView()
      view?.follow(dark: isDark)
      let slot = context.coordinator.slot
      TerminalSlots.put(view?.root, in: slot)
      slot.visibility = view == nil ? .collapsed : .visible
      conversation.native.page.visibility = view == nil ? .visible : .collapsed
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
  }

  struct DrawerHandleSlot: WinUIElementRepresentable {
    let screen: TerminalsScreen

    func makeWinUIElement(context _: Context) -> WinUI.ContentControl { TerminalSlots.makeSlot() }

    func updateWinUIElement(_ slot: WinUI.ContentControl, context _: Context) {
      TerminalSlots.put(screen.handle.element, in: slot)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.ContentControl, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, 8)
    }

    static func dismantleWinUIElement(_ slot: WinUI.ContentControl, coordinator _: Void) {
      MainActor.assumeIsolated { TerminalSlots.dismantle(slot) }
    }
  }

  /// The handle between the session and its drawer: dragged, or moved with the arrow keys.
  @MainActor
  final class NativeDrawerHandle {
    let element = WinUI.ContentControl()
    private var began: (height: Double, y: Double)?

    init(
      label: String, height: @escaping @MainActor () -> Double,
      resize: @escaping @MainActor (Double) -> Void
    ) {
      element.isTabStop = true
      element.useSystemFocusVisuals = true
      element.horizontalContentAlignment = .stretch
      element.verticalContentAlignment = .stretch
      // Seen by the pointer over its whole height, its line in the middle.
      let area = WinUI.Grid()
      area.background = WinUI.SolidColorBrush(UWP.Color(a: 1, r: 128, g: 128, b: 128))
      let line = WinUI.Border()
      line.height = 1
      line.verticalAlignment = .center
      line.background = WinUI.SolidColorBrush(UWP.Color(a: 96, r: 128, g: 128, b: 128))
      area.children.append(line)
      element.content = area
      AutomationProperties.setName(element, label)
      AutomationProperties.setAutomationId(element, "PolyvibeDrawerHandle")

      element.pointerPressed.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          // In the window's coordinates: the handle itself moves with the pointer.
          guard let self, let args, let point = try? args.getCurrentPoint(nil) else { return }
          self.began = (height(), Double(point.position.y))
          _ = try? self.element.capturePointer(args.pointer)
          args.handled = true
        }
      }
      element.pointerMoved.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let began = self?.began, let args, let point = try? args.getCurrentPoint(nil)
          else { return }
          resize(began.height + began.y - Double(point.position.y))
          args.handled = true
        }
      }
      element.pointerReleased.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.began = nil
          try? self.element.releasePointerCapture(args.pointer)
        }
      }
      element.pointerCaptureLost.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.began = nil }
      }
      element.keyDown.addHandler { _, args in
        MainActor.assumeIsolated {
          guard let args else { return }
          switch args.key {
          case .up: resize(height() + 20)
          case .down: resize(height() - 20)
          default: return
          }
          args.handled = true
        }
      }
    }
  }
#endif
