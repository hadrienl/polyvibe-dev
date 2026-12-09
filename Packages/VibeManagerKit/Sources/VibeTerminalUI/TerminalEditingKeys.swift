import AppKit

/// What the Mac's editing keys send to the program in a terminal.
///
/// SwiftTerm reads Option as Meta: on a layout that writes its punctuation with Option — the
/// French one has `{ } [ ] | \ ~` there — none of it could be typed, and ⌥← sent xterm's
/// `CSI 1;3D`, which no shell binds: zsh wrote `;3D` on the line. Option now composes characters,
/// as it does in Terminal and iTerm2 out of the box, and the keys a Mac edits a line with send
/// what a shell and an agent already understand — what Terminal sends for ⌥←/⌥→, and what iTerm2's
/// “Natural Text Editing” and Ghostty send for the others.
///
/// The same bytes whatever keyboard protocol the program asked for: a program that speaks kitty's
/// still reads these, and Ghostty sends them so.
enum TerminalEditingKeys {
  private static let escape: UInt8 = 0x1b

  /// The bytes of a key, or nil when the key is SwiftTerm's to encode.
  static func bytes(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> [UInt8]? {
    let held = modifiers.intersection([.command, .option, .control, .shift])
    switch (keyCode, held) {
    // By word: readline's and zsh's own Meta-b and Meta-f.
    case (Key.left, .option): return [escape, UInt8(ascii: "b")]
    case (Key.right, .option): return [escape, UInt8(ascii: "f")]
    // By line: ⌃A, ⌃E, ⌃U and ⌃K, in a full-screen program as at a prompt, as iTerm2's and
    // Ghostty's do.
    case (Key.left, .command): return [0x01]
    case (Key.right, .command): return [0x05]
    case (Key.delete, .command): return [0x15]
    case (Key.forwardDelete, .command): return [0x0b]
    default: break
    }
    guard held.contains(.option), !held.contains(.command) else { return nil }
    // Shift changes nothing to these: ⌥⇧⏎ sent as a bare Return would submit a prompt.
    if !held.contains(.control) {
      switch keyCode {
      case Key.delete: return [escape, 0x7f]
      case Key.forwardDelete: return [escape, UInt8(ascii: "d")]
      // A new line in an agent's prompt.
      case Key.return, Key.keypadEnter: return [escape, 0x0d]
      default: break
      }
    }
    // Any other key that moves keeps xterm's modified form, which SwiftTerm only writes while
    // Option is Meta.
    guard let form = Key.moving[keyCode] else { return nil }
    var modifier = 1 + 2
    if held.contains(.shift) { modifier += 1 }
    if held.contains(.control) { modifier += 4 }
    return [escape] + Array("[\(form.number);\(modifier)\(form.final)".utf8)
  }

  /// ⌥⌘O, which SwiftTerm reads as “Option is Meta again” and nothing shows: the key is kept from
  /// it, or a layout's punctuation would be lost to a slip of the hand.
  static func togglesOptionAsMeta(_ event: NSEvent) -> Bool {
    event.modifierFlags.contains([.option, .command]) && event.charactersIgnoringModifiers == "o"
  }

  /// The virtual key codes, which name a key's place: the same on every layout.
  private enum Key {
    static let `return`: UInt16 = 36
    static let delete: UInt16 = 51
    static let keypadEnter: UInt16 = 76
    static let forwardDelete: UInt16 = 117
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let home: UInt16 = 115
    static let pageUp: UInt16 = 116
    static let end: UInt16 = 119
    static let pageDown: UInt16 = 121
    /// The parameter and the final byte of xterm's sequence for a key that moves.
    static let moving: [UInt16: (number: Int, final: Character)] = [
      up: (1, "A"), down: (1, "B"), right: (1, "C"), left: (1, "D"),
      home: (1, "H"), end: (1, "F"), pageUp: (5, "~"), pageDown: (6, "~"),
    ]
  }
}
