import SwiftTerm
import Testing

@testable import VibeTerminalScreen

@Suite("Keys told to the program, as the Mac's view sends them (#503)")
struct TerminalKeyEncoderTests {
  typealias Key = TerminalKeyEvent.Key

  private func sent(
    _ key: Key, _ modifiers: TerminalModifiers = [], text: String? = nil,
    encoder: TerminalKeyEncoder = TerminalKeyEncoder()
  ) -> String? {
    guard
      case .send(let bytes) = encoder.action(
        for: TerminalKeyEvent(key: key, modifiers: modifiers, text: text))
    else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  @Test(
    "xterm's sequences for the keys that type nothing",
    arguments: [
      (Key.up, "\u{1B}[A"), (.down, "\u{1B}[B"), (.right, "\u{1B}[C"), (.left, "\u{1B}[D"),
      (.home, "\u{1B}[H"), (.end, "\u{1B}[F"), (.insert, "\u{1B}[2~"), (.delete, "\u{1B}[3~"),
      (.escape, "\u{1B}"), (.enter, "\r"), (.tab, "\t"), (.backspace, "\u{7F}"),
      (.function(1), "\u{1B}OP"), (.function(4), "\u{1B}OS"), (.function(5), "\u{1B}[15~"),
      (.function(6), "\u{1B}[17~"), (.function(10), "\u{1B}[21~"), (.function(11), "\u{1B}[23~"),
      (.function(12), "\u{1B}[24~"),
    ])
  func legacyKeys(_ key: Key, _ expected: String) {
    #expect(sent(key) == expected)
  }

  @Test("The application's cursor keys are SS3")
  func applicationCursor() {
    let encoder = TerminalKeyEncoder(applicationCursor: true)
    #expect(sent(.up, encoder: encoder) == "\u{1B}OA")
    #expect(sent(.home, encoder: encoder) == "\u{1B}OH")
  }

  @Test("Modifiers ride in xterm's parameter")
  func modifiedKeys() {
    #expect(sent(.up, .shift) == "\u{1B}[1;2A")
    #expect(sent(.left, .control) == "\u{1B}[1;5D")
    #expect(sent(.delete, [.control, .shift]) == "\u{1B}[3;6~")
    #expect(sent(.function(1), .alt) == "\u{1B}[1;3P")
    #expect(sent(.function(5), .control) == "\u{1B}[15;5~")
    #expect(sent(.tab, .shift) == "\u{1B}[Z")
  }

  @Test("Alt alone on the arrows moves by word, as the Mac's view sends it")
  func altArrows() {
    #expect(sent(.left, .alt) == "\u{1B}b")
    #expect(sent(.right, .alt) == "\u{1B}f")
  }

  @Test("Ctrl makes control codes, Alt puts an escape before the key")
  func controlAndMeta() {
    #expect(sent(.character("c"), .control, text: "c") == "\u{03}")
    #expect(sent(.character("a"), .control) == "\u{01}")
    #expect(sent(.character(" "), .control) == "\u{00}")
    #expect(sent(.character("["), .control) == "\u{1B}")
    #expect(sent(.character("\\"), .control) == "\u{1C}")
    #expect(sent(.character("/"), .control) == "\u{1F}")
    #expect(sent(.character("x"), .alt, text: "x") == "\u{1B}x")
    #expect(sent(.character("x"), [.alt, .control]) == "\u{1B}\u{18}")
    #expect(sent(.backspace, .control) == "\u{08}")
    #expect(sent(.backspace, .alt) == "\u{1B}\u{7F}")
    #expect(sent(.enter, .alt) == "\u{1B}\r")
  }

  @Test("Text is typed as the layout makes it")
  func text() {
    #expect(sent(.character("a"), .shift, text: "A") == "A")
    #expect(sent(.character("e"), text: "é") == "é")
    #expect(sent(.character("2"), text: "@") == "@")
  }

  @Test("Page Up and Down move the history, reach a program that reads the cursor keys")
  func pageKeys() {
    let encoder = TerminalKeyEncoder()
    #expect(encoder.action(for: TerminalKeyEvent(key: .pageUp)) == .scrollPage(up: true))
    #expect(encoder.action(for: TerminalKeyEvent(key: .pageDown)) == .scrollPage(up: false))
    #expect(
      TerminalKeyEncoder(flags: .disambiguate).action(for: TerminalKeyEvent(key: .pageUp))
        == .scrollPage(up: true))
    let application = TerminalKeyEncoder(applicationCursor: true)
    #expect(sent(.pageUp, encoder: application) == "\u{1B}[5~")
    #expect(sent(.pageDown, .shift) == "\u{1B}[6;2~")
  }

  @Test("The system's own keys and releases are not the program's")
  func ignored() {
    let encoder = TerminalKeyEncoder()
    #expect(
      encoder.action(for: TerminalKeyEvent(key: .character("c"), modifiers: .super)) == .ignore)
    #expect(encoder.action(for: TerminalKeyEvent(key: .up, isRelease: true)) == .ignore)
    #expect(encoder.action(for: TerminalKeyEvent(key: .modifier(.shift))) == .ignore)
    #expect(encoder.action(for: TerminalKeyEvent(key: .function(30))) == .ignore)
  }

  // MARK: - The keyboard protocol of kitty

  private let disambiguate = TerminalKeyEncoder(flags: .disambiguate)

  @Test("Told apart: Escape and modified letters are CSI u, plain text stays text")
  func kittyDisambiguate() {
    #expect(sent(.escape, encoder: disambiguate) == "\u{1B}[27u")
    #expect(sent(.character("c"), .control, text: "c", encoder: disambiguate) == "\u{1B}[99;5u")
    #expect(sent(.character("x"), .alt, text: "x", encoder: disambiguate) == "\u{1B}[120;3u")
    #expect(sent(.character("a"), text: "a", encoder: disambiguate) == "a")
    #expect(sent(.character("a"), .shift, text: "A", encoder: disambiguate) == "A")
    #expect(sent(.enter, encoder: disambiguate) == "\r")
    #expect(sent(.enter, .shift, encoder: disambiguate) == "\u{1B}[13;2u")
    #expect(sent(.tab, .control, encoder: disambiguate) == "\u{1B}[9;5u")
    #expect(sent(.backspace, .alt, encoder: disambiguate) == "\u{1B}[127;3u")
  }

  @Test("Told apart: the other keys keep their numbers, modifiers after them")
  func kittyFunctionalKeys() {
    #expect(sent(.up, encoder: disambiguate) == "\u{1B}[A")
    #expect(sent(.up, .control, encoder: disambiguate) == "\u{1B}[1;5A")
    #expect(sent(.pageUp, .shift, encoder: disambiguate) == "\u{1B}[5;2~")
    #expect(sent(.function(1), encoder: disambiguate) == "\u{1B}[P")
    #expect(sent(.function(3), encoder: disambiguate) == "\u{1B}[13~")
    #expect(sent(.function(3), .shift, encoder: disambiguate) == "\u{1B}[13;2~")
    #expect(sent(.function(13), encoder: disambiguate) == "\u{1B}[57376u")
  }

  @Test("Events: repeats and releases carry their type")
  func kittyEvents() {
    let encoder = TerminalKeyEncoder(flags: [.disambiguate, .reportEvents])
    func event(_ event: TerminalKeyEvent) -> String? {
      guard case .send(let bytes) = encoder.action(for: event) else { return nil }
      return String(decoding: bytes, as: UTF8.self)
    }
    #expect(event(TerminalKeyEvent(key: .up, isRepeat: true)) == "\u{1B}[1;1:2A")
    #expect(event(TerminalKeyEvent(key: .up, isRelease: true)) == "\u{1B}[1;1:3A")
    #expect(
      event(TerminalKeyEvent(key: .character("c"), modifiers: .control, isRelease: true))
        == "\u{1B}[99;5:3u")
    // Enter, Tab and Backspace are released only with every key; text typed plainly never is.
    #expect(event(TerminalKeyEvent(key: .enter, isRelease: true)) == nil)
    #expect(event(TerminalKeyEvent(key: .character("a"), text: "a", isRelease: true)) == nil)
  }

  @Test("Every key: text, Enter and the modifiers themselves are sequences, with the text typed")
  func kittyAllKeys() {
    let encoder = TerminalKeyEncoder(flags: [.disambiguate, .reportAllKeys, .reportText])
    #expect(sent(.character("a"), text: "a", encoder: encoder) == "\u{1B}[97;;97u")
    #expect(sent(.character("a"), .shift, text: "A", encoder: encoder) == "\u{1B}[97;2;65u")
    #expect(sent(.enter, encoder: encoder) == "\u{1B}[13u")
    #expect(sent(.modifier(.shift), .shift, encoder: encoder) == "\u{1B}[57441;2u")
    #expect(sent(.character("c"), .control, text: "c", encoder: encoder) == "\u{1B}[99;5u")
  }

  @Test("Events alone keep xterm's sequences for a press, and tell releases of the others")
  func kittyEventsOnly() {
    let encoder = TerminalKeyEncoder(flags: .reportEvents)
    #expect(sent(.character("c"), .control, text: "c", encoder: encoder) == "\u{03}")
    #expect(sent(.escape, encoder: encoder) == "\u{1B}")
    #expect(sent(.up, encoder: encoder) == "\u{1B}[A")
    #expect(sent(.character("x"), .super, text: "x", encoder: disambiguate) == "x")
    let both = TerminalKeyEncoder(flags: [.disambiguate, .reportEvents])
    guard case .send(let bytes) = both.action(for: TerminalKeyEvent(key: .enter, isRepeat: true))
    else {
      Issue.record("A repeated Enter is told")
      return
    }
    #expect(String(decoding: bytes, as: UTF8.self) == "\u{1B}[13;1:2u")
  }

  @Test("A control character Ctrl makes is never the shifted key")
  func noControlAlternate() {
    let encoder = TerminalKeyEncoder(flags: [.disambiguate, .reportAlternates])
    #expect(
      sent(.character("a"), [.control, .shift], text: "\u{01}", encoder: encoder) == "\u{1B}[97;6u")
  }

  @Test("Alternates: the shifted key after the base one")
  func kittyAlternates() {
    let encoder = TerminalKeyEncoder(flags: [.disambiguate, .reportAlternates, .reportAllKeys])
    #expect(sent(.character("a"), .shift, text: "A", encoder: encoder) == "\u{1B}[97:65;2u")
  }

  @MainActor
  @Test("The terminal's own state chooses the encoding: a program that pushes flags gets them")
  func followsTheTerminal() {
    let terminal = screen()
    var sent: [String] = []
    terminal.onSend = { bytes, _ in sent.append(String(decoding: bytes, as: UTF8.self)) }
    terminal.key(TerminalKeyEvent(key: .escape))
    terminal.feed(Array("\u{1B}[>1u".utf8)[...])
    terminal.key(TerminalKeyEvent(key: .escape))
    terminal.feed(Array("\u{1B}[<u\u{1B}[?1h".utf8)[...])
    terminal.key(TerminalKeyEvent(key: .up))
    #expect(sent == ["\u{1B}", "\u{1B}[27u", "\u{1B}OA"])
  }
}
