import AppKit

/// A widget pulled off the toolbar: pressed on its button, or on its popover's header, and dragged
/// away, it becomes its floating window, which follows the pointer until it is let go.
///
/// The press is seen as it happens, then the pointer is read rather than its events: the toolbar's
/// button keeps those for itself while it is held, and the popover's window is gone once torn off.
@MainActor
final class WidgetTearOff {
  enum Source: Equatable { case button, header }

  /// Pulled off: where the pointer is now. Returns whether a window follows it.
  var began: (Source, NSPoint) -> Bool = { _, _ in false }
  var moved: (NSPoint) -> Void = { _ in }
  var ended: () -> Void = {}
  /// The views a press starts from, as they are when it happens.
  var button: () -> NSView? = { nil }
  var header: () -> NSView? = { nil }
  /// The pointer on the screen, and whether its button is still held. Tests give their own.
  var pointer: () -> NSPoint = { NSEvent.mouseLocation }
  var isPressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }
  /// Reads the pointer regularly while it is held. Tests do it by hand.
  var follows = true

  private struct Press {
    let source: Source
    let start: NSPoint
    /// The button's frame on the screen: the pointer leaves it first.
    let inside: NSRect
    var isTornOff = false
  }

  /// Further than a click's own wobble.
  private static let threshold: CGFloat = 8
  /// Next to an edge of the popover, which resizes it.
  private static let edge: CGFloat = 8

  private var press: Press?
  private var timer: Timer?
  private nonisolated(unsafe) var monitor: Any?

  deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
  }

  func start() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      let window = event.window
      let location = event.locationInWindow
      let modifiers = event.modifierFlags
      MainActor.assumeIsolated {
        // ⌘ moves a toolbar's item, ⌃ opens its menu.
        // Behind a sheet, the button does nothing.
        guard modifiers.isDisjoint(with: [.command, .control]), let window,
          NSApp.modalWindow == nil, NSApp.windows.allSatisfy({ $0.attachedSheet == nil })
        else { return }
        self?.pressed(at: location, in: window)
      }
      return event
    }
  }

  func pressed(at location: NSPoint, in window: NSWindow) {
    // Its release went unseen.
    let wasTornOff = press?.isTornOff == true
    stop()
    if wasTornOff { ended() }
    let screen = window.convertPoint(toScreen: location)
    // The toolbar draws its button wider than the view under it.
    if let view = button(), view.window === window,
      view.bounds.insetBy(dx: -6, dy: -6).contains(view.convert(location, from: nil))
    {
      let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
      press = Press(source: .button, start: screen, inside: frame.insetBy(dx: -6, dy: -6))
    } else if let view = header(), view.window === window,
      view.bounds.insetBy(dx: Self.edge, dy: 0).contains(view.convert(location, from: nil))
    {
      press = Press(source: .header, start: screen, inside: .null)
    }
    guard press != nil, follows else { return }
    let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.follow() }
    }
    // While a button tracks the mouse too.
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func follow() {
    guard let press else { return stop() }
    let pointer = pointer()
    guard isPressed() else {
      stop()
      if press.isTornOff { ended() }
      return
    }
    if press.isTornOff { return moved(pointer) }
    let distance = hypot(pointer.x - press.start.x, pointer.y - press.start.y)
    guard distance >= Self.threshold, !press.inside.contains(pointer) else { return }
    guard began(press.source, pointer) else { return stop() }
    self.press?.isTornOff = true
  }

  private func stop() {
    press = nil
    timer?.invalidate()
    timer = nil
  }
}
