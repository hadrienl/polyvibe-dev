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
/// Reading the whole history costs: it is read again `soon` after the screen changes, then at most
/// once per `interval` while output keeps coming, as the Mac's view reads it at most once a second.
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
  public var interval: Duration = .milliseconds(500)

  /// The text told last.
  public private(set) var text = ""
  public private(set) var caret = 0

  private let read: () -> (text: TerminalAccessibleText, trimmed: Int, buffer: ObjectIdentifier?)
  private var trimmed = 0
  private var buffer: ObjectIdentifier?
  private var isPending = false
  private var lastUpdate: ContinuousClock.Instant?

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

  /// The screen changed: the text is read again soon, or once the interval is over.
  public func screenChanged() {
    guard !isPending else { return }
    isPending = true
    var wait = soon
    if let lastUpdate {
      let next = lastUpdate + interval - now()
      if next > wait { wait = next }
    }
    schedule(wait) { [weak self] in
      guard let self else { return }
      self.isPending = false
      self.refresh()
    }
  }

  /// Reads the text now and tells what changed.
  public func refresh() {
    lastUpdate = now()
    let current = read()
    let string = current.text.string
    // Lines the emulator dropped from the top of its history: only within the same buffer — the
    // full-screen programs' has none.
    let dropped = current.buffer == buffer ? max(0, current.trimmed - trimmed) : 0
    trimmed = current.trimmed
    buffer = current.buffer
    let edits = Self.edits(from: text, to: string, droppedLines: dropped)
    let utf16 = string.utf16
    let point = utf16.index(
      utf16.startIndex, offsetBy: min(current.text.insertionPoint, utf16.count))
    let newCaret = string.unicodeScalars.distance(
      from: string.unicodeScalars.startIndex, to: point)
    guard !edits.isEmpty || newCaret != caret else { return }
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
