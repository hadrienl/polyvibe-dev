/// The characters a terminal's view draws as shapes of the cell rather than with the font, so that
/// they meet from one cell to the next whatever the font's line height (#503): ─ │ and their
/// corners, crossings and tees, light and heavy, and the full and half blocks. Each view draws
/// them with its own toolkit, the same.
public enum TerminalBoxDrawing {
  public enum Shape: Hashable, Sendable {
    /// A block across the cell's width, from `top` down `height`, in fractions of its height.
    case block(top: Double, height: Double)
    /// Lines from the cell's centre to its edges, each 0 for none, 1 light or 2 heavy.
    case lines(left: Int, right: Int, up: Int, down: Int)
  }

  /// How `glyph` is drawn, or nil if the font draws it.
  public static func shape(of glyph: TerminalGlyph) -> Shape? {
    guard glyph.width == 1, glyph.text.unicodeScalars.count == 1,
      let scalar = glyph.text.unicodeScalars.first
    else { return nil }
    return shape(of: scalar)
  }

  public static func shape(of scalar: Unicode.Scalar) -> Shape? {
    switch scalar.value {
    case 0x2588: .block(top: 0, height: 1)  // █
    case 0x2580: .block(top: 0, height: 0.5)  // ▀
    case 0x2584: .block(top: 0.5, height: 0.5)  // ▄
    case 0x2500: .lines(left: 1, right: 1, up: 0, down: 0)  // ─
    case 0x2501: .lines(left: 2, right: 2, up: 0, down: 0)  // ━
    case 0x2502: .lines(left: 0, right: 0, up: 1, down: 1)  // │
    case 0x2503: .lines(left: 0, right: 0, up: 2, down: 2)  // ┃
    case 0x250C: .lines(left: 0, right: 1, up: 0, down: 1)  // ┌
    case 0x250F: .lines(left: 0, right: 2, up: 0, down: 2)  // ┏
    case 0x2510: .lines(left: 1, right: 0, up: 0, down: 1)  // ┐
    case 0x2513: .lines(left: 2, right: 0, up: 0, down: 2)  // ┓
    case 0x2514: .lines(left: 0, right: 1, up: 1, down: 0)  // └
    case 0x2517: .lines(left: 0, right: 2, up: 2, down: 0)  // ┗
    case 0x2518: .lines(left: 1, right: 0, up: 1, down: 0)  // ┘
    case 0x251B: .lines(left: 2, right: 0, up: 2, down: 0)  // ┛
    case 0x251C: .lines(left: 0, right: 1, up: 1, down: 1)  // ├
    case 0x2523: .lines(left: 0, right: 2, up: 2, down: 2)  // ┣
    case 0x2524: .lines(left: 1, right: 0, up: 1, down: 1)  // ┤
    case 0x252B: .lines(left: 2, right: 0, up: 2, down: 2)  // ┫
    case 0x252C: .lines(left: 1, right: 1, up: 0, down: 1)  // ┬
    case 0x2533: .lines(left: 2, right: 2, up: 0, down: 2)  // ┳
    case 0x2534: .lines(left: 1, right: 1, up: 1, down: 0)  // ┴
    case 0x253B: .lines(left: 2, right: 2, up: 2, down: 0)  // ┻
    case 0x253C: .lines(left: 1, right: 1, up: 1, down: 1)  // ┼
    case 0x254B: .lines(left: 2, right: 2, up: 2, down: 2)  // ╋
    case 0x2574: .lines(left: 1, right: 0, up: 0, down: 0)  // ╴
    case 0x2575: .lines(left: 0, right: 0, up: 1, down: 0)  // ╵
    case 0x2576: .lines(left: 0, right: 1, up: 0, down: 0)  // ╶
    case 0x2577: .lines(left: 0, right: 0, up: 0, down: 1)  // ╷
    default: nil
    }
  }
}
