#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import VibeApplication
  import VibeDomain
  import VibePresentation

  /// A tab of the drawer dragged along its bar (#820), from what its native button says of the
  /// pointer: where it would land while it moves, then the move, once the button has been let go.
  ///
  /// The pointer is followed rather than a drag of the system's started: a tab goes nowhere but
  /// along its bar, and the press stays the button's, which shows the tab.
  @MainActor
  final class DrawerTabDrag {
    /// Kept apart, for the views that observe it.
    @MainActor @Observable
    final class Landing {
      fileprivate(set) var tab: Int?
    }

    /// The tab before which the one dragged would land, as `DrawerSnapshot.landingMark` counts.
    let mark: ModelMirror<Int?>
    private let landing: Landing
    private let drawer: @MainActor () -> DrawerSnapshot?
    private let move: @MainActor (TerminalID, Int) -> Void
    /// The middle of each tab, in the window's coordinates; `nil` once its button is gone.
    private var middles: [TerminalID: @MainActor () -> (x: Double, y: Double)?] = [:]
    private var pressed: (id: TerminalID, x: Double)?
    private var isDragging = false

    /// How far the pointer goes before a press is a drag.
    private static let threshold = 8.0

    init(
      drawer: @escaping @MainActor () -> DrawerSnapshot?,
      move: @escaping @MainActor (TerminalID, Int) -> Void
    ) {
      let landing = Landing()
      self.landing = landing
      self.drawer = drawer
      self.move = move
      mark = ModelMirror { landing.tab }
    }

    func place(_ id: TerminalID, middle: @escaping @MainActor () -> (x: Double, y: Double)?) {
      middles[id] = middle
    }

    func press(_ id: TerminalID, at x: Double) {
      cancel()
      pressed = (id, x)
    }

    func drag(_ id: TerminalID, to x: Double) {
      guard let pressed, pressed.id == id else { return }
      guard isDragging || abs(x - pressed.x) >= Self.threshold else { return }
      isDragging = true
      let mark = destination(of: id, at: x).flatMap {
        drawer()?.landingMark(of: id, destination: $0)
      }
      if landing.tab != mark { landing.tab = mark }
    }

    func release(_ id: TerminalID, at x: Double) {
      drag(id, to: x)
      let destination = isDragging && landing.tab != nil ? destination(of: id, at: x) : nil
      cancel()
      guard let destination else { return }
      // Once the button is done with its press: the move takes it out of the bar and puts it back.
      NativeHooks.afterIdle { [weak self] in self?.move(id, destination) }
    }

    func cancel() {
      pressed = nil
      isDragging = false
      if landing.tab != nil { landing.tab = nil }
    }

    private func destination(of id: TerminalID, at x: Double) -> Int? {
      drawer()?.destination(of: id) { [middles] in middles[$0]?().map { x - $0.x } }
    }

    /// For the interface proof.
    func middle(of id: TerminalID) -> (x: Double, y: Double)? { middles[id]?() }
  }
#endif
