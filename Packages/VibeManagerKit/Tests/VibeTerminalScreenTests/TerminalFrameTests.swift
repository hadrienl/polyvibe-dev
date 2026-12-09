import SwiftTerm
import Testing

@testable import VibeTerminalScreen

/// A screen of `columns` × `rows` fed `text`.
@MainActor
func screen(_ text: String = "", columns: Int = 20, rows: Int = 4, scrollback: Int = 100)
  -> TerminalScreen
{
  let screen = TerminalScreen(columns: columns, rows: rows, scrollback: scrollback)
  screen.feed(Array(text.utf8)[...])
  return screen
}

@MainActor
@Suite("What a terminal shows, read out for a view to draw (#503)")
struct TerminalFrameTests {
  private let palette = TerminalPalette.light

  @Test("Cells drawn alike make one run; a change of style starts the next")
  func runs() {
    let terminal = screen("ab\u{1B}[1;31mcd\u{1B}[0mef")
    let frame = terminal.frame()
    let runs = frame.rows[0]

    #expect(frame.lines[0] == "abcdef")
    #expect(runs[0].column == 0)
    #expect(runs[0].glyphs.map(\.text) == ["a", "b"])
    #expect(runs[1].column == 2)
    #expect(runs[1].width == 2)
    #expect(runs[1].style.bold)
    // Bold red is bright red, as SwiftTerm's views draw it.
    #expect(runs[1].style.foreground == terminal.palette.ansi[9])
    #expect(runs[2].glyphs.map(\.text) == ["e", "f"])
    #expect(runs.map(\.width).reduce(0, +) == 20)
  }

  @Test("A wide character covers two cells and the next one starts after them")
  func wideCharacters() {
    let glyphs = screen("a中b😀c").frame().rows[0].flatMap(\.glyphs)

    #expect(glyphs.map(\.text) == ["a", "中", "b", "😀", "c"])
    #expect(glyphs.map(\.column) == [0, 1, 3, 4, 6])
    #expect(glyphs.map(\.width) == [1, 2, 1, 2, 1])
  }

  @Test("A letter and its combining marks are one glyph in one cell")
  func combiningMarks() {
    let glyphs = screen("e\u{301}x\u{0323}\u{0307}z").frame().rows[0].flatMap(\.glyphs)

    #expect(glyphs.map(\.text) == ["e\u{301}", "x\u{0323}\u{0307}", "z"])
    #expect(glyphs.map(\.column) == [0, 1, 2])
  }

  @Test("An emoji sequence is one glyph two cells wide")
  func emojiSequence() {
    let glyphs = screen("👍🏽|🇫🇷|").frame().rows[0].flatMap(\.glyphs)

    #expect(glyphs.first?.text == "👍🏽")
    #expect(glyphs.first?.width == 2)
    #expect(glyphs.map(\.text).contains("|"))
  }

  @Test("The cursor stands where the program left it, hollow without the keyboard")
  func cursor() {
    let terminal = screen("hello\r\nwo")
    var cursor = terminal.frame().cursor

    #expect(cursor?.column == 2)
    #expect(cursor?.row == 1)
    #expect(cursor?.isHollow == true)
    #expect(cursor?.shape == .block)

    terminal.setFocused(true)
    terminal.feed(Array("\u{1B}[6 q".utf8)[...])
    cursor = terminal.frame().cursor
    #expect(cursor?.isHollow == false)
    #expect(cursor?.shape == .bar)
    #expect(cursor?.blinks == false)
  }

  @Test("The cursor under a character carries it, to draw it over a full block")
  func cursorGlyph() {
    let terminal = screen("abc\u{1B}[2D")
    #expect(terminal.frame().cursor?.glyph?.text == "b")
  }

  @Test("A program that hides the cursor hides it, and shows it again")
  func hiddenCursor() {
    let terminal = screen("x\u{1B}[?25l")
    #expect(terminal.frame().cursor == nil)
    terminal.feed(Array("\u{1B}[?25h".utf8)[...])
    #expect(terminal.frame().cursor != nil)
  }

  @Test("Scrolled back, the view shows the history and no cursor; a key brings it back")
  func scrolledBack() {
    let terminal = screen((1...10).map { "line \($0)" }.joined(separator: "\r\n"))
    #expect(terminal.frame().lines == ["line 7", "line 8", "line 9", "line 10"])

    terminal.scroll(lines: -3)
    #expect(terminal.frame().lines == ["line 4", "line 5", "line 6", "line 7"])
    #expect(terminal.frame().cursor == nil)
    #expect(terminal.scrollPosition == (3, 10, 4))

    terminal.key(TerminalKeyEvent(key: .character("a"), text: "a"))
    #expect(terminal.frame().lines.last == "line 10")
    #expect(terminal.frame().cursor != nil)
  }

  @Test("The selection is painted with the selection's colour")
  func selectionPainted() {
    let terminal = screen("one two three")
    terminal.pointerDown(at: Position(col: 5, row: 0), clickCount: 2)
    let runs = terminal.frame().rows[0]
    let selected = runs.filter { $0.style.background == palette.selection }

    #expect(selected.map(\.text) == ["two"])
    #expect(terminal.selectedText == "two")
  }

  @Test("A wide character half selected is painted whole; a line selected whole to its end")
  func selectionEdges() {
    #expect(
      TerminalFrame.selectedColumns(
        onBufferRow: 0, columns: 10, selection: (Position(col: 2, row: 0), Position(col: 9, row: 0))
      ) == 2..<10)
    let terminal = screen("a中b")
    terminal.selection.setSelection(start: Position(col: 2, row: 0), end: Position(col: 4, row: 0))
    let selected = terminal.frame().rows[0].filter { $0.style.background == palette.selection }
    #expect(selected.first?.glyphs.first?.text == "中")
  }

  @Test("An OSC 8 link is underlined as an address")
  func explicitLink() {
    let runs = screen("see \u{1B}]8;;https://example.com\u{07}here\u{1B}]8;;\u{07} now").frame()
      .rows[0]
    #expect(runs.filter(\.isLink).map(\.text) == ["here"])
  }

  @Test("Every row of the viewport is read, empty ones as blanks")
  func emptyRows() {
    let frame = screen("only").frame()
    #expect(frame.rows.count == 4)
    #expect(frame.lines == ["only", "", "", ""])
    #expect(frame.columns == 20)
  }

  @Test("Reading the frame clears the need to draw; output sets it again")
  func needsDisplay() {
    let terminal = screen("a")
    _ = terminal.frame()
    #expect(!terminal.needsDisplay)
    terminal.feed(Array("b".utf8)[...])
    #expect(terminal.needsDisplay)
  }

  @Test("A resize lays the text out again at the new size")
  func resize() {
    let terminal = screen("abcdefghij", columns: 10, rows: 2)
    terminal.resize(columns: 5, rows: 3)
    #expect(terminal.frame().columns == 5)
    #expect(terminal.frame().rows.count == 3)
    #expect(terminal.terminal.cols == 5)
  }

  @Test("The text a screen reader reads holds the history and the screen")
  func accessibleText() {
    let text = screen("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix").accessibleText()
    #expect(text.string == "one\ntwo\nthree\nfour\nfive\nsix")
    #expect(text.insertionPoint == text.length)
  }
}
