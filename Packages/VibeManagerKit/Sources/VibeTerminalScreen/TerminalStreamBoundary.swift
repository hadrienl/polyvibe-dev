/// Follows a program's output just enough to tell whether what was read so far ends between two
/// escape sequences and between two characters (#503): only there may the terminal itself put a
/// sequence into the emulator without cutting one of the program's short. No terminal is emulated
/// here; the states are those of a VT500 parser, coarsely.
struct TerminalStreamBoundary {
  private enum State {
    case ground
    case escape
    /// `ESC` and an intermediate byte, until a final one.
    case escapeIntermediate
    case controlSequence
    /// An OSC, DCS, APC, PM or SOS string, until BEL (OSC) or ST.
    case string(endsWithBell: Bool)
    case stringEscape(endsWithBell: Bool)
  }

  private var state = State.ground
  /// Continuation bytes still expected by the UTF-8 character begun.
  private var pendingContinuations = 0

  var isClean: Bool {
    if case .ground = state { return pendingContinuations == 0 }
    return false
  }

  mutating func scan(_ bytes: some Sequence<UInt8>) {
    for byte in bytes { consume(byte) }
  }

  private mutating func consume(_ byte: UInt8) {
    switch state {
    case .ground:
      if byte == 0x1B {
        pendingContinuations = 0
        state = .escape
      } else if byte & 0xC0 == 0x80 {
        pendingContinuations = max(0, pendingContinuations - 1)
      } else if byte & 0xE0 == 0xC0 {
        pendingContinuations = 1
      } else if byte & 0xF0 == 0xE0 {
        pendingContinuations = 2
      } else if byte & 0xF8 == 0xF0 {
        pendingContinuations = 3
      } else {
        pendingContinuations = 0
      }
    case .escape:
      switch byte {
      case UInt8(ascii: "["): state = .controlSequence
      case UInt8(ascii: "]"): state = .string(endsWithBell: true)
      case UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
        state = .string(endsWithBell: false)
      case 0x1B: state = .escape
      case 0x20...0x2F: state = .escapeIntermediate
      default: state = .ground
      }
    case .escapeIntermediate:
      if byte == 0x1B {
        state = .escape
      } else if byte >= 0x30 || byte == 0x18 || byte == 0x1A {
        state = .ground
      }
    case .controlSequence:
      switch byte {
      case 0x40...0x7E, 0x18, 0x1A: state = .ground
      case 0x1B: state = .escape
      default: break
      }
    case .string(let endsWithBell):
      switch byte {
      case 0x1B: state = .stringEscape(endsWithBell: endsWithBell)
      case 0x07 where endsWithBell: state = .ground
      case 0x18, 0x1A: state = .ground
      default: break
      }
    case .stringEscape:
      if byte == UInt8(ascii: "\\") {
        state = .ground
      } else {
        // Another sequence began: the string ended there.
        state = .escape
        consume(byte)
      }
    }
  }
}
