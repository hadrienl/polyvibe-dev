import Testing

@testable import VibeTerminalScreen

/// Where the system is told of each change to the text a screen reader reads — GTK on Linux —,
/// what a program writes is told as an insertion, and only it (#744).
@MainActor
@Suite("The text a screen reader is told of (#744)")
struct TerminalAccessibleMirrorTests {
  @Test("Output appended is one insertion at the end")
  func appended() {
    #expect(
      TerminalAccessibleMirror.edits(from: "a\n$ ", to: "a\n$ ls\nfile\n$ ", droppedLines: 0)
        == [TerminalTextEdit(start: 4, removed: 0, inserted: "ls\nfile\n$ ")])
  }

  @Test("A line rewritten in the middle is replaced there alone")
  func rewritten() {
    #expect(
      TerminalAccessibleMirror.edits(from: "one\n50%\nend", to: "one\n75%\nend", droppedLines: 0)
        == [TerminalTextEdit(start: 4, removed: 1, inserted: "7")])
  }

  @Test("The same text is no change")
  func unchanged() {
    #expect(TerminalAccessibleMirror.edits(from: "a\nb", to: "a\nb", droppedLines: 0).isEmpty)
  }

  @Test("History dropped from the top is removed there, not told again with the rest")
  func dropped() {
    #expect(
      TerminalAccessibleMirror.edits(from: "1\n2\n3\n$ ", to: "2\n3\n4\n$ ", droppedLines: 1)
        == [
          TerminalTextEdit(start: 0, removed: 2, inserted: ""),
          TerminalTextEdit(start: 4, removed: 2, inserted: "4\n$ "),
        ])
  }

  @Test("Offsets count Unicode scalars, as GTK counts characters")
  func scalars() {
    #expect(
      TerminalAccessibleMirror.edits(from: "漢字 😀\n", to: "漢字 😀\nok", droppedLines: 0)
        == [TerminalTextEdit(start: 5, removed: 0, inserted: "ok")])
  }

  @Test("A screen fed output tells its insertion and its caret, paced")
  func screen() {
    let screen = TerminalScreen(columns: 20, rows: 4, scrollback: 100)
    let mirror = TerminalAccessibleMirror(screen: screen)
    var waits: [(Duration, @MainActor () -> Void)] = []
    var clock = ContinuousClock.now
    mirror.schedule = { delay, work in waits.append((delay, work)) }
    mirror.now = { clock }
    var updates: [([TerminalTextEdit], Int)] = []
    mirror.onUpdate = { updates.append(($0, $1)) }

    screen.feed(ArraySlice(Array("$ ".utf8)))
    mirror.screenChanged()
    mirror.screenChanged()
    #expect(waits.count == 1)
    #expect(waits.first?.0 == .milliseconds(100))
    clock += .milliseconds(100)
    waits.removeFirst().1()
    #expect(updates.count == 1)
    // A line's trailing blanks are not read, as on the Mac: the caret stays at its end.
    #expect(updates.last?.0 == [TerminalTextEdit(start: 0, removed: 0, inserted: "$")])
    #expect(updates.last?.1 == 1)

    screen.feed(ArraySlice(Array("echo hi\r\nhi\r\n$ ".utf8)))
    mirror.screenChanged()
    // Within the interval of the last reading: read once it is over.
    #expect(waits.first?.0 == .milliseconds(500))
    clock += .milliseconds(500)
    waits.removeFirst().1()
    #expect(updates.last?.0 == [TerminalTextEdit(start: 1, removed: 0, inserted: " echo hi\nhi\n$")])
    #expect(updates.last?.1 == mirror.text.unicodeScalars.count)
  }
}
