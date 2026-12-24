import SwiftTerm
import Testing

@testable import VibeTerminalScreen

@MainActor
@Suite(
  "A terminal's behaviour around its emulator, shared by the views of Windows and Linux (#503)")
struct TerminalScreenTests {
  /// What the screen sent, each with whether the terminal answered it of itself.
  private final class Sent {
    var items: [(text: String, isAnswer: Bool)] = []
    var texts: [String] { items.map(\.text) }
    var allAnswers: Bool { items.allSatisfy { $0.isAnswer } }
    var noAnswers: Bool { items.allSatisfy { !$0.isAnswer } }
  }

  private func recording(_ terminal: TerminalScreen) -> Sent {
    let sent = Sent()
    terminal.onSend = { bytes, isAnswer in
      sent.items.append((String(decoding: bytes, as: UTF8.self), isAnswer))
    }
    return sent
  }

  @Test("An answer to the program's query is the terminal's; a key is the user's (#411)")
  func answersAreTold() {
    let terminal = screen()
    let sent = recording(terminal)
    terminal.feed(Array("\u{1B}[c".utf8)[...])
    terminal.key(TerminalKeyEvent(key: .character("q"), text: "q"))

    #expect(sent.items.count == 2)
    #expect(sent.items[0].isAnswer)
    #expect(sent.items[0].text.hasPrefix("\u{1B}[?"))
    #expect(sent.items[1] == ("q", false))
  }

  @Test("A paste is bracketed once the program asks, sent as it is otherwise")
  func paste() {
    let terminal = screen()
    let sent = recording(terminal)
    terminal.paste("ls\nrm")
    terminal.feed(Array("\u{1B}[?2004h".utf8)[...])
    terminal.paste("ls\nrm")

    #expect(sent.texts == ["ls\nrm", "\u{1B}[200~ls\nrm\u{1B}[201~"])
    #expect(sent.noAnswers)
  }

  @Test("Pasted text is cleaned, its line breaks and tabs kept")
  func pasteCleaned() {
    let terminal = screen()
    let sent = recording(terminal)
    let text = "a\tb\r\nc\u{1B}[31md\u{9B}0me\u{7F}\u{0}é 日本 👩‍💻"
    let cleaned = "a\tb\r\nc[31md0meé 日本 👩‍💻"
    terminal.paste(text)
    terminal.feed(Array("\u{1B}[?2004h".utf8)[...])
    terminal.paste(text)
    terminal.paste("\u{7F}")

    #expect(sent.texts == [cleaned, "\u{1B}[200~\(cleaned)\u{1B}[201~"])
  }

  @Test("Text from a method of input is typed as it is")
  func inputMethod() {
    let terminal = screen()
    let sent = recording(terminal)
    terminal.insert(text: "日本語")
    #expect(sent.texts == ["日本語"])
  }

  @Test("The focus is reported to a program that asked for it, as the terminal's answer")
  func focusReports() {
    let terminal = screen("\u{1B}[?1004h")
    let sent = recording(terminal)
    terminal.setFocused(true)
    terminal.setFocused(true)
    terminal.setFocused(false)
    #expect(sent.texts == ["\u{1B}[I", "\u{1B}[O"])
    #expect(sent.allAnswers)
  }

  // MARK: - The mouse

  @Test("Dragging selects; output clears the selection, as on the Mac")
  func dragSelects() {
    let terminal = screen("hello world")
    terminal.pointerDown(at: Position(col: 0, row: 0))
    terminal.pointerDragged(to: Position(col: 5, row: 0))
    _ = terminal.pointerUp(at: Position(col: 5, row: 0))
    #expect(terminal.selectedText == "hello")

    terminal.feed(Array("!".utf8)[...])
    #expect(terminal.selectedText == nil)
  }

  @Test("Two clicks select a word, three a line; Shift extends")
  func clicksSelect() {
    let terminal = screen("alpha beta gamma\r\nnext")
    terminal.pointerDown(at: Position(col: 7, row: 0), clickCount: 2)
    #expect(terminal.selectedText == "beta")

    terminal.pointerDown(at: Position(col: 2, row: 0), clickCount: 3)
    #expect(terminal.selectedText?.hasPrefix("alpha beta gamma") == true)

    terminal.pointerDown(at: Position(col: 0, row: 0))
    #expect(terminal.selectedText == nil)
  }

  @Test("A program that follows the mouse is told of presses and releases, in its encoding")
  func mouseReports() {
    let terminal = screen("\u{1B}[?1000h\u{1B}[?1006h")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 3, row: 1))
    _ = terminal.pointerUp(at: Position(col: 3, row: 1))

    #expect(sent.texts == ["\u{1B}[<0;4;2M", "\u{1B}[<0;4;2m"])
    #expect(sent.allAnswers)
    #expect(terminal.selectedText == nil)
  }

  @Test("Shift selects under a program that follows the mouse")
  func shiftBypassesReports() {
    let terminal = screen("\u{1B}[?1000h\u{1B}[?1006hword here")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 1, row: 0), modifiers: .shift, clickCount: 2)
    #expect(sent.items.isEmpty)
    #expect(terminal.selectedText == "word")
  }

  @Test("Dragging is told only to a program that tracks it")
  func dragReports() {
    let terminal = screen("\u{1B}[?1002h\u{1B}[?1006h")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 0, row: 0))
    terminal.pointerDragged(to: Position(col: 2, row: 0))
    #expect(sent.texts == ["\u{1B}[<0;1;1M", "\u{1B}[<32;3;1M"])
  }

  @Test("Every motion is told to a program that asked for all of them")
  func motionReports() {
    let terminal = screen("\u{1B}[?1003h\u{1B}[?1006h")
    let sent = recording(terminal)
    terminal.pointerMoved(to: Position(col: 4, row: 2))
    #expect(sent.texts == ["\u{1B}[<35;5;3M"])
  }

  // MARK: Links

  @Test("A click on a link asks to open it; Ctrl opens at once; a drag does not")
  func linkClicks() {
    let terminal = screen("go to https://example.com/page now")
    #expect(
      terminal.pointerUp(at: Position(col: 10, row: 0))
        == .link("https://example.com/page", opensAtOnce: false))
    #expect(
      terminal.pointerUp(at: Position(col: 10, row: 0), modifiers: .control)
        == .link("https://example.com/page", opensAtOnce: true))
    #expect(terminal.pointerUp(at: Position(col: 1, row: 0)) == .none)

    terminal.pointerDown(at: Position(col: 8, row: 0))
    terminal.pointerDragged(to: Position(col: 12, row: 0))
    #expect(terminal.pointerUp(at: Position(col: 12, row: 0)) == .none)
  }

  @Test("Under a program that follows the mouse a link opens with Ctrl only, ⌘ on the Mac")
  func linkUnderMouseReporting() {
    let terminal = screen("\u{1B}[?1000h\u{1B}[?1006hhttps://example.com")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 3, row: 0))
    #expect(terminal.pointerUp(at: Position(col: 3, row: 0)) == .none)
    #expect(sent.items.count == 2)
    #expect(
      terminal.pointerUp(at: Position(col: 3, row: 0), modifiers: .super, platformModifier: .super)
        == .link("https://example.com", opensAtOnce: true))
  }

  @Test("The link under the pointer is underlined across its cells, and only it")
  func linkHover() {
    let terminal = screen("see https://example.com/x here", columns: 40)
    terminal.pointerMoved(to: Position(col: 10, row: 0))
    #expect(terminal.linkHighlight == [TerminalRowSpan(row: 0, columns: 4..<25)])
    #expect(terminal.frame().rows[0].filter(\.isLink).map(\.text) == ["https://example.com/x"])

    terminal.pointerMoved(to: Position(col: 1, row: 0))
    #expect(terminal.linkHighlight.isEmpty)
  }

  @Test("A link wrapped over two rows is underlined on both")
  func wrappedLinkHover() {
    let terminal = screen("see https://example.com/x here")
    terminal.pointerMoved(to: Position(col: 2, row: 1))
    #expect(
      terminal.linkHighlight == [
        TerminalRowSpan(row: 0, columns: 4..<20), TerminalRowSpan(row: 1, columns: 0..<5),
      ])
  }

  @Test("An OSC 8 link opens its address, not its text")
  func explicitLinkAddress() {
    let terminal = screen("\u{1B}]8;;https://example.com/doc\u{07}the docs\u{1B}]8;;\u{07}")
    #expect(terminal.link(at: Position(col: 2, row: 0)) == "https://example.com/doc")
  }

  // MARK: The wheel

  @Test("The wheel scrolls the history on the main screen")
  func wheelScrollsHistory() {
    let terminal = screen((1...10).map(String.init).joined(separator: "\r\n"))
    terminal.wheel(lines: -2, at: Position(col: 0, row: 0))
    #expect(terminal.scrollPosition.top == 4)
    terminal.wheel(lines: 5, at: Position(col: 0, row: 0))
    #expect(terminal.scrollPosition.top == 6)
  }

  @Test("On a full-screen program's screen the wheel sends arrows, unless it turned that off")
  func wheelOnAlternateScreen() {
    let terminal = screen("\u{1B}[?1049h")
    let sent = recording(terminal)
    terminal.wheel(lines: -2, at: Position(col: 0, row: 0))
    terminal.feed(Array("\u{1B}[?1h".utf8)[...])
    terminal.wheel(lines: 1, at: Position(col: 0, row: 0))
    terminal.feed(Array("\u{1B}[?1007l".utf8)[...])
    terminal.wheel(lines: 1, at: Position(col: 0, row: 0))
    #expect(sent.texts == ["\u{1B}[A", "\u{1B}[A", "\u{1B}OB"])
  }

  @Test("A program that follows the mouse is told of the wheel")
  func wheelReports() {
    let terminal = screen("\u{1B}[?1000h\u{1B}[?1006h")
    let sent = recording(terminal)
    terminal.wheel(lines: -1, at: Position(col: 1, row: 1))
    terminal.wheel(lines: 2, at: Position(col: 1, row: 1))
    #expect(sent.texts == ["\u{1B}[<64;2;2M", "\u{1B}[<65;2;2M", "\u{1B}[<65;2;2M"])
  }

  // MARK: What the program says

  @Test("Ctrl-click on a link under a program that follows the mouse tells it nothing")
  func modifierClickOnLinkUnderMouseReporting() {
    let terminal = screen("\u{1B}[?1000h\u{1B}[?1006hhttps://example.com")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 3, row: 0), modifiers: .control)
    #expect(
      terminal.pointerUp(at: Position(col: 3, row: 0), modifiers: .control)
        == .link("https://example.com", opensAtOnce: true))
    #expect(sent.items.isEmpty)
  }

  @Test("X10 is told of the release only, as SwiftTerm's Mac view tells it")
  func x10() {
    let terminal = screen("\u{1B}[?9h")
    let sent = recording(terminal)
    terminal.pointerDown(at: Position(col: 0, row: 0))
    _ = terminal.pointerUp(at: Position(col: 0, row: 0))
    #expect(sent.items.count == 1)
  }

  @Test("A key that clears the selection asks for a redraw")
  func keyClearsSelection() {
    let terminal = screen("word")
    terminal.pointerDown(at: Position(col: 1, row: 0), clickCount: 2)
    _ = terminal.frame()
    terminal.key(TerminalKeyEvent(key: .up))
    #expect(terminal.selectedText == nil)
    #expect(terminal.needsDisplay)
  }

  @Test("A shell's folder, a title, a bell and a copy reach the view")
  func programReports() {
    let terminal = screen()
    var directory: String?
    var title: String?
    var bells = 0
    var copied: [UInt8] = []
    terminal.onDirectory = { directory = $0 }
    terminal.onTitle = { title = $0 }
    terminal.onBell = { bells += 1 }
    terminal.onClipboardCopy = { copied = Array($0) }
    terminal.feed(
      Array(
        "\u{1B}]7;file://host/tmp/work\u{07}\u{1B}]0;vim\u{07}\u{07}\u{1B}]52;c;aGk=\u{07}".utf8)[
          ...])

    #expect(directory?.hasSuffix("/tmp/work") == true)
    #expect(title == "vim")
    #expect(bells == 1)
    #expect(copied == Array("hi".utf8))
  }

  @Test("Select all, then the whole buffer is the selection's")
  func selectAll() {
    let terminal = screen("one\r\ntwo")
    terminal.selectAll()
    #expect(terminal.selectedText?.contains("one") == true)
    #expect(terminal.selectedText?.contains("two") == true)
    terminal.clearSelection()
    #expect(terminal.selectedText == nil)
  }

  @Test("A reset starts over from an empty screen and history")
  func reset() {
    let terminal = screen((1...10).map(String.init).joined(separator: "\r\n"))
    terminal.reset()
    #expect(terminal.frame().lines == ["", "", "", ""])
    #expect(terminal.scrollPosition.total == 4)
  }
}
