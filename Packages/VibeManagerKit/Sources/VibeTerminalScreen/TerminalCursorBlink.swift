/// When the cursor of a view that blinks it shows (#744).
///
/// The Mac's view (SwiftTerm's `CaretView`) blinks the cursor while the program asks for it
/// (`TerminalCursor.blinks`) and the view holds the keyboard; without the keyboard the cursor is
/// hollow and steady. The views of Windows and Linux blink it so, at the rhythm the system sets:
/// `GetCaretBlinkTime` on Windows, `gtk-cursor-blink`, `gtk-cursor-blink-time` and
/// `gtk-cursor-blink-timeout` under GTK. Each change of phase is told to the view, which shows or
/// hides the cursor alone, without drawing the screen again.
///
/// The cursor shows whenever it moves, changes shape or a key is typed, and the blinking starts
/// over from there, as text fields have it.
@MainActor
public final class TerminalCursorBlink {
  /// How long the cursor shows, then hides; after `timeout` without moving it stays shown, as
  /// GTK's text fields stop blinking.
  public struct Rhythm: Equatable, Sendable {
    public var shown: Duration
    public var hidden: Duration
    public var timeout: Duration?

    public init(shown: Duration, hidden: Duration, timeout: Duration? = nil) {
      self.shown = shown
      self.hidden = hidden
      self.timeout = timeout
    }

    /// GTK's settings: `gtk-cursor-blink`, `gtk-cursor-blink-time` (a whole period, in
    /// milliseconds: shown two thirds of it, hidden one, as GTK's own text draws it) and
    /// `gtk-cursor-blink-timeout` (seconds; GLib's largest integer for never). Nil: steady.
    public static func gtk(blinks: Bool, time milliseconds: Int, timeout seconds: Int) -> Rhythm? {
      guard blinks, milliseconds > 0 else { return nil }
      let timeout: Duration? = seconds <= 0 || seconds >= Int(Int32.max) ? nil : .seconds(seconds)
      // GTK stops at once with a timeout of zero, which its documentation does not allow.
      return Rhythm(
        shown: .milliseconds(milliseconds * 2 / 3), hidden: .milliseconds(milliseconds / 3),
        timeout: timeout)
    }

    /// Windows' `GetCaretBlinkTime`: each phase, in milliseconds; `INFINITE` (and zero, its
    /// failure) for a caret that does not blink. Windows' own terminal blinks so, with no timeout.
    public static func windows(caretBlinkTime milliseconds: UInt32) -> Rhythm? {
      guard milliseconds != 0, milliseconds != UInt32.max else { return nil }
      return Rhythm(shown: .milliseconds(Int(milliseconds)), hidden: .milliseconds(Int(milliseconds)))
    }
  }

  /// The system's rhythm, read each time the blinking starts over: the user can change it while
  /// the window is open. Nil: the cursor does not blink.
  public var rhythm: () -> Rhythm? = { nil }
  /// Runs work after a delay on the view's main loop, whose tasks the main actor's may not be.
  public var schedule: (Duration, @escaping @MainActor () -> Void) -> Void = { delay, work in
    Task { @MainActor in
      try? await Task.sleep(for: delay)
      work()
    }
  }
  /// Told when the cursor shows or hides.
  public var onChange: ((Bool) -> Void)?
  /// The time the timeout is counted on; the tests move it by hand.
  public var now: () -> ContinuousClock.Instant = { .now }

  /// Whether the cursor shows now.
  public private(set) var isShown = true

  private struct Place: Equatable {
    var column: Int
    var row: Int
    var shape: TerminalCursor.Shape
    var blinks: Bool
  }

  private var place: Place?
  private var generation = 0
  private var startedAt: ContinuousClock.Instant?
  private var current: Rhythm?

  public init() {}

  /// The cursor of the frame drawn: the blinking starts over when it moved, changed shape, or
  /// started or stopped blinking — the program asked for it, or the view gained or lost the
  /// keyboard (a hollow cursor is steady).
  public func update(cursor: TerminalCursor?) {
    let next = cursor.map {
      Place(column: $0.column, row: $0.row, shape: $0.shape, blinks: $0.blinks && !$0.isHollow)
    }
    guard next != place else { return }
    place = next
    restart()
  }

  /// A key typed: the cursor shows, and blinks again from there.
  public func restart() {
    generation &+= 1
    show(true)
    guard place?.blinks == true, let rhythm = rhythm() else {
      current = nil
      startedAt = nil
      return
    }
    current = rhythm
    startedAt = now()
    plan(after: rhythm.shown)
  }

  /// Steady from now on, until the next frame or key: a view that goes away stops its timer.
  public func stop() {
    generation &+= 1
    current = nil
    startedAt = nil
    show(true)
  }

  /// Whether the cursor blinks now: the timer runs.
  public var isBlinking: Bool { current != nil }

  private func plan(after delay: Duration) {
    let expected = generation
    schedule(delay) { [weak self] in
      guard let self, self.generation == expected else { return }
      self.flip()
    }
  }

  private func flip() {
    guard let rhythm = current, let startedAt else { return }
    if isShown {
      if let timeout = rhythm.timeout, now() - startedAt >= timeout {
        current = nil
        self.startedAt = nil
        return
      }
      show(false)
      plan(after: rhythm.hidden)
    } else {
      show(true)
      plan(after: rhythm.shown)
    }
  }

  private func show(_ shown: Bool) {
    guard shown != isShown else { return }
    isShown = shown
    onChange?(shown)
  }
}
