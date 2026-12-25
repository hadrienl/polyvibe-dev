import Testing
import VibeApplication

/// What a shell wrote of a command, then of its prompt as its terminal went from 97 columns to 70
/// and back (#853): recorded from bash 3.2 and zsh 5.9, with a prompt of 74 characters.
struct ShellResizeHistory: Sendable, CustomTestStringConvertible {
  let testDescription: String
  let atFirst: String
  let narrowed: String
  let widened: String

  static let wide = TerminalSize(columns: 97, rows: 24)
  static let narrow = TerminalSize(columns: 70, rows: 24)
  static let output = "POLYVIBE-42"
  static let prompt = "user@machine:~/Documents/a-long-folder-name/another-long-folder-name-xy $ "

  static let bash = ShellResizeHistory(
    testDescription: "bash",
    atFirst: "\(prompt)echo $((42))\r\n\(output)\r\n\(prompt)",
    narrowed: "\r\u{1B}[K\(prompt.dropLast(3))\ry $ ",
    widened: "\r\u{1B}[K\u{1B}[A\(prompt)")
  static let zsh = ShellResizeHistory(
    testDescription: "zsh",
    atFirst: "\(prompt)echo $((42))\r\r\n\(output)\r\n\r\r\(attributes)\(prompt)\u{1B}[K",
    narrowed: "\r\r\(attributes)\(prompt)",
    widened: "\r\r\u{1B}[A\(attributes)\(prompt)")
  private static let attributes = "\u{1B}[0m\u{1B}[27m\u{1B}[24m\u{1B}[J"

  var history: TerminalHistorySnapshot {
    let start = atFirst.utf8.count
    return TerminalHistorySnapshot(
      bytes: Array((atFirst + narrowed + widened).utf8), droppedByteCount: 0,
      sizes: [
        TerminalHistorySize(offset: 0, size: Self.wide),
        TerminalHistorySize(offset: start, size: Self.narrow),
        TerminalHistorySize(offset: start + narrowed.utf8.count, size: Self.wide),
      ])
  }
}
