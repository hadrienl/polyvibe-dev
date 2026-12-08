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
    case (Key.delete, .option): return [escape, 0x7f]
    case (Key.forwardDelete, .option): return [escape, UInt8(ascii: "d")]
    // By line: ⌃A, ⌃E, ⌃U and ⌃K.
    case (Key.left, .command): return [0x01]
    case (Key.right, .command): return [0x05]
    case (Key.delete, .command): return [0x15]
    case (Key.forwardDelete, .command): return [0x0b]
    // A new line in an agent's prompt.
    case (Key.return, .option), (Key.keypadEnter, .option): return [escape, 0x0d]
    default: break
    }
    // Any other arrow with Option keeps xterm's modified form, which SwiftTerm only writes while
    // Option is Meta.
    guard held.contains(.option), !held.contains(.command), let arrow = Key.arrows[keyCode] else {
      return nil
    }
    var modifier = 1 + 2
    if held.contains(.shift) { modifier += 1 }
    if held.contains(.control) { modifier += 4 }
    return [escape] + Array("[1;\(modifier)\(arrow)".utf8)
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
    static let arrows: [UInt16: Character] = [up: "A", down: "B", right: "C", left: "D"]
  }
}
