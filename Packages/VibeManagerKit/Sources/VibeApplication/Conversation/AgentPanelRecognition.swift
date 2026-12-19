import Foundation

/// Whether an agent's terminal shows one of its panels — `/mcp`, `/model` — read from the last
/// lines of its screen (#219).
///
/// The CLIs write nothing of a panel closed with Escape: only the screen says it is gone. Every
/// panel of both ends on a hint of the keys that close it — Claude Code 2.1.285 "Enter to confirm ·
/// Esc to cancel", Codex 0.159.2 "enter select · esc back" — which neither prompt shows at rest,
/// and which a turn under way words as "esc to interrupt". The panel takes the prompt's place: no
/// prompt is drawn under its hint.
public enum AgentPanelRecognition {
  /// How many of the last lines with text are read: a panel's hint is its last line or so.
  static let lineCount = 6

  private static let hint = try? NSRegularExpression(
    pattern: #"\besc(ape)?\s+(to\s+)?(cancel|go back|back|exit|close|dismiss|quit)\b"#,
    options: [.caseInsensitive])

  public static func showsPanel(screen: String) -> Bool {
    if showsCodexQuestions(screen: screen) { return true }
    guard let hint else { return false }
    let lines = screen.split(separator: "\n").map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    let read = Array(lines.suffix(lineCount))
    guard
      let last = read.lastIndex(where: { line in
        hint.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
      })
    else { return false }
    // The prompt drawn under the hint: it is the agent's own words, written above the prompt at
    // rest — "press Esc to exit the editor" — not a panel, which takes the prompt's place (#319).
    return !read[(last + 1)...].contains(where: isPrompt)
  }

  /// Codex's asynchronous question takes the prompt's place while its turn continues.
  public static func showsCodexQuestions(screen: String) -> Bool {
    let last =
      screen.split(whereSeparator: \.isNewline).last {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }?.lowercased() ?? ""
    return last.contains("main prompt") && last.contains("skip")
  }

  /// Whether `question` is the one Codex's panel shows: its choices, or, for a question without
  /// any, its title over the field alone.
  static func showsCodexQuestion(_ question: AgentQuestion, on screen: String) -> Bool {
    guard question.options.isEmpty else { return codexQuestion(question, on: screen) != nil }
    let normalize = { (value: Substring) in value.filter { !$0.isWhitespace } }
    let title = normalize(Substring(question.text))
    guard showsCodexQuestions(screen: screen), !title.isEmpty,
      AgentDialogScreen(screen: screen)?.options.isEmpty ?? true
    else { return false }
    // The title is the last words above the field and the footer: three lines at most.
    let lines = screen.split(whereSeparator: \.isNewline).filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty
    }
    return (1...min(4, lines.count)).contains { tail in
      normalize(Substring(lines.dropLast(tail).joined())).hasSuffix(title)
    }
  }

  /// The title and choices must match the live question before a key can answer it.
  static func codexQuestion(_ question: AgentQuestion, on screen: String) -> AgentDialogScreen? {
    guard showsCodexQuestions(screen: screen), let dialog = AgentDialogScreen(screen: screen),
      let first = dialog.options.first, let pointed = dialog.pointedOption,
      dialog.options.contains(where: { $0.number == pointed })
    else { return nil }
    let normalize = { (value: String) in value.filter { !$0.isWhitespace } }
    let lines = screen.split(whereSeparator: \.isNewline).map(String.init)
    guard
      let start = lines.lastIndex(where: { line in
        normalize(line).contains("1." + normalize(first.label))
      })
    else { return nil }
    let title = normalize(question.text)
    guard !title.isEmpty,
      normalize(lines[..<start].joined(separator: " ")).hasSuffix(title),
      dialog.options.count == question.options.count + 1,
      zip(question.options, dialog.options).allSatisfy({
        normalize($0.label) == normalize($1.label)
      }),
      dialog.options.last?.label == "Other"
    else { return nil }
    return dialog
  }

  /// The line the prompt is typed on: `❯` for Claude Code, `›` for Codex. A panel's options start
  /// with the same pointer, but above its hint.
  private static func isPrompt(_ line: String) -> Bool {
    line.hasPrefix("❯") || line.hasPrefix("›")
  }

  private static let limitMenuOption = try? NSRegularExpression(
    pattern:
      #"^(❯\s*)?\d+\.\s+(stop and wait for limit to reset|wait here, then continue automatically)"#,
    options: [.caseInsensitive])

  /// Whether the panel shown is the menu Claude Code 2.1.340 opens over its prompt on a turn
  /// refused at the account's limit — "What do you want to do?", "Stop and wait for limit to
  /// reset", "Wait here, then continue automatically…" — and leaves there until it is answered:
  /// it holds back the CLI's own going on, and whatever is typed (#721). Escape closes it, as its
  /// first option does. Known by its options: its title is any menu's, and their order changes
  /// with what the account is offered. They are read in the panel only — over its hint, under
  /// the rule it is drawn below: the agent's words above another panel may say the same.
  public static func showsLimitMenu(screen: String) -> Bool {
    guard let limitMenuOption, let hint, showsPanel(screen: screen) else { return false }
    let lines = screen.split(separator: "\n").map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    guard
      let end = lines.lastIndex(where: { line in
        hint.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
      })
    else { return false }
    let above = lines[..<end].suffix(limitMenuLineCount)
    let start = above.lastIndex(where: PromptInputRecognition.isRule).map { $0 + 1 }
    return above[(start ?? above.startIndex)...].contains { line in
      limitMenuOption.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }
  }

  /// Whether the screen shows a turn under way: Claude Code and Codex word their key to stop it
  /// "esc to interrupt" under the prompt while they work (#779). A turn a notice opened at the
  /// limit, which the CLI never runs, shows none.
  public static func showsTurnUnderWay(screen: String) -> Bool {
    let lines = screen.split(separator: "\n").filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty
    }
    return lines.suffix(lineCount).contains {
      $0.localizedCaseInsensitiveContains("esc to interrupt")
    }
  }

  /// The menu's title and its options — six at most, some on two lines in a narrow terminal.
  static let limitMenuLineCount = 14

  /// Whether the screen offers to send the prompts queued now: Claude Code 2.1.288 shows "Press up
  /// to edit queued messages · ctrl+x ctrl+s to send now" under its prompt while some are queued
  /// (#341). Only the words are looked for: the keys may be bound otherwise in `keybindings.json`.
  /// They are read under the prompt only: the agent's words above it, or a message queued, may
  /// say the same.
  public static func showsSendNowHint(screen: String) -> Bool {
    let lines = screen.components(separatedBy: "\n")
    guard
      let prompt = lines.indices.last(where: { index in
        index > 0 && lines[index].hasPrefix("❯")
          && PromptInputRecognition.isOpeningRule(lines[index - 1])
      }),
      let end = lines[(prompt + 1)...].firstIndex(where: PromptInputRecognition.isRule)
    else { return false }
    return lines[(end + 1)...].contains { $0.localizedCaseInsensitiveContains("to send now") }
  }
}
