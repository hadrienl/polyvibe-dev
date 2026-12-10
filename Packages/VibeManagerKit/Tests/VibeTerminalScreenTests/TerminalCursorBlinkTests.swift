import Testing

@testable import VibeTerminalScreen

/// The cursor of the Windows and Linux views blinks as the Mac's does: while the program asks for
/// it and the view holds the keyboard, at the system's rhythm (#744).
@MainActor
@Suite("The cursor's blinking (#744)")
struct TerminalCursorBlinkTests {
  private final class Clock {
    var now = ContinuousClock.now
    var waits: [(Duration, @MainActor () -> Void)] = []
    var changes: [Bool] = []

    /// Runs the oldest wait planned, the clock moved by its delay.
    @MainActor
    func fire() {
      guard !waits.isEmpty else { return }
      let (delay, work) = waits.removeFirst()
      now += delay
      work()
    }
  }

  private func blink(_ clock: Clock, rhythm: TerminalCursorBlink.Rhythm?) -> TerminalCursorBlink {
    let blink = TerminalCursorBlink()
    blink.rhythm = { rhythm }
    blink.schedule = { delay, work in clock.waits.append((delay, work)) }
    blink.now = { clock.now }
    blink.onChange = { clock.changes.append($0) }
    return blink
  }

  private func cursor(
    column: Int = 0, row: Int = 0, blinks: Bool = true, hollow: Bool = false,
    shape: TerminalCursor.Shape = .block
  ) -> TerminalCursor {
    TerminalCursor(
      column: column, row: row, shape: shape, blinks: blinks, isHollow: hollow, glyph: nil,
      color: TerminalRGB(red: 0, green: 0, blue: 0))
  }

  private let rhythm = TerminalCursorBlink.Rhythm(
    shown: .milliseconds(800), hidden: .milliseconds(400))

  @Test("A cursor that asks to blink hides and shows at the rhythm's phases")
  func blinks() {
    let clock = Clock()
    let blink = blink(clock, rhythm: rhythm)
    blink.update(cursor: cursor())
    #expect(blink.isShown)
    #expect(clock.waits.map(\.0) == [.milliseconds(800)])
    clock.fire()
    #expect(!blink.isShown)
    #expect(clock.waits.map(\.0) == [.milliseconds(400)])
    clock.fire()
    #expect(blink.isShown)
    #expect(clock.changes == [false, true])
  }

  @Test("A steady cursor, a hollow one or none does not blink")
  func steady() {
    let clock = Clock()
    let blink = blink(clock, rhythm: rhythm)
    for cursor in [cursor(blinks: false), cursor(hollow: true), nil] {
      blink.update(cursor: cursor)
      #expect(blink.isShown)
      #expect(!blink.isBlinking)
    }
    #expect(clock.waits.isEmpty)
  }

  @Test("Where the system does not blink, the cursor is steady")
  func systemSteady() {
    let clock = Clock()
    let blink = blink(clock, rhythm: nil)
    blink.update(cursor: cursor())
    #expect(!blink.isBlinking)
    #expect(clock.waits.isEmpty)
  }

  @Test("Losing the keyboard shows the cursor at once and stops the blinking")
  func focusLost() {
    let clock = Clock()
    let blink = blink(clock, rhythm: rhythm)
    blink.update(cursor: cursor())
    clock.fire()
    #expect(!blink.isShown)
    blink.update(cursor: cursor(hollow: true))
    #expect(blink.isShown)
    #expect(!blink.isBlinking)
    // The wait planned before is outdated.
    clock.fire()
    #expect(blink.isShown)
  }

  @Test("The cursor shows again when it moves or a key is typed, and blinks from there")
  func restarts() {
    let clock = Clock()
    let blink = blink(clock, rhythm: rhythm)
    blink.update(cursor: cursor())
    clock.fire()
    #expect(!blink.isShown)
    blink.update(cursor: cursor(column: 1))
    #expect(blink.isShown)
    clock.fire()  // the outdated wait
    #expect(blink.isShown)
    clock.fire()
    #expect(!blink.isShown)
    blink.restart()
    #expect(blink.isShown)
    // The same place again changes nothing.
    let waits = clock.waits.count
    blink.update(cursor: cursor(column: 1))
    #expect(clock.waits.count == waits)
  }

  @Test("After the timeout without moving, the cursor stays shown")
  func timeout() {
    let clock = Clock()
    var timed = rhythm
    timed.timeout = .seconds(2)
    let blink = blink(clock, rhythm: timed)
    blink.update(cursor: cursor())
    while !clock.waits.isEmpty { clock.fire() }
    #expect(blink.isShown)
    #expect(!blink.isBlinking)
    // Moving starts it again.
    blink.update(cursor: cursor(row: 1))
    #expect(blink.isBlinking)
  }

  @Test("GTK's settings: two thirds shown, one hidden; off, or never timing out")
  func gtkRhythm() {
    #expect(
      TerminalCursorBlink.Rhythm.gtk(blinks: true, time: 1200, timeout: 10)
        == .init(shown: .milliseconds(800), hidden: .milliseconds(400), timeout: .seconds(10)))
    #expect(TerminalCursorBlink.Rhythm.gtk(blinks: false, time: 1200, timeout: 10) == nil)
    #expect(TerminalCursorBlink.Rhythm.gtk(blinks: true, time: 0, timeout: 10) == nil)
    #expect(
      TerminalCursorBlink.Rhythm.gtk(blinks: true, time: 1200, timeout: Int(Int32.max))?.timeout
        == nil)
  }

  @Test("Windows' caret blink time: each phase; INFINITE does not blink")
  func windowsRhythm() {
    #expect(
      TerminalCursorBlink.Rhythm.windows(caretBlinkTime: 530)
        == .init(shown: .milliseconds(530), hidden: .milliseconds(530)))
    #expect(TerminalCursorBlink.Rhythm.windows(caretBlinkTime: UInt32.max) == nil)
    #expect(TerminalCursorBlink.Rhythm.windows(caretBlinkTime: 0) == nil)
  }

  @Test("The emulator's default cursor blinks, and a program can make it steady")
  func screenCursor() {
    let screen = TerminalScreen(columns: 10, rows: 3, scrollback: 10)
    screen.setFocused(true)
    #expect(screen.frame().cursor?.blinks == true)
    screen.feed(ArraySlice(Array("\u{1B}[2 q".utf8)))
    #expect(screen.frame().cursor?.blinks == false)
  }
}
