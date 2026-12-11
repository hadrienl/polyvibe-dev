import Testing

@testable import VibeTerminalScreen

@Suite("A row's text in blocks, and rows kept from one frame to the next (#763)")
struct TerminalRowLayoutTests {
  private let black = TerminalRGB(red: 0, green: 0, blue: 0)
  private let green = TerminalRGB(red: 0, green: 200, blue: 0)

  private func run(
    _ text: String, at column: Int, color: TerminalRGB? = nil, bold: Bool = false,
    width: Int? = nil
  ) -> TerminalRun {
    let glyphs = text.enumerated().map { offset, character in
      TerminalGlyph(column: column + offset, width: 1, text: String(character))
    }
    return TerminalRun(
      column: column, width: width ?? text.count,
      style: TerminalCellStyle(foreground: color ?? black, bold: bold), glyphs: glyphs)
  }

  @Test("Plain ASCII across runs is one block, a span for each style")
  func asciiAcrossRuns() {
    let blocks = TerminalRowLayout.textBlocks(of: [
      run("00000042", at: 0, color: green), run(" lorem", at: 8, bold: true), run(" ipsum", at: 14),
    ])
    #expect(blocks.count == 1)
    #expect(blocks.first?.column == 0)
    #expect(blocks.first?.centredIn == nil)
    #expect(blocks.first?.spans.map(\.text) == ["00000042", " lorem", " ipsum"])
    #expect(blocks.first?.spans.map(\.bold) == [false, true, false])
    #expect(blocks.first?.spans.first?.color == green)
  }

  @Test("Blank cells between are spaces of the block")
  func blankCells() {
    let blocks = TerminalRowLayout.textBlocks(of: [run("ab", at: 0), run("cd", at: 5)])
    #expect(blocks.count == 1)
    #expect(blocks.first?.spans.map(\.text) == ["ab   cd"])
  }

  @Test("A wide glyph is its own block, centred in its cells, between two of ASCII")
  func wideGlyph() {
    let runs = [
      TerminalRun(
        column: 0, width: 4, style: TerminalCellStyle(foreground: black),
        glyphs: [
          TerminalGlyph(column: 0, width: 1, text: "a"),
          TerminalGlyph(column: 1, width: 2, text: "漢"),
          TerminalGlyph(column: 3, width: 1, text: "b"),
        ])
    ]
    let blocks = TerminalRowLayout.textBlocks(of: runs)
    #expect(blocks.map(\.column) == [0, 1, 3])
    #expect(blocks.map(\.centredIn) == [nil, 2, nil])
  }

  @Test("A box character ends a block and is left to the view; spaces alone are no block")
  func boxAndSpaces() {
    let blocks = TerminalRowLayout.textBlocks(of: [run("ab─cd", at: 0), run("   ", at: 10)])
    #expect(blocks.map(\.column) == [0, 3])
    #expect(blocks.flatMap(\.spans).map(\.text) == ["ab", "cd"])
  }

  @Test("Spaces at a block's end are dropped, in any span; those before its text stay")
  func trailingSpaces() {
    let blocks = TerminalRowLayout.textBlocks(of: [
      run(" ab  ", at: 0), run("  ", at: 5, bold: true), run("cd ", at: 9),
      run("  ", at: 12, bold: true),
    ])
    #expect(blocks.map(\.column) == [0])
    // The gap before "cd" goes to the span before it, the bold one.
    #expect(blocks.flatMap(\.spans).map(\.text) == [" ab  ", "    ", "cd"])
  }

  @Test("Rows already shown stay; rows that scrolled are moved; the new one takes what is left")
  func scrolled() {
    let a = [run("a", at: 0)]
    let b = [run("b", at: 0)]
    let c = [run("c", at: 0)]
    let d = [run("d", at: 0)]
    // One line up: b, c, d were in rows 1, 2, 3; e is new.
    let e = [run("e", at: 0)]
    let result = TerminalRowLayout.assign([b, c, d, e], to: [a, b, c, d])
    #expect(result.rows.map(\.slot) == [1, 2, 3, 0])
    #expect(result.rows.map(\.isShown) == [true, true, true, false])
    #expect(result.unused.isEmpty)
  }

  @Test("Unchanged rows keep their place; rows past the frame are left over")
  func unchanged() {
    let a = [run("a", at: 0)]
    let blank: [TerminalRun] = []
    let result = TerminalRowLayout.assign([a, blank], to: [a, blank, blank, nil])
    #expect(result.rows.map(\.slot) == [0, 1])
    #expect(result.rows.map(\.isShown) == [true, true])
    #expect(result.unused == [2, 3])
  }

  @Test("Identical rows each get a row of their own")
  func identicalRows() {
    let blank: [TerminalRun] = []
    let x = [run("x", at: 0)]
    let result = TerminalRowLayout.assign([blank, blank, blank], to: [x, blank, nil])
    #expect(Set(result.rows.map(\.slot)) == [0, 1, 2])
    #expect(result.rows.filter(\.isShown).count == 1)
  }
}
