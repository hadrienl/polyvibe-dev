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
      TerminalAccessibleMirror.edits(from: "one\n50%\nend", to: "one\n70%\nend", droppedLines: 0)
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
          TerminalTextEdit(start: 4, removed: 0, inserted: "4\n"),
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
    // The caret's line keeps its blanks up to the caret, as on the Mac.
    #expect(updates.last?.0 == [TerminalTextEdit(start: 0, removed: 0, inserted: "$ ")])
    #expect(updates.last?.1 == 2)

    screen.feed(ArraySlice(Array("echo hi\r\nhi\r\n$ ".utf8)))
    mirror.screenChanged()
    clock += .milliseconds(60)
    // A change within the wait: read once the screen has been quiet for its delay.
    mirror.screenChanged()
    #expect(waits.count == 1)
    clock += .milliseconds(40)
    waits.removeFirst().1()
    #expect(updates.count == 1)
    #expect(waits.first?.0 == .milliseconds(60))
    clock += .milliseconds(60)
    waits.removeFirst().1()
    #expect(updates.last?.0 == [TerminalTextEdit(start: 2, removed: 0, inserted: "echo hi\nhi\n$ ")])
    #expect(updates.last?.1 == mirror.text.unicodeScalars.count)
  }

  @Test("History trimmed by the emulator, applied as GTK applies the edits, gives the screen's text")
  func trimmed() {
    let screen = TerminalScreen(columns: 20, rows: 3, scrollback: 4)
    let mirror = TerminalAccessibleMirror(screen: screen)
    var told: [Unicode.Scalar] = []
    var removedAtTop = 0
    mirror.onUpdate = { edits, _ in
      for edit in edits {
        if edit.start == 0, edit.removed > 0, edit.inserted.isEmpty { removedAtTop += 1 }
        told.replaceSubrange(
          edit.start..<(edit.start + edit.removed), with: Array(edit.inserted.unicodeScalars))
      }
    }
    for line in 1...30 {
      screen.feed(ArraySlice(Array("line \(line)\r\n".utf8)))
      mirror.refresh()
      #expect(String(String.UnicodeScalarView(told)) == screen.accessibleText().string)
    }
    // Lines went from the top of the history, told as removals there.
    #expect(removedAtTop > 0)
    #expect(String(String.UnicodeScalarView(told)).contains("line 30"))
    #expect(!String(String.UnicodeScalarView(told)).contains("line 1\n"))
  }

  @Test("Output that keeps coming is read at the longest wait, not at each short pause")
  func flood() {
    let screen = TerminalScreen(columns: 20, rows: 4, scrollback: 100)
    let mirror = TerminalAccessibleMirror(screen: screen)
    let start = ContinuousClock.now
    var clock = start
    var due: [(ContinuousClock.Instant, @MainActor () -> Void)] = []
    mirror.schedule = { delay, work in due.append((clock + delay, work)) }
    mirror.now = { clock }
    var reads: [Duration] = []
    mirror.onUpdate = { _, _ in reads.append(clock - start) }
    // A line every 50 ms for 5 s, then quiet.
    for step in 1...120 {
      if step <= 100 {
        screen.feed(ArraySlice(Array("x\r\n".utf8)))
        mirror.screenChanged()
      }
      clock += .milliseconds(50)
      while let index = due.firstIndex(where: { $0.0 <= clock }) {
        due.remove(at: index).1()
      }
    }
    // Every 2 s while it comes, then once it is quiet.
    #expect(reads == [.seconds(2), .seconds(4), .milliseconds(5_050)])
  }
}
