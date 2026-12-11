import SwiftTerm

/// A change to the text a screen reader reads: `removed` characters at `start`, then `inserted`
/// there. Offsets count Unicode scalars — GTK's characters.
public struct TerminalTextEdit: Equatable, Sendable {
  public var start: Int
  public var removed: Int
  public var inserted: String

  public init(start: Int, removed: Int, inserted: String) {
    self.start = start
    self.removed = removed
    self.inserted = inserted
  }
}

/// The text a screen reader reads (`TerminalAccessibleText`, the Mac's) kept up to date where the
/// accessibility of the system is told of each change rather than asking for the text — GTK's
/// `GtkAccessibleText` on Linux (#744). Orca reads what is inserted: a program's output, appended,
/// is told as an insertion at the end; history the emulator drops from the top as a removal there,
/// so that the rest is not told again.
///
/// Reading the whole history, and telling it, costs: it is read again once the screen has not
/// changed for `soon`, or, while output keeps coming, `longest` after the first change — a flood is
/// told every two seconds, not spoken line by line (the Mac's view reads it at most once a second,
/// when VoiceOver asks; GTK is told whether a screen reader listens or not).
@MainActor
public final class TerminalAccessibleMirror {
  /// Runs work after a delay on the view's main loop, whose tasks the main actor's may not be.
  public var schedule: (Duration, @escaping @MainActor () -> Void) -> Void = { delay, work in
    Task { @MainActor in
      try? await Task.sleep(for: delay)
      work()
    }
  }
  public var now: () -> ContinuousClock.Instant = { .now }
  /// The edits from the text told last, and the caret, in Unicode scalars.
  public var onUpdate: (([TerminalTextEdit], _ caret: Int) -> Void)?
  public var soon: Duration = .milliseconds(100)
  public var longest: Duration = .seconds(2)

  /// The text told last.
  public private(set) var text = ""
  public private(set) var caret = 0
  /// The text told last, as the Mac reads it: its offsets count UTF-16 units.
  public private(set) var current: TerminalAccessibleText?

  private let read: () -> (text: TerminalAccessibleText, trimmed: Int, buffer: ObjectIdentifier?)
  private var trimmed = 0
  private var buffer: ObjectIdentifier?
  private var isPending = false
  private var firstChange: ContinuousClock.Instant?
  private var lastChange: ContinuousClock.Instant?

  public convenience init(screen: TerminalScreen) {
    self.init {
      let terminal = screen.terminal
      return (
        screen.accessibleText(), terminal.buffer.totalLinesTrimmed,
        ObjectIdentifier(terminal.buffer)
      )
    }
  }

  package init(
    read: @escaping () -> (text: TerminalAccessibleText, trimmed: Int, buffer: ObjectIdentifier?)
  ) {
    self.read = read
  }

  /// The screen changed: the text is read again once it is quiet, or `longest` after this change.
  public func screenChanged() {
    let time = now()
    lastChange = time
    guard !isPending else { return }
    isPending = true
    firstChange = time
    wait(soon)
  }

  private func wait(_ delay: Duration) {
    schedule(delay) { [weak self] in
      guard let self, self.isPending else { return }
      let time = self.now()
      let quietUntil = (self.lastChange ?? time) + self.soon
      let deadline = (self.firstChange ?? time) + self.longest
      if time < quietUntil, time < deadline {
        self.wait(min(quietUntil, deadline) - time)
        return
      }
      self.refresh()
    }
  }

  /// Reads the text now and tells what changed.
  public func refresh() {
    isPending = false
    let reading = read()
    let string = reading.text.string
    // Lines the emulator dropped from the top of its history: only within the same buffer — the
    // full-screen programs' has none.
    let dropped = reading.buffer == buffer ? max(0, reading.trimmed - trimmed) : 0
    trimmed = reading.trimmed
    buffer = reading.buffer
    let edits = Self.edits(from: text, to: string, droppedLines: dropped)
    let utf16 = string.utf16
    let point = utf16.index(
      utf16.startIndex, offsetBy: min(reading.text.insertionPoint, utf16.count))
    let newCaret = string.unicodeScalars.distance(
      from: string.unicodeScalars.startIndex, to: point)
    // The lines shown matter too where the system asks for them (UI Automation's visible ranges).
    let scrolled = current?.visibleLines != reading.text.visibleLines
    current = reading.text
    guard !edits.isEmpty || newCaret != caret || scrolled else { return }
    text = string
    caret = newCaret
    onUpdate?(edits, newCaret)
  }

  /// The edits that turn `old` into `new`: the first `droppedLines` lines of `old` removed, then
  /// what lies between their common start and their common end replaced.
  public static func edits(from old: String, to new: String, droppedLines: Int)
    -> [TerminalTextEdit]
  {
    var oldScalars = Array(old.unicodeScalars)
    var edits: [TerminalTextEdit] = []
    if droppedLines > 0, !oldScalars.isEmpty {
      var lines = 0
      var cut = oldScalars.count
      for (index, scalar) in oldScalars.enumerated() where scalar == "\n" {
        lines += 1
        if lines == droppedLines {
          cut = index + 1
          break
        }
      }
      edits.append(TerminalTextEdit(start: 0, removed: cut, inserted: ""))
      oldScalars.removeFirst(cut)
    }
    let newScalars = Array(new.unicodeScalars)
    var prefix = 0
    let shorter = min(oldScalars.count, newScalars.count)
    while prefix < shorter, oldScalars[prefix] == newScalars[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < shorter - prefix,
      oldScalars[oldScalars.count - 1 - suffix] == newScalars[newScalars.count - 1 - suffix]
    {
      suffix += 1
    }
    let removed = oldScalars.count - prefix - suffix
    let inserted = newScalars[prefix..<(newScalars.count - suffix)]
    if removed > 0 || !inserted.isEmpty {
      var view = String.UnicodeScalarView()
      view.append(contentsOf: inserted)
      edits.append(TerminalTextEdit(start: prefix, removed: removed, inserted: String(view)))
    }
    return edits
  }
}
