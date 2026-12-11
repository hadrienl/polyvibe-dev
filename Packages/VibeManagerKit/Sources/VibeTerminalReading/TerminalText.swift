import Foundation
import SwiftTerm
import VibeApplication
import VibePresentation

// The text of a terminal, read back by SwiftTerm without a view (#493): what the launcher reads of
// an agent's screen, and Read Last Output, on the three platforms. Moved from VibeTerminalUI,
// whose views are the Mac's; VibeTerminalUI re-exports it.

extension TerminalScreens {
  init(of terminal: Terminal) {
    self.init(
      shown: TerminalText.visibleScreen(of: terminal, keepingIndent: true),
      undimmed: TerminalText.visibleScreen(
        of: terminal, keepingIndent: true, droppingDimText: true))
  }
}

/// Text out of a terminal, for people rather than for a terminal.
public enum TerminalText {
  /// What a terminal of `size` shows once it has drawn `history`, as `visibleScreen` reads it but
  /// indented as drawn: the dialog an agent draws now, read before an answer is typed into it
  /// (#273), whose wrapped lines are told by their indent. The history is replayed into a
  /// terminal of its own, which no view shows.
  /// A frame begun is waited on while `waitingOnFrame`, which the caller tells from when the session
  /// last began one (#580): read once it has been drawn.
  public static func screen(
    replaying history: [UInt8], size: TerminalSize, waitingOnFrame: Bool = false
  ) -> String {
    let terminal = Terminal(
      delegate: SilentTerminalDelegate(),
      options: TerminalOptions(cols: size.columns, rows: size.rows, scrollback: 0))
    terminal.feed(buffer: history[..<drawnThrough(history[...], waiting: waitingOnFrame)])
    return visibleScreen(of: terminal, keepingIndent: true)
  }

  /// The screen as `screen(replaying:size:)` reads it, and the same without its dim text (#464):
  /// what an agent shows greyed in its prompt — `Try "…"`, a suggested answer — is not text typed
  /// into it. The history is replayed once for both.
  public static func screens(
    replaying history: [UInt8], size: TerminalSize, waitingOnFrame: Bool = false
  ) -> TerminalScreens {
    let terminal = Terminal(
      delegate: SilentTerminalDelegate(),
      options: TerminalOptions(cols: size.columns, rows: size.rows, scrollback: 0))
    terminal.feed(buffer: history[..<drawnThrough(history[...], waiting: waitingOnFrame)])
    return TerminalScreens(of: terminal)
  }

  /// Where the output a program has finished drawing ends (#580): before the synchronized update
  /// it began and has not ended yet, while `waiting` — `ESC[?2026h`, its `ESC[?2026l` still to
  /// come. Claude Code draws each frame inside one, once the terminal says it knows them, as
  /// SwiftTerm does: the screen is cleared, then written again over several reads, and a view
  /// shows it only once the update ends. Read in between, the screen holds a frame half drawn, its
  /// dialog gone — never what the user sees. A view stops waiting on an update a second after it
  /// began, which the session knows: one that runs on past `longestFrame` is read as drawn too.
  /// An escape sequence the read cut short is never fed: it draws nothing yet, and may be a begin.
  package static func drawnThrough(_ bytes: ArraySlice<UInt8>, waiting: Bool) -> Int {
    let (marks, cutShort) = SynchronizedUpdate.marks(in: bytes)
    let read = cutShort ?? bytes.endIndex
    guard waiting else { return read }
    var opened: Int?
    for (mark, at) in marks {
      switch mark {
      case .begin: opened = opened ?? at
      case .end: opened = nil
      }
    }
    guard let opened, bytes.endIndex - opened <= longestFrame else { return read }
    return opened
  }

  /// The most a frame is waited on, in bytes: a full screen, colours and all, is far less.
  package static let longestFrame = 1 << 20

  /// The screen's lines, trailing blanks and trailing empty lines removed — and leading blanks,
  /// unless `keepingIndent`. Dim text is read as blanks when `droppingDimText`.
  public static func visibleScreen(
    of terminal: Terminal, keepingIndent: Bool = false, droppingDimText: Bool = false
  ) -> String {
    var lines: [String] = []
    let undimmed: ((CharData) -> Character)? =
      droppingDimText
      ? { cell in cell.attribute.style.contains(.dim) ? " " : cell.getCharacter() } : nil
    for row in 0..<terminal.rows {
      let text =
        terminal.getLine(row: row)?.translateToString(
          trimRight: true, characterProvider: undimmed) ?? ""
      // Cells never written read as NUL, which is nothing to say.
      let line = text.replacingOccurrences(of: "\u{0}", with: " ")
      lines.append(
        keepingIndent
          ? String(line.reversed().drop(while: \.isWhitespace).reversed())
          : line.trimmingCharacters(in: .whitespaces))
    }
    while lines.last?.isEmpty == true { lines.removeLast() }
    return lines.joined(separator: "\n")
  }

  /// The last `count` lines that say something, out of what a program wrote: escape sequences
  /// removed, a line rewritten by carriage returns reduced to what it ended as.
  public static func lastLines(of bytes: [UInt8], count: Int) -> [String] {
    let plain = stripEscapes(String(decoding: bytes.suffix(64 * 1024), as: UTF8.self))
    var lines: [String] = []
    var line = String.UnicodeScalarView()
    var scalars = Array(plain.unicodeScalars)[...]
    func finish() {
      let trimmed = String(line).trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty { lines.append(trimmed) }
      line = String.UnicodeScalarView()
    }
    // Scalars, not characters: `\r\n` is one `Character`, and neither `\r` nor `\n`.
    while let scalar = scalars.popFirst() {
      switch scalar {
      case "\n":
        finish()
      case "\r":
        if scalars.first == "\n" {
          scalars.removeFirst()
          finish()
        } else {
          // A carriage return starts the line over: what follows is what shows.
          line = String.UnicodeScalarView()
        }
      default:
        line.append(scalar)
      }
    }
    finish()
    return Array(lines.suffix(count))
  }

  /// CSI, OSC and two-character escape sequences, and the other control characters but the line
  /// endings, removed.
  static func stripEscapes(_ text: String) -> String {
    var output = String.UnicodeScalarView()
    var scalars = text.unicodeScalars.makeIterator()
    while let scalar = scalars.next() {
      switch scalar {
      case "\u{1B}":
        guard let next = scalars.next() else { break }
        if next == "[" {
          // CSI: parameters and intermediates, up to a final byte in @…~.
          while let byte = scalars.next(), !(0x40...0x7E).contains(byte.value) {}
        } else if next == "]" {
          // OSC: up to BEL or ST.
          var previous: Unicode.Scalar?
          while let byte = scalars.next() {
            if byte == "\u{07}" || (previous == "\u{1B}" && byte == "\\") { break }
            previous = byte
          }
        }
      case "\n", "\r", "\t":
        output.append(scalar)
      default:
        if scalar.value >= 0x20, scalar.value != 0x7F { output.append(scalar) }
      }
    }
    return String(output)
  }
}

/// A terminal no one reads from: what it would answer the program goes nowhere.
private final class SilentTerminalDelegate: TerminalDelegate {
  func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// Reads a terminal's screen again and again, as `TerminalText.screen(replaying:size:)` does,
/// without replaying its whole history each time (#411): the history — megabytes, for an agent
/// that worked a while — is replayed once, then only the output that followed it is fed.
public actor TerminalScreenFollower {
  private var terminal: Terminal?
  private var size: TerminalSize?
  /// Where the stream of output stands once what was fed is counted.
  private var fedThrough = 0

  public init() {}

  public func screen(
    of history: TerminalHistorySnapshot, size: TerminalSize, waitingOnFrame: Bool = false
  ) -> String {
    TerminalText.visibleScreen(
      of: follow(history, size: size, waitingOnFrame: waitingOnFrame), keepingIndent: true)
  }

  /// The screen as it shows and without its dim text (#464).
  public func screens(
    of history: TerminalHistorySnapshot, size: TerminalSize, waitingOnFrame: Bool = false
  ) -> TerminalScreens {
    TerminalScreens(of: follow(history, size: size, waitingOnFrame: waitingOnFrame))
  }

  /// A frame still being drawn is not fed (#580): it is, whole, once its update has ended.
  private func follow(
    _ history: TerminalHistorySnapshot, size: TerminalSize, waitingOnFrame: Bool
  ) -> Terminal {
    let start = fedThrough - history.startOffset
    let terminal: Terminal
    let drawn: Int
    if let followed = self.terminal, self.size == size, (0...history.bytes.count).contains(start) {
      terminal = followed
      drawn = TerminalText.drawnThrough(history.bytes[start...], waiting: waitingOnFrame)
      terminal.feed(buffer: history.bytes[start..<drawn])
    } else {
      // The first read, a new size, or output dropped since: the history is replayed whole.
      terminal = Terminal(
        delegate: SilentTerminalDelegate(),
        options: TerminalOptions(cols: size.columns, rows: size.rows, scrollback: 0))
      drawn = TerminalText.drawnThrough(history.bytes[...], waiting: waitingOnFrame)
      terminal.feed(buffer: history.bytes[..<drawn])
      self.terminal = terminal
      self.size = size
    }
    fedThrough = history.startOffset + drawn
    return terminal
  }
}

extension TerminalScreenReading {
  /// A screen read back by SwiftTerm, as the terminal draws it on every platform.
  package static let swiftTerm = TerminalScreenReading(
    screen: { TerminalText.screen(replaying: $0, size: $1, waitingOnFrame: $2) },
    screens: { TerminalText.screens(replaying: $0, size: $1, waitingOnFrame: $2) },
    lastLines: { TerminalText.lastLines(of: $0, count: $1) },
    follower: { TerminalScreenFollower() })
}

extension TerminalScreenFollower: TerminalScreenFollowing {}
