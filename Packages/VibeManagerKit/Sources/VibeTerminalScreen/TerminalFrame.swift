import SwiftTerm

/// One character as drawn: where it stands in the grid and how many cells it covers.
///
/// A view places every character at its own cell rather than letting a font lay a line out: CJK
/// and emoji cover two cells whatever width the fallback font gives them, and a letter with its
/// combining marks covers one, so the grid stays aligned (#503).
public struct TerminalGlyph: Hashable, Sendable {
  /// The first cell it covers.
  public var column: Int
  /// One, or two for a wide character.
  public var width: Int
  /// One grapheme: a letter with its combining marks, an emoji sequence.
  public var text: String

  public init(column: Int, width: Int, text: String) {
    self.column = column
    self.width = width
    self.text = text
  }
}

/// Cells side by side drawn alike: one background, one font, one colour.
public struct TerminalRun: Hashable, Sendable {
  /// The first cell it covers.
  public var column: Int
  /// How many cells it covers, its background included.
  public var width: Int
  public var style: TerminalCellStyle
  /// Its characters; blank cells have none.
  public var glyphs: [TerminalGlyph]
  /// Underlined as an address: an OSC 8 link, or the link under the pointer.
  public var isLink: Bool

  public init(
    column: Int, width: Int, style: TerminalCellStyle, glyphs: [TerminalGlyph], isLink: Bool = false
  ) {
    self.column = column
    self.width = width
    self.style = style
    self.glyphs = glyphs
    self.isLink = isLink
  }

  /// The run's characters, blank cells read as spaces: what a test or a screen reader reads.
  public var text: String {
    var result = ""
    var next = column
    for glyph in glyphs {
      result += String(repeating: " ", count: max(0, glyph.column - next)) + glyph.text
      next = glyph.column + glyph.width
    }
    return result + String(repeating: " ", count: max(0, column + width - next))
  }
}

/// The cursor as drawn.
public struct TerminalCursor: Hashable, Sendable {
  public enum Shape: Hashable, Sendable {
    case block
    case underline
    case bar
  }

  public var column: Int
  public var row: Int
  public var shape: Shape
  public var blinks: Bool
  /// Drawn hollow when the terminal does not hold the keyboard, as the Mac's view draws it.
  public var isHollow: Bool
  /// What the cell under it holds, drawn in the background's colour over a full block.
  public var glyph: TerminalGlyph?
  public var color: TerminalRGB

  public init(
    column: Int, row: Int, shape: Shape, blinks: Bool, isHollow: Bool, glyph: TerminalGlyph?,
    color: TerminalRGB
  ) {
    self.column = column
    self.row = row
    self.shape = shape
    self.blinks = blinks
    self.isHollow = isHollow
    self.glyph = glyph
    self.color = color
  }
}

/// What a terminal shows at one moment, read out for a view to draw: each row of the viewport as
/// runs of cells drawn alike, the selection painted in, the cursor. It holds values only: a view
/// draws it without reaching into the emulator.
public struct TerminalFrame: Hashable, Sendable {
  public var columns: Int
  public var rows: [[TerminalRun]]
  public var cursor: TerminalCursor?
  public var background: TerminalRGB
  public var foreground: TerminalRGB

  public init(
    columns: Int, rows: [[TerminalRun]], cursor: TerminalCursor?, background: TerminalRGB,
    foreground: TerminalRGB
  ) {
    self.columns = columns
    self.rows = rows
    self.cursor = cursor
    self.background = background
    self.foreground = foreground
  }

  /// Each row's text, blanks included up to its last character: for tests and comparisons.
  public var lines: [String] {
    rows.map { runs in
      let text = runs.map(\.text).joined()
      return String(text.reversed().drop { $0 == " " }.reversed())
    }
  }
}

/// A range of cells on one row of the viewport.
public struct TerminalRowSpan: Hashable, Sendable {
  public var row: Int
  public var columns: Range<Int>

  public init(row: Int, columns: Range<Int>) {
    self.row = row
    self.columns = columns
  }
}

extension TerminalFrame {
  /// Reads the viewport of `terminal`: the rows from the place it is scrolled to.
  ///
  /// - Parameters:
  ///   - selection: the selected cells, in buffer coordinates, start before end.
  ///   - linkHighlight: cells underlined as the link under the pointer.
  ///   - cursor: how the cursor is drawn, `nil` when hidden or scrolled out of sight.
  static func read(
    _ terminal: Terminal, palette: TerminalPalette, selection: (start: Position, end: Position)?,
    linkHighlight: [TerminalRowSpan],
    cursor: (shape: TerminalCursor.Shape, blinks: Bool, hollow: Bool)?
  ) -> TerminalFrame {
    let buffer = terminal.buffer
    let top = buffer.yDisp
    var rows: [[TerminalRun]] = []
    rows.reserveCapacity(terminal.rows)
    for row in 0..<terminal.rows {
      guard let line = terminal.getLine(row: row) else {
        rows.append([])
        continue
      }
      let selected = selectedColumns(
        onBufferRow: top + row, columns: terminal.cols, selection: selection)
      let highlighted = linkHighlight.filter { $0.row == row }.map(\.columns)
      rows.append(
        runs(
          of: line, in: terminal, palette: palette, selected: selected, highlighted: highlighted))
    }
    var drawnCursor: TerminalCursor?
    // The cursor is on the screen's last rows: out of sight while the view is scrolled back.
    let cursorRow = buffer.y + (terminal.lineCount - terminal.rows) - top
    if let cursor, (0..<terminal.rows).contains(cursorRow) {
      let column = min(max(buffer.x, 0), terminal.cols - 1)
      let glyph = terminal.getLine(row: cursorRow).flatMap {
        glyphAt(column: column, of: $0, in: terminal)
      }
      drawnCursor = TerminalCursor(
        column: column, row: cursorRow, shape: cursor.shape, blinks: cursor.blinks,
        isHollow: cursor.hollow, glyph: glyph, color: palette.cursor ?? palette.foreground)
    }
    return TerminalFrame(
      columns: terminal.cols, rows: rows, cursor: drawnCursor, background: palette.background,
      foreground: palette.foreground)
  }

  /// The columns of buffer row `row` inside the selection, which runs from its start to its end in
  /// reading order.
  static func selectedColumns(
    onBufferRow row: Int, columns: Int, selection: (start: Position, end: Position)?
  ) -> Range<Int>? {
    guard let selection else { return nil }
    let (start, end) = selection
    guard row >= start.row, row <= end.row else { return nil }
    let first = row == start.row ? max(0, start.col) : 0
    // An end on the last column paints it, as the Mac's view does (a line selected whole).
    let last = row == end.row ? (end.col >= columns - 1 ? columns : max(0, end.col)) : columns
    return first < last ? first..<last : nil
  }

  private static func glyphAt(column: Int, of line: BufferLine, in terminal: Terminal)
    -> TerminalGlyph?
  {
    guard column < line.count else { return nil }
    let cell = line[column]
    guard cell.width > 0, let text = drawnText(of: cell, in: terminal) else { return nil }
    return TerminalGlyph(column: column, width: Int(cell.width), text: text)
  }

  /// What a cell draws, `nil` for a blank: a cell never written reads as NUL.
  private static func drawnText(of cell: CharData, in terminal: Terminal) -> String? {
    let character = terminal.getCharacter(for: cell)
    guard character != " ", character != "\u{0}" else { return nil }
    return String(character)
  }

  private static func runs(
    of line: BufferLine, in terminal: Terminal, palette: TerminalPalette, selected: Range<Int>?,
    highlighted: [Range<Int>]
  ) -> [TerminalRun] {
    var runs: [TerminalRun] = []
    let columns = min(terminal.cols, line.count)
    var column = 0
    while column < columns {
      let cell = line[column]
      let width = max(1, Int(cell.width))
      var style = palette.style(of: cell.attribute)
      // A wide character is selected when either of its cells is.
      let isSelected = selected?.overlaps(column..<(column + width)) ?? false
      if isSelected { style.background = palette.selection }
      let isLink = cell.hasPayload || highlighted.contains { $0.contains(column) }
      var glyphs: [TerminalGlyph] = []
      if let text = drawnText(of: cell, in: terminal) {
        glyphs.append(TerminalGlyph(column: column, width: width, text: text))
      }
      if var last = runs.last, last.style == style, last.isLink == isLink,
        last.column + last.width == column
      {
        last.width += width
        last.glyphs += glyphs
        runs[runs.count - 1] = last
      } else {
        runs.append(
          TerminalRun(column: column, width: width, style: style, glyphs: glyphs, isLink: isLink))
      }
      column += width
    }
    return runs
  }
}
