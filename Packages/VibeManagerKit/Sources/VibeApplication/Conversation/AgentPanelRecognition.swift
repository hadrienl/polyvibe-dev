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

  /// Whether the screen of Claude Code or Codex ends on a dialog that waits for its user, known or
  /// not (#886): a panel, or anything that ends on the keys that take and leave it, whatever they
  /// are said to do — Codex's "enter to submit answer | esc to interrupt" (0.180), Claude Code's
  /// "enter to confirm · esc to decline" (2.1.358) — on one line or wrapped, no prompt under them.
  public static func waitsForUser(screen: String) -> Bool {
    if showsPanel(screen: screen) { return true }
    let last = screen.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }.suffix(hintLines)
    // Codex's trust of 0.174, with no key to leave it.
    if last.last?.lowercased().wholeMatch(of: #/press enter to (continue|confirm)/#) != nil {
      return true
    }
    // Two keys apart, as a hint sets them: words that name both are a sentence.
    let keys = #/(.*[·|]\s*)?enter\b[^·|]*[·|](.*[·|])?\s*esc(ape)?\b.*/#.ignoresCase()
    return last.indices.contains { start in
      let hint = last[start...]
      // A rule closes a prompt's field: what is above it is a draft.
      return !hint.contains { isPrompt($0) || PromptInputRecognition.isRule($0) }
        && hint.joined(separator: " ").wholeMatch(of: keys) != nil
    }
  }

  /// Whether a dialog took the place of the prompt `text` was typed into. The text may name such
  /// keys itself — "translate Esc to cancel": shown in the prompt, it is no dialog's hint.
  package static func dialogReplacesPrompt(holding text: String, screen: String) -> Bool {
    guard waitsForUser(screen: screen),
      PromptInputRecognition.input(screen: screen) == nil
    else { return false }
    // Codex's prompt has no frame to be read by. A word starts after an apostrophe, as in `hint`:
    // "d'Esc to cancel".
    let keys = #/\besc(ape)?\b|\benter\b/#.ignoresCase().wordBoundaryKind(.simple)
    return
      !(text.contains(keys) && !showsCodexQuestions(screen: screen)
      && PromptInputRecognition.unframedPromptShows(text, on: screen))
  }

  /// How many lines a narrow terminal may wrap a panel's hint onto.
  private static let hintLines = 3

  /// Whether the screen ends on a panel waiting to be confirmed: an option pointed at, then, last,
  /// the hint of its keys and nothing but it — `Enter to confirm · Esc to cancel`, other keys
  /// among them or not. Stricter than `showsPanel`: read while an agent starts, when no prompt is
  /// drawn yet to tell the words of a conversation from a panel.
  static func awaitsConfirmation(screen: String) -> Bool {
    let lines = screen.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }.suffix(AgentDialogScreen.bottomDistance)
    guard let pointed = lines.lastIndex(where: { isPrompt($0) && $0.count > 1 }) else {
      return false
    }
    let under = lines[(pointed + 1)...]
    let keys = #/(.+·\s*)?enter to confirm\s*·\s*(.+·\s*)?esc to [\w ]+/#.ignoresCase()
    return (1...hintLines).contains { count in
      under.suffix(count).joined(separator: " ").wholeMatch(of: keys) != nil
    }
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
    question.options.isEmpty
      ? codexQuestionField(question, on: screen) != nil
      : codexChoices(of: question, on: screen) != nil
  }

  /// What Codex draws in an empty field without choices (0.179).
  static let codexFieldPlaceholder = "Type your answer"

  /// The words shown where the keys of `question` are typed: the field under its title for a
  /// question without choices, its "Other" for one with choices, once pointed at. `nil` when the
  /// panel shows another question, or a choice is pointed at.
  static func codexQuestionField(_ question: AgentQuestion, on screen: String) -> String? {
    if !question.options.isEmpty {
      guard let dialog = codexChoices(of: question, on: screen), let other = dialog.options.last,
        dialog.pointedOption == other.number
      else { return nil }
      return other.label
    }
    let title = spaceless(question.text)
    guard showsCodexQuestions(screen: screen), !title.isEmpty,
      AgentDialogScreen(screen: screen)?.options.isEmpty ?? true
    else { return nil }
    // Over the footer, the field — a few lines once its words wrap — right under the title.
    let lines = screen.split(whereSeparator: \.isNewline).filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty
    }.dropLast()
    guard
      let height = (1...min(8, max(1, lines.count - 1))).first(where: { height in
        spaceless(lines.dropLast(height).joined()).hasSuffix(title)
      })
    else { return nil }
    return lines.suffix(height).map { $0.trimmingCharacters(in: .whitespaces) }
      .joined(separator: " ")
  }

  /// The title and choices must match the live question, its "Other" still empty, before a key
  /// can answer it.
  static func codexQuestion(_ question: AgentQuestion, on screen: String) -> AgentDialogScreen? {
    guard let dialog = codexChoices(of: question, on: screen), dialog.options.last?.label == "Other"
    else { return nil }
    return dialog
  }

  /// The dialog of `question`'s choices, its title right above them, then one more: "Other", or
  /// the words written into it.
  private static func codexChoices(
    of question: AgentQuestion, on screen: String
  ) -> AgentDialogScreen? {
    guard showsCodexQuestions(screen: screen), let dialog = AgentDialogScreen(screen: screen),
      let first = dialog.options.first, let pointed = dialog.pointedOption,
      dialog.options.contains(where: { $0.number == pointed })
    else { return nil }
    let lines = screen.split(whereSeparator: \.isNewline).map(String.init)
    guard
      let start = lines.lastIndex(where: { line in
        spaceless(line).contains("1." + spaceless(first.label))
      })
    else { return nil }
    let title = spaceless(question.text)
    guard !title.isEmpty,
      spaceless(lines[..<start].joined(separator: " ")).hasSuffix(title),
      dialog.options.count == question.options.count + 1,
      zip(question.options, dialog.options).allSatisfy({
        spaceless($0.label) == spaceless($1.label)
      })
    else { return nil }
    return dialog
  }

  private static func spaceless<S: StringProtocol>(_ text: S) -> String {
    String(text.filter { !$0.isWhitespace })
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
