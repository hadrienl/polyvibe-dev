import Foundation

/// What an agent's prompt holds, read from its screen (#370): whether the text typed into it has
/// arrived, and, once Return is written, whether it was sent.
///
/// Claude Code 2.1.296 draws its prompt between two rules, the first line opening on `❯`, the next
/// ones indented by two columns. The prompt sent leaves it empty, or showing a hint; one not sent
/// keeps the text — followed by an empty line when Return was taken for a line break. A screen
/// without such a prompt — a panel, a terminal too short — tells nothing.
public enum PromptInputRecognition {
  /// The lines of the prompt, its pointer and indent removed; nil when the screen shows none.
  public static func input(screen: String) -> [String]? {
    let lines = screen.components(separatedBy: "\n")
    guard
      let start = lines.indices.last(where: { index in
        index > 0 && lines[index].hasPrefix("❯") && isOpeningRule(lines[index - 1])
      }),
      let end = lines[(start + 1)...].firstIndex(where: isRule)
    else { return nil }
    var input = [String(lines[start].dropFirst().drop(while: isBlank))]
    for line in lines[(start + 1)..<end] {
      input.append(String(line.dropFirst(min(2, line.prefix(while: isBlank).count))))
    }
    return input
  }

  /// Whether the prompt ends on `text`, the images joined after it aside. Lines are wrapped where
  /// the prompt is narrow, blanks may fall at a wrap, and an emoji may be drawn otherwise: only
  /// letters, digits and punctuation are compared. A text shorter than `tailLength` is the whole
  /// prompt, never a word of a hint — `Try "fix lint errors"` holds no "fix".
  public static func holds(_ text: String, in input: [String]) -> Bool {
    let expected = comparable(text)
    guard !expected.isEmpty else { return false }
    // Claude Code shows `[Image #1]` in place of an image whose path was typed after the text.
    let shown = comparable(input.joined(separator: " ").replacing(/\[Image #\d+\]/, with: ""))
    guard expected.count > tailLength else { return shown == expected }
    return shown.hasSuffix(expected.suffix(tailLength))
  }

  /// Whether a prompt `input` does not read, Codex's, shows `text`, compared as `holds` does: from
  /// the last line opening on `›`, what is under the prompt not told from it. A short text opens
  /// it: "enter" is also a word of a dialog's hint, under the option pointed at. Codex shows a long
  /// text as `[Pasted Content 1234 chars]`.
  package static func unframedPromptShows(_ text: String, on screen: String) -> Bool {
    let lines = screen.components(separatedBy: "\n")
    let expected = comparable(text)
    guard !expected.isEmpty, let start = lines.lastIndex(where: { $0.hasPrefix("›") })
    else { return false }
    let prompt = String(lines[start...].joined(separator: " ").dropFirst())
    if prompt.contains("[Pasted Content") { return true }
    let shown = comparable(prompt)
    guard expected.count > tailLength else { return shown.hasPrefix(expected) }
    return shown.contains(expected.suffix(tailLength))
  }

  /// Whether the conversation above the prompt shows `text` as a message sent, on a line opening on
  /// the pointer both CLIs repeat before one. A short text is the whole of its lines.
  package static func conversationShows(_ text: String, on screen: String) -> Bool {
    let lines = screen.components(separatedBy: "\n")
    let isPointed = { (line: String) in
      line.hasPrefix("❯") || line.hasPrefix("›") || line.hasPrefix("> ")
    }
    let expected = comparable(text)
    guard !expected.isEmpty, let prompt = lines.lastIndex(where: isPointed) else { return false }
    return lines[..<prompt].indices.contains { index in
      guard isPointed(lines[index]) else { return false }
      guard expected.count > tailLength else {
        var shown = ""
        for line in lines[index..<prompt] where shown.count < expected.count {
          shown += comparable(shown.isEmpty ? String(line.dropFirst()) : line)
        }
        return shown == expected
      }
      return comparable(String(lines[index..<prompt].joined(separator: " ").dropFirst()))
        .hasPrefix(expected.prefix(tailLength))
    }
  }

  /// Whether the prompt holds text: a hint shown in an empty one — `Try "fix lint errors"` — is
  /// none.
  public static func holdsText(_ input: [String]) -> Bool {
    let lines = input.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard !lines.isEmpty else { return false }
    return !(lines.count == 1 && lines[0].hasPrefix("Try \"") && lines[0].hasSuffix("\""))
  }

  /// Whether a prompt `input` does not read holds text: Codex's, its last line opening on `›` on a
  /// screen without its dim text. `nil` when the screen shows none.
  public static func unframedPromptHoldsText(undimmedScreen: String) -> Bool? {
    let prompt = undimmedScreen.components(separatedBy: "\n").last { $0.hasPrefix("›") }
    return prompt?.dropFirst().contains { !$0.isWhitespace }
  }

  /// Claude Code shows a long text arriving at once as a placeholder rather than the text.
  public static func showsPastedText(_ input: [String]) -> Bool {
    input.contains { $0.contains("[Pasted text") }
  }

  /// The text the prompt holds, to be typed back into a process started again (#410). A line
  /// wrapped is not told from a line break: lines are joined by a space, paragraphs kept apart.
  /// `nil` when it holds none, or when what it shows stands for more — an image, a text pasted.
  public static func text(of input: [String]) -> String? {
    guard holdsText(input), !showsPastedText(input),
      !input.contains(where: { $0.contains(/\[Image #\d+\]/) })
    else { return nil }
    var paragraphs: [[String]] = [[]]
    for line in input.map({ $0.trimmingCharacters(in: .whitespaces) }) {
      if !line.isEmpty {
        paragraphs[paragraphs.count - 1].append(line)
      } else if !paragraphs[paragraphs.count - 1].isEmpty {
        paragraphs.append([])
      }
    }
    return paragraphs.filter { !$0.isEmpty }.map { $0.joined(separator: " ") }
      .joined(separator: "\n\n")
  }

  /// Whether the prompt ends on an empty line: a text sent is trimmed, so such a line is a Return
  /// taken for a line break.
  public static func endsOnLineBreak(_ input: [String]) -> Bool {
    input.count > 1 && input.last?.allSatisfy(\.isWhitespace) == true
  }

  /// A rule of Claude Code's screen, across a prompt or between a question's options.
  static func isRule(_ line: String) -> Bool {
    let rest = line.trimmingCharacters(in: .whitespaces)
    return !rest.isEmpty && rest.allSatisfy { "─━".contains($0) }
  }

  /// The rule over the prompt: Claude Code 2.1.316 writes the name of a named session in it —
  /// `──────── Deploy ─` — which a rule across a question never holds.
  static func isOpeningRule(_ line: String) -> Bool {
    let rest = line.trimmingCharacters(in: .whitespaces)
    guard let first = rest.first, let last = rest.last, "─━".contains(last) else { return false }
    // A name too long for the width is cut, and leaves no rule on its left: ` Un nom très lon… ─`.
    return "─━".contains(first) || rest.dropLast().hasSuffix("… ")
  }

  /// How much of the end of a long text is looked for: enough to tell it from a hint.
  static let tailLength = 32

  private static func comparable(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        text.unicodeScalars.filter { scalar in
          scalar.properties.isAlphabetic || scalar.properties.numericType != nil
            || (scalar.isASCII && scalar.properties.generalCategory.isPunctuation)
        }))
  }

  private static func isBlank(_ character: Character) -> Bool {
    character == " " || character == "\u{A0}"
  }
}

extension Unicode.GeneralCategory {
  fileprivate var isPunctuation: Bool {
    switch self {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
      .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol:
      true
    default: false
    }
  }
}
