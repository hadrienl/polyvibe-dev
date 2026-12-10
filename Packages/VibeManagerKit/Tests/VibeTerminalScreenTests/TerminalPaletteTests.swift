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

  @Test("The numbered colours are the emulator's, derived from the view's own pair")
  func emulatorColors() {
    let terminal = screen()
    #expect(terminal.palette.ansi.count == 256)
    // SwiftTerm installs Terminal.app's sixteen, and derives the rest from them and the pair.
    #expect(terminal.palette.ansi[1] == TerminalRGB(SwiftTerm.Color.terminalAppColors[1]))
    #expect(terminal.palette.ansi[196] != TerminalPalette.standardColors[196])
    let light = terminal.palette.ansi[240]
    terminal.setTheme(.dark)
    #expect(terminal.palette.foreground == TerminalPalette.dark.foreground)
    #expect(terminal.palette.ansi[240] != light)
  }

  @Test("The colours the program draws with are those the emulator answers it")
  func colorsMatchTheEmulator() {
    let terminal = screen()
    var answer = ""
    terminal.onSend = { bytes, _ in answer += String(decoding: bytes, as: UTF8.self) }
    terminal.feed(Array("\u{1B}]4;100;?\u{07}".utf8)[...])
    let spec = answer.components(separatedBy: ";").last?.prefix { $0 != "\u{1B}" && $0 != "\u{07}" }
    let color = spec.flatMap { SwiftTerm.Color.parse(String($0)) }
    #expect(color.map(TerminalRGB.init) == terminal.palette.ansi[100])
  }

  @Test("A colour by number, and a colour by value")
  func colorDepths() {
    let ansi = screen().palette.ansi
    #expect(style("\u{1B}[38;5;208m").foreground == ansi[208])
    #expect(style("\u{1B}[48;5;27m").background == ansi[27])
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

    // A new background rebuilds the emulator's palette, the colours set by number with it: what
    // is drawn follows.
    terminal.feed(Array("\u{1B}]11;rgb:00/00/00\u{07}".utf8)[...])
    #expect(terminal.palette.ansi[1] == TerminalRGB(SwiftTerm.Color.terminalAppColors[1]))
    terminal.feed(Array("\u{1B}]4;1;rgb:ab/cd/ef\u{07}".utf8)[...])

    terminal.feed(Array("\u{1B}]104\u{07}".utf8)[...])
    #expect(terminal.palette.ansi[1] == TerminalRGB(SwiftTerm.Color.terminalAppColors[1]))
  }

  @Test("A colour read back never cuts the program's next sequence short")
  func colorReadWaitsForABoundary() {
    let terminal = screen()
    terminal.feed(Array("\u{1B}]4;1;rgb:ab/cd/ef\u{07}\u{1B}[3".utf8)[...])
    terminal.feed(Array("1mX".utf8)[...])
    #expect(terminal.frame().lines[0] == "X")
    #expect(terminal.palette.ansi[1] == TerminalRGB(0xABCDEF))
  }

  @Test("A reset brings back the view's colours")
  func resetColors() {
    let terminal = screen("\u{1B}]11;rgb:44/55/66\u{07}\u{1B}]4;1;rgb:ab/cd/ef\u{07}")
    terminal.reset()
    #expect(terminal.palette.background == TerminalPalette.light.background)
    #expect(terminal.palette.ansi[1] == TerminalRGB(SwiftTerm.Color.terminalAppColors[1]))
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
