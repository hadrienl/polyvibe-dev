import SwiftTerm

/// A key as a view of Windows or Linux reads it, before it is told to the program (#503).
public struct TerminalKeyEvent: Hashable, Sendable {
  public enum Key: Hashable, Sendable {
    /// A key that types: its character on the layout, unshifted — `a` for ⇧A.
    case character(Character)
    case escape, enter, tab, backspace, insert, delete
    case up, down, left, right, home, end, pageUp, pageDown
    /// F1 to F35.
    case function(Int)
    /// A modifier pressed alone: reported in the keyboard protocol's mode for all keys only.
    case modifier(TerminalModifiers)
  }

  public var key: Key
  public var modifiers: TerminalModifiers
  /// What the key types with its modifiers on the layout — `A` for ⇧A, `é` for a dead key's
  /// result — when it types something.
  public var text: String?
  public var isRepeat: Bool
  public var isRelease: Bool

  public init(
    key: Key, modifiers: TerminalModifiers = [], text: String? = nil, isRepeat: Bool = false,
    isRelease: Bool = false
  ) {
    self.key = key
    self.modifiers = modifiers
    self.text = text
    self.isRepeat = isRepeat
    self.isRelease = isRelease
  }
}

public struct TerminalModifiers: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  // The keyboard protocol's own bits, which its sequences carry plus one.
  public static let shift = TerminalModifiers(rawValue: 1)
  public static let alt = TerminalModifiers(rawValue: 2)
  public static let control = TerminalModifiers(rawValue: 4)
  /// The Windows key, or Super on Linux.
  public static let `super` = TerminalModifiers(rawValue: 8)
}

/// What a key does in a terminal.
public enum TerminalKeyAction: Hashable, Sendable {
  /// Bytes for the program.
  case send([UInt8])
  /// The view's own history moves by a page: Page Up and Page Down on the main screen, as the
  /// Mac's view does.
  case scrollPage(up: Bool)
  /// Nothing for the program: the window may use the key.
  case ignore
}

/// Turns keys into what a terminal sends its program, as SwiftTerm's Mac view does: xterm's
/// sequences, and the keyboard protocol of kitty once the program asks for it (`CSI > flags u`),
/// which Claude Code does. SwiftTerm's own encoder is internal to it and tied to AppKit's events.
public struct TerminalKeyEncoder {
  public var flags: KittyKeyboardFlags
  public var applicationCursor: Bool

  public init(flags: KittyKeyboardFlags = [], applicationCursor: Bool = false) {
    self.flags = flags
    self.applicationCursor = applicationCursor
  }

  /// Reads the state of `terminal` that decides how keys are sent.
  public init(terminal: Terminal) {
    self.init(
      flags: terminal.keyboardEnhancementFlags, applicationCursor: terminal.applicationCursor)
  }

  public func action(for event: TerminalKeyEvent) -> TerminalKeyAction {
    // Page Up and Down alone move the history, whatever the screen and the protocol, unless the
    // program reads the cursor keys itself — as the Mac's view does (`keyDown`).
    if event.key == .pageUp || event.key == .pageDown, !event.isRelease,
      event.modifiers.isDisjoint(with: [.shift, .alt, .control]), !applicationCursor
    {
      return .scrollPage(up: event.key == .pageUp)
    }
    if flags.isEmpty {
      return legacy(event)
    }
    return kitty(event).map(TerminalKeyAction.send) ?? .ignore
  }

  // MARK: - xterm's sequences

  private static let escape: UInt8 = 0x1B

  private func legacy(_ event: TerminalKeyEvent) -> TerminalKeyAction {
    guard !event.isRelease else { return .ignore }
    let modifiers = event.modifiers
    // The system's own shortcuts, as ⌘ is on the Mac.
    if modifiers.contains(.super) { return .ignore }
    let parameter = Self.parameter(modifiers)
    switch event.key {
    case .modifier:
      return .ignore
    case .character(let character):
      return legacyCharacter(character, text: event.text, modifiers: modifiers)
    case .escape:
      return .send(meta(modifiers, [Self.escape]))
    case .enter:
      return .send(meta(modifiers, [0x0D]))
    case .tab:
      if modifiers.contains(.shift) { return .send(EscapeSequences.cmdBackTab) }
      return .send(meta(modifiers, [0x09]))
    case .backspace:
      return .send(meta(modifiers, modifiers.contains(.control) ? [0x08] : [0x7F]))
    case .left, .right:
      // ⌥ as Meta moves by word, as the Mac's view sends it (`emacsBack`, `emacsForward`).
      if modifiers == .alt {
        return .send(event.key == .left ? EscapeSequences.emacsBack : EscapeSequences.emacsForward)
      }
      return .send(cursorKey(event.key, parameter: parameter))
    case .up, .down, .home, .end:
      return .send(cursorKey(event.key, parameter: parameter))
    case .pageUp, .pageDown:
      let up = event.key == .pageUp
      return .send(Self.tilde(up ? 5 : 6, parameter: parameter))
    case .insert:
      return .send(Self.tilde(2, parameter: parameter))
    case .delete:
      return .send(Self.tilde(3, parameter: parameter))
    case .function(let number):
      return Self.legacyFunction(number, parameter: parameter).map(TerminalKeyAction.send)
        ?? .ignore
    }
  }

  /// ⌥ as Meta: an escape before the key's own bytes.
  private func meta(_ modifiers: TerminalModifiers, _ bytes: [UInt8]) -> [UInt8] {
    modifiers.contains(.alt) ? [Self.escape] + bytes : bytes
  }

  private func legacyCharacter(
    _ character: Character, text: String?, modifiers: TerminalModifiers
  ) -> TerminalKeyAction {
    var bytes: [UInt8]
    if modifiers.contains(.control), let control = Self.controlCode(for: character) {
      bytes = [control]
    } else if let text, !text.isEmpty {
      bytes = Array(text.utf8)
    } else if modifiers.contains(.alt) || modifiers.contains(.control) {
      bytes = Array(String(character).utf8)
    } else {
      return .ignore
    }
    if modifiers.contains(.alt) { bytes.insert(Self.escape, at: 0) }
    return .send(bytes)
  }

  /// What Ctrl makes of a key, as terminals have it since the VT100: a letter and the five signs
  /// around it give their control code, Ctrl-Space and Ctrl-2 NUL, Ctrl-/ and Ctrl-? the last ones.
  static func controlCode(for character: Character) -> UInt8? {
    guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
      scalar.isASCII
    else { return nil }
    let value = UInt8(scalar.value)
    switch value {
    case UInt8(ascii: "a")...UInt8(ascii: "z"): return value - UInt8(ascii: "a") + 1
    case UInt8(ascii: "@")...UInt8(ascii: "_"): return value & 0x1F
    case UInt8(ascii: " "), UInt8(ascii: "2"): return 0
    case UInt8(ascii: "3"): return 0x1B
    case UInt8(ascii: "4"): return 0x1C
    case UInt8(ascii: "5"): return 0x1D
    case UInt8(ascii: "6"): return 0x1E
    case UInt8(ascii: "7"), UInt8(ascii: "/"), UInt8(ascii: "-"): return 0x1F
    case UInt8(ascii: "8"), UInt8(ascii: "?"): return 0x7F
    default: return nil
    }
  }

  /// xterm's modifier parameter: one, plus Shift 1, Alt 2, Ctrl 4, Super 8.
  static func parameter(_ modifiers: TerminalModifiers) -> Int {
    1 + (modifiers.rawValue & 0x0F)
  }

  private static func letter(of key: TerminalKeyEvent.Key) -> UInt8 {
    switch key {
    case .up: UInt8(ascii: "A")
    case .down: UInt8(ascii: "B")
    case .right: UInt8(ascii: "C")
    case .left: UInt8(ascii: "D")
    case .end: UInt8(ascii: "F")
    default: UInt8(ascii: "H")
    }
  }

  private func cursorKey(_ key: TerminalKeyEvent.Key, parameter: Int) -> [UInt8] {
    let letter = Self.letter(of: key)
    if parameter == 1 {
      // DECCKM: the application's cursor keys are SS3, the normal ones CSI.
      return [Self.escape, applicationCursor ? UInt8(ascii: "O") : UInt8(ascii: "["), letter]
    }
    return Array("\u{1B}[1;\(parameter)".utf8) + [letter]
  }

  private static func tilde(_ number: Int, parameter: Int) -> [UInt8] {
    Array((parameter == 1 ? "\u{1B}[\(number)~" : "\u{1B}[\(number);\(parameter)~").utf8)
  }

  /// The number of F5 to F12 in `CSI number ~`.
  private static func functionNumber(_ number: Int) -> Int? {
    switch number {
    case 5: 15
    case 6...10: number + 11
    case 11...12: number + 12
    default: nil
    }
  }

  private static func legacyFunction(_ number: Int, parameter: Int) -> [UInt8]? {
    switch number {
    case 1...4:
      let letter = UInt8(ascii: "P") + UInt8(number - 1)
      if parameter == 1 { return [escape, UInt8(ascii: "O"), letter] }
      return Array("\u{1B}[1;\(parameter)".utf8) + [letter]
    default:
      return functionNumber(number).map { tilde($0, parameter: parameter) }
    }
  }

  // MARK: - The keyboard protocol of kitty

  /// https://sw.kovidgoyal.net/kitty/keyboard-protocol/ — the flags the program pushed decide what
  /// is reported: keys told apart (1), presses repeated and released (2), the shifted and base
  /// keys (4), every key as a sequence (8), the text it types (16).
  private func kitty(_ event: TerminalKeyEvent) -> [UInt8]? {
    let allKeys = flags.contains(.reportAllKeys)
    // Keys are told apart with flag 1, or with every key; events alone keep xterm's sequences.
    let disambiguate = flags.contains(.disambiguate) || allKeys
    let events = flags.contains(.reportEvents)
    let type = event.isRelease ? 3 : (event.isRepeat ? 2 : 1)
    if event.isRelease, !events { return nil }
    let modifiers = event.modifiers
    let parameter = Self.parameter(modifiers)
    // The event type travels after the modifiers, when it is not a plain press.
    let field =
      (events && type != 1) ? "\(parameter):\(type)" : (parameter == 1 ? "" : "\(parameter)")
    // A press xterm's sequences say as well: told as they tell it.
    func legacyBytes() -> [UInt8]? {
      guard !event.isRelease, case .send(let bytes) = legacy(event) else { return nil }
      return bytes
    }

    // Without flag 1, a key with no modifier and no event to tell is xterm's.
    if !disambiguate, field.isEmpty {
      switch event.key {
      case .up, .down, .left, .right, .home, .end, .insert, .delete, .pageUp, .pageDown, .function:
        return legacyBytes()
      default: break
      }
    }

    switch event.key {
    case .modifier(let modifier):
      guard allKeys else { return nil }
      return Self.csiU(Self.modifierCode(modifier), field: field)
    case .enter, .tab, .backspace:
      let code = event.key == .enter ? 13 : (event.key == .tab ? 9 : 127)
      // Their release is reported only with every key.
      if event.isRelease, !allKeys { return nil }
      if allKeys || (disambiguate && !field.isEmpty) { return Self.csiU(code, field: field) }
      return legacyBytes()
    case .escape:
      return disambiguate ? Self.csiU(27, field: field) : legacyBytes()
    case .character(let character):
      // Only Alt and Ctrl make a letter a sequence, unless every key is one.
      let forced = disambiguate && !modifiers.isDisjoint(with: [.alt, .control])
      if !allKeys, !forced {
        // Text is sent as it is; a release of it is not reported.
        guard !event.isRelease else { return nil }
        if let text = event.text, !text.isEmpty, modifiers.isDisjoint(with: [.alt, .control]) {
          return Array(text.utf8)
        }
        return legacyBytes()
      }
      return kittyCharacter(character, event: event, field: field, allKeys: allKeys)
    case .up, .down, .left, .right, .home, .end:
      return Self.csiLetter(Self.letter(of: event.key), field: field)
    case .insert:
      return Self.csiTilde(2, field: field)
    case .delete:
      return Self.csiTilde(3, field: field)
    case .pageUp:
      return Self.csiTilde(5, field: field)
    case .pageDown:
      return Self.csiTilde(6, field: field)
    case .function(let number):
      switch number {
      case 1, 2, 4: return Self.csiLetter(UInt8(ascii: "P") + UInt8(number - 1), field: field)
      // F3 is `CSI 13 ~`: `CSI R` is the answer to a cursor position report.
      case 3: return Self.csiTilde(13, field: field)
      case 5...12: return Self.functionNumber(number).flatMap { Self.csiTilde($0, field: field) }
      // F13 to F35 have code points of their own, in the private use area.
      case 13...35: return Self.csiU(57_376 + number - 13, field: field)
      default: return nil
      }
    }
  }

  private func kittyCharacter(
    _ character: Character, event: TerminalKeyEvent, field: String, allKeys: Bool
  ) -> [UInt8]? {
    let modifiers = event.modifiers
    let typesPlainly = modifiers.subtracting(.shift).isEmpty
    // Text for the protocol: never a control character, which Ctrl makes of a letter.
    let printable = event.text.flatMap { text -> String? in
      let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter(Self.isPrintable)))
      return kept.isEmpty ? nil : kept
    }
    let base = String(character).lowercased()
    guard let code = base.unicodeScalars.first?.value else { return nil }
    var key = "\(code)"
    if flags.contains(.reportAlternates), modifiers.contains(.shift),
      let shifted = printable?.unicodeScalars.first, shifted.value != code
    {
      key += ":\(shifted.value)"
    }
    var body = key
    let text: String? =
      (allKeys && flags.contains(.reportText) && !event.isRelease && typesPlainly)
      ? printable : nil
    if let text, !text.isEmpty {
      let codepoints = text.unicodeScalars.map { String($0.value) }.joined(separator: ":")
      body += ";\(field);\(codepoints)"
    } else if !field.isEmpty {
      body += ";\(field)"
    }
    return Array("\u{1B}[\(body)u".utf8)
  }

  private static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
    !(scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value))
  }

  private static func modifierCode(_ modifier: TerminalModifiers) -> Int {
    switch modifier {
    case .shift: 57_441
    case .control: 57_442
    case .alt: 57_443
    default: 57_444
    }
  }

  private static func csiU(_ code: Int, field: String) -> [UInt8] {
    Array((field.isEmpty ? "\u{1B}[\(code)u" : "\u{1B}[\(code);\(field)u").utf8)
  }

  private static func csiTilde(_ number: Int, field: String) -> [UInt8] {
    Array((field.isEmpty ? "\u{1B}[\(number)~" : "\u{1B}[\(number);\(field)~").utf8)
  }

  private static func csiLetter(_ letter: UInt8, field: String) -> [UInt8] {
    Array((field.isEmpty ? "\u{1B}[" : "\u{1B}[1;\(field)").utf8) + [letter]
  }
}
