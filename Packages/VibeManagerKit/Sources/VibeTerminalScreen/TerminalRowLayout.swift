/// What a view that lays a row's text out with a font, element by element, needs from a frame
/// (#763): the row's text grouped into as few blocks as keep the grid, and which of the rows it
/// already shows can show each row of the next frame. The Windows view draws with XAML elements,
/// each costing a layout of its own.
public enum TerminalRowLayout {
  /// Text laid out as one block: plain ASCII side by side, spaced to the cell's pitch, in one or
  /// more styles; or a single other glyph, centred in its cells.
  public struct TextBlock: Hashable, Sendable {
    /// The first cell it covers.
    public var column: Int
    /// The cells a single glyph is centred in; `nil` for plain ASCII.
    public var centredIn: Int?
    public var spans: [Span]

    public init(column: Int, centredIn: Int?, spans: [Span]) {
      self.column = column
      self.centredIn = centredIn
      self.spans = spans
    }
  }

  /// Text of one style within a block.
  public struct Span: Hashable, Sendable {
    public var text: String
    public var color: TerminalRGB
    public var bold: Bool
    public var italic: Bool

    public init(text: String, color: TerminalRGB, bold: Bool, italic: Bool) {
      self.text = text
      self.color = color
      self.bold = bold
      self.italic = italic
    }
  }

  /// The row's text in blocks. Plain ASCII goes on across runs and blank cells, which become
  /// spaces, until another glyph; a box character (`TerminalBoxDrawing`) ends a block and is
  /// left to the view, as is a block of spaces alone.
  public static func textBlocks(of runs: [TerminalRun]) -> [TextBlock] {
    var blocks: [TextBlock] = []
    var current: TextBlock?
    var end = 0
    func close() {
      defer { current = nil }
      // Spaces at the end draw nothing: XAML would only lay them out.
      guard var block = current else { return }
      while let last = block.spans.last {
        let text = last.text
        guard let lastLetter = text.lastIndex(where: { $0 != " " }) else {
          block.spans.removeLast()
          continue
        }
        block.spans[block.spans.count - 1].text = String(text[...lastLetter])
        break
      }
      if !block.spans.isEmpty { blocks.append(block) }
    }
    for run in runs {
      let style = Span(
        text: "", color: run.style.foreground, bold: run.style.bold, italic: run.style.italic)
      for glyph in run.glyphs {
        guard isPlainASCII(glyph) else {
          close()
          guard TerminalBoxDrawing.shape(of: glyph) == nil, glyph.text != " " else { continue }
          var span = style
          span.text = glyph.text
          blocks.append(TextBlock(column: glyph.column, centredIn: glyph.width, spans: [span]))
          continue
        }
        if var block = current, glyph.column >= end {
          // Blank cells, which have no glyph: spaces, in whatever style.
          block.spans[block.spans.count - 1].text += String(
            repeating: " ", count: glyph.column - end)
          if let last = block.spans.last, last.color == style.color, last.bold == style.bold,
            last.italic == style.italic
          {
            block.spans[block.spans.count - 1].text += glyph.text
          } else {
            var span = style
            span.text = glyph.text
            block.spans.append(span)
          }
          current = block
        } else {
          close()
          var span = style
          span.text = glyph.text
          current = TextBlock(column: glyph.column, centredIn: nil, spans: [span])
        }
        end = glyph.column + 1
      }
    }
    close()
    return blocks
  }

  /// One cell, a printable ASCII character: one advance of a monospaced font.
  public static func isPlainASCII(_ glyph: TerminalGlyph) -> Bool {
    guard glyph.width == 1, glyph.text.utf8.count == 1, let byte = glyph.text.utf8.first else {
      return false
    }
    return byte >= 0x20 && byte < 0x7F
  }

  /// Where each row of a frame goes among the view's rows, each showing `shown` runs (`nil`:
  /// nothing known): the row that shows it already, at its place or — the screen scrolled —
  /// elsewhere; or else one left over, whose elements the view changes. `shown` has as many rows
  /// as `rows` at least.
  ///
  /// - Returns: for each row, the view's row and whether it shows it already; and the view's rows
  ///   left over, past the frame's.
  public static func assign(_ rows: [[TerminalRun]], to shown: [[TerminalRun]?]) -> (
    rows: [(slot: Int, isShown: Bool)], unused: [Int]
  ) {
    precondition(shown.count >= rows.count, "fewer rows in the view than in the frame")
    var assigned = [(slot: Int, isShown: Bool)?](repeating: nil, count: rows.count)
    var free: [Int] = []
    for slot in shown.indices {
      if slot < rows.count, shown[slot] == rows[slot] {
        assigned[slot] = (slot, true)
      } else {
        free.append(slot)
      }
    }
    var showing: [[TerminalRun]: [Int]] = [:]
    for slot in free.reversed() {
      if let runs = shown[slot] { showing[runs, default: []].append(slot) }
    }
    var taken = Set<Int>()
    for index in rows.indices where assigned[index] == nil {
      guard var slots = showing[rows[index]], let slot = slots.popLast() else { continue }
      showing[rows[index]] = slots
      assigned[index] = (slot, true)
      taken.insert(slot)
    }
    var others = free.filter { !taken.contains($0) }
    for index in rows.indices where assigned[index] == nil {
      assigned[index] = (others.removeFirst(), false)
    }
    return (assigned.map { $0 ?? (0, false) }, others)
  }
}
