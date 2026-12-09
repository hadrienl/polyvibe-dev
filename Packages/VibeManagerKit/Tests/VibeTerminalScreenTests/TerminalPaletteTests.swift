import SwiftTerm
import Testing

@testable import VibeTerminalScreen

@MainActor
@Suite("The colours and styles a cell is drawn with (#503)")
struct TerminalPaletteTests {
  private let palette = TerminalPalette.dark

  private func style(_ sequence: String) -> TerminalCellStyle {
    screen("\(sequence)X").frame().rows[0][0].style
  }

  @Test("The 256 colours are SwiftTerm's sixteen, xterm's cube and its greys")
  func standardColors() {
    let colors = TerminalPalette.standardColors
    #expect(colors.count == 256)
    #expect(colors[16] == TerminalRGB(0x000000))
    #expect(colors[196] == TerminalRGB(0xFF0000))
    #expect(colors[231] == TerminalRGB(0xFFFFFF))
    #expect(colors[232] == TerminalRGB(0x080808))
    #expect(colors[255] == TerminalRGB(0xEEEEEE))
    #expect(colors[1] == TerminalRGB(SwiftTerm.Color.defaultInstalledColors[1]))
  }

  @Test("A colour by number, and a colour by value")
  func colorDepths() {
    let light = TerminalPalette.light
    #expect(style("\u{1B}[38;5;208m").foreground == light.ansi[208])
    #expect(style("\u{1B}[48;5;27m").background == light.ansi[27])
    #expect(style("\u{1B}[38;2;12;34;56m").foreground == TerminalRGB(red: 12, green: 34, blue: 56))
    #expect(
      style("\u{1B}[48;2;200;100;0m").background == TerminalRGB(red: 200, green: 100, blue: 0))
  }

  @Test("The default background is the view's, not painted")
  func defaultBackground() {
    let plain = style("")
    #expect(plain.background == nil)
    #expect(plain.foreground == TerminalPalette.light.foreground)
  }

  @Test("Reverse video swaps the default pair")
  func inverse() {
    let resolved = palette.style(of: attribute("\u{1B}[7m"))
    #expect(resolved.foreground == palette.background)
    #expect(resolved.background == palette.foreground)
  }

  @Test("Bold brightens the eight first colours only")
  func boldIsBright() {
    #expect(palette.style(of: attribute("\u{1B}[1;32m")).foreground == palette.ansi[10])
    #expect(palette.style(of: attribute("\u{1B}[1;38;5;100m")).foreground == palette.ansi[100])
    var plain = palette
    plain.boldIsBright = false
    #expect(plain.style(of: attribute("\u{1B}[1;32m")).foreground == palette.ansi[2])
  }

  @Test("Dim text goes halfway to its background")
  func dim() {
    let resolved = palette.style(of: attribute("\u{1B}[2;38;2;200;200;200;48;2;0;0;0m"))
    #expect(resolved.foreground == TerminalRGB(red: 100, green: 100, blue: 100))
  }

  @Test("Underlines keep their style and colour, struck text and italics their flags")
  func decorations() {
    #expect(palette.style(of: attribute("\u{1B}[4m")).underline == .single)
    #expect(palette.style(of: attribute("\u{1B}[4:3m")).underline == .curly)
    #expect(palette.style(of: attribute("\u{1B}[4:2m")).underline == .double)
    let colored = palette.style(of: attribute("\u{1B}[4;58;2;255;0;0m"))
    #expect(colored.underlineColor == TerminalRGB(0xFF0000))
    #expect(palette.style(of: attribute("\u{1B}[9m")).strikethrough)
    #expect(palette.style(of: attribute("\u{1B}[3m")).italic)
    #expect(palette.style(of: attribute("")).underline == nil)
  }

  @Test("Hidden text is drawn in its background's colour")
  func invisible() {
    let resolved = palette.style(of: attribute("\u{1B}[8m"))
    #expect(resolved.foreground == palette.background)
  }

  @Test("A program's own default colours and numbered colours reach the palette")
  func programColors() {
    let terminal = screen()
    terminal.feed(Array("\u{1B}]10;rgb:11/22/33\u{07}\u{1B}]11;rgb:44/55/66\u{07}".utf8)[...])
    #expect(terminal.palette.foreground == TerminalRGB(0x112233))
    #expect(terminal.palette.background == TerminalRGB(0x445566))

    terminal.feed(Array("\u{1B}]4;1;rgb:ab/cd/ef\u{07}".utf8)[...])
    #expect(terminal.palette.ansi[1] == TerminalRGB(0xABCDEF))

    terminal.feed(Array("\u{1B}]104\u{07}".utf8)[...])
    #expect(terminal.palette.ansi[1] == TerminalPalette.standardColors[1])
  }

  @Test("Reading the numbered colours back sends the program nothing")
  func colorQueryStaysHere() {
    let terminal = screen()
    var sent: [[UInt8]] = []
    terminal.onSend = { bytes, _ in sent.append(bytes) }
    terminal.feed(Array("\u{1B}]4;2;rgb:01/02/03\u{07}".utf8)[...])
    #expect(sent.isEmpty)
  }

  /// The attribute of the first cell once `sequence` and a letter are written.
  private func attribute(_ sequence: String) -> Attribute {
    let terminal = screen("\(sequence)X")
    return terminal.terminal.getCharData(col: 0, row: 0)?.attribute ?? Attribute.empty
  }
}
