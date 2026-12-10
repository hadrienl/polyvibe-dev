import Testing

@testable import VibeTerminalScreen

@Suite("Box characters drawn as the cell's own (#503)")
struct TerminalBoxDrawingTests {
  private func glyph(_ text: String, width: Int = 1) -> TerminalGlyph {
    TerminalGlyph(column: 0, width: width, text: text)
  }

  @Test("Lines go from the centre to the edges they name, light or heavy")
  func lines() {
    #expect(TerminalBoxDrawing.shape(of: glyph("─")) == .lines(left: 1, right: 1, up: 0, down: 0))
    #expect(TerminalBoxDrawing.shape(of: glyph("┃")) == .lines(left: 0, right: 0, up: 2, down: 2))
    #expect(TerminalBoxDrawing.shape(of: glyph("┌")) == .lines(left: 0, right: 1, up: 0, down: 1))
    #expect(TerminalBoxDrawing.shape(of: glyph("┘")) == .lines(left: 1, right: 0, up: 1, down: 0))
    #expect(TerminalBoxDrawing.shape(of: glyph("╋")) == .lines(left: 2, right: 2, up: 2, down: 2))
  }

  @Test("The full and half blocks cover their part of the cell")
  func blocks() {
    #expect(TerminalBoxDrawing.shape(of: glyph("█")) == .block(top: 0, height: 1))
    #expect(TerminalBoxDrawing.shape(of: glyph("▀")) == .block(top: 0, height: 0.5))
    #expect(TerminalBoxDrawing.shape(of: glyph("▄")) == .block(top: 0.5, height: 0.5))
  }

  @Test("Everything else is left to the font")
  func others() {
    #expect(TerminalBoxDrawing.shape(of: glyph("a")) == nil)
    #expect(TerminalBoxDrawing.shape(of: glyph("═")) == nil)
    #expect(TerminalBoxDrawing.shape(of: glyph("漢", width: 2)) == nil)
    #expect(TerminalBoxDrawing.shape(of: glyph("─\u{301}")) == nil)
  }
}
