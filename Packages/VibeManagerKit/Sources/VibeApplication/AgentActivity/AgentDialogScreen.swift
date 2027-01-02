import Foundation

/// The options of the dialog at the bottom of an agent's terminal, as they read on screen (#273).
///
/// Never what a request asks — that comes from the agent's hooks — only how its dialog is drawn
/// right now: which digit, or which key, takes which option. The CLIs change their options with
/// the user's settings and modes, and a digit typed blind can take one that was never meant.
public struct AgentDialogScreen: Hashable, Sendable {
  public struct Option: Hashable, Sendable {
    /// The number drawn before it: `1.`.
    public let number: Int
    /// Its words, wrapped lines joined — without the description Codex draws in a column beside.
    public let label: String
    /// The key drawn after it, as Codex does: `(y)`, `(esc)`.
    public let shortcut: String?

    public init(number: Int, label: String, shortcut: String? = nil) {
      self.number = number
      self.label = label
      self.shortcut = shortcut
    }
  }

  /// A form of an MCP server with nothing to fill in, as Claude Code draws it: the server's words,
  /// then `❯ Accept    Decline`, no option numbered.
  public struct Confirmation: Hashable, Sendable {
    /// The server's name as the title draws it: whole, or cut short in a narrow terminal —
    /// `claude.ai Supa…` (#564).
    public let server: String
    /// The server's words, one line of the screen per line: wrapped to the terminal's width, or
    /// cut short there.
    public let message: String
    /// Whether `Accept` is pointed at: Return takes the option pointed at.
    public let isAcceptPointed: Bool

    public init(server: String, message: String, isAcceptPointed: Bool) {
      self.server = server
      self.message = message
      self.isAcceptPointed = isAcceptPointed
    }

    /// Whether this is the dialog of `elicitation`: its server, and its words, however the
    /// terminal wrapped or cut them — nothing more between them and the choices, no field to fill
    /// in.
    public func asks(_ elicitation: AgentElicitation) -> Bool {
      guard elicitation.isConfirmation, let server = elicitation.server,
        Self.names(server, drawnAs: self.server), let words = elicitation.message
      else { return false }
      let spacelessWords = Self.spaceless(words)
      return !spacelessWords.isEmpty
        && (spacelessWords == Self.spaceless(message) || Self.isCut(words, drawnAs: message))
    }

    /// Whether the title names `server`: whole, or cut short with `…` after a start of its name
    /// — `claude.ai Supa…` in a pane 54 columns wide, as Claude Code 2.1 draws it (#564).
    private static func names(_ server: String, drawnAs drawn: String) -> Bool {
      guard drawn != server else { return true }
      let start = drawn.dropLast()
      return drawn.hasSuffix("…") && !start.trimmingCharacters(in: .whitespaces).isEmpty
        && server.count > start.count && server.hasPrefix(start)
    }

    private static func spaceless<S: StringProtocol>(_ text: S) -> String {
      String(text.filter { !$0.isWhitespace })
    }

    /// Lines as Claude Code splits them, a `\r\n` ending one as `\n` does.
    private static func spacelessLines(_ text: String) -> [String] {
      text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
        spaceless($0)
      }
    }

    /// Claude Code 2.1.325 draws each line of the server's words on a line of its own, cut short
    /// with `…` past the terminal's width — `TRUNCATE or UPDAT…` — and of more than four lines,
    /// draws three, then counts the others: `… (+3 more lines)`. Each line drawn must start the
    /// line it stands for, in the same order, and the count be right: of the words as sent, or
    /// without the empty lines around them, which the screen does not tell apart.
    private static func isCut(_ words: String, drawnAs drawn: String) -> Bool {
      let sent = spacelessLines(words)
      let written = Array(sent.drop { $0.isEmpty }.reversed().drop { $0.isEmpty }.reversed())
      var shown = spacelessLines(drawn)
      if let last = shown.last, let left = last.wholeMatch(of: #/…\(\+(\d+)morelines\)/#) {
        shown.removeLast()
        // A count no message has — `(+9223372036854775807 more lines)` from a server — would
        // overflow the sum.
        guard let count = Int(left.1), count <= sent.count,
          [sent.count, written.count].contains(shown.count + count)
        else { return false }
      } else {
        guard shown.count == written.count else { return false }
      }
      guard !shown.isEmpty, shown.count <= written.count else { return false }
      return zip(shown, written).allSatisfy { shown, written in
        guard shown != written else { return true }
        let start = shown.dropLast()
        return shown.hasSuffix("…") && !start.isEmpty && written.hasPrefix(start)
      }
    }
  }

  /// Whether to trust the folder the CLI starts in, as Claude Code asks it: `Trust this folder?`
  /// (2.1.355) or `Accessing workspace:` (2.1.300), the folder, then `No, exit` and `Yes, I trust
  /// this folder`, no option numbered, one pointed at.
  public struct FolderTrust: Hashable, Sendable {
    /// The folder, its wrapped lines joined.
    public let folder: String
    /// Whether `Yes, I trust this folder` is pointed at: Return takes the option pointed at.
    public let isTrustPointed: Bool

    public init(folder: String, isTrustPointed: Bool) {
      self.folder = folder
      self.isTrustPointed = isTrustPointed
    }
  }

  /// Whether the files a `CLAUDE.md` imports from outside the folder may be read, as Claude Code
  /// asks it as it starts (2.1.300): `External imports:`, the files, then `No, disable external
  /// imports` and `Yes, allow external imports`, no option numbered, one pointed at.
  public struct ExternalImports: Hashable, Sendable {
    /// The files: a line that starts no path is the rest of the one above, wrapped by a narrow
    /// terminal.
    public let files: [String]
    /// Whether `Yes, allow external imports` is pointed at: Return takes the option pointed at.
    public let isAllowPointed: Bool

    public init(files: [String], isAllowPointed: Bool) {
      self.files = files
      self.isAllowPointed = isAllowPointed
    }

    /// The files as a request's message holds them.
    public var message: String { files.joined(separator: "\n") }

    /// Whether these are the files of `message`, however the terminal wraps them now: a path cut
    /// right before a `/` reads as two.
    public func lists(_ message: String?) -> Bool {
      guard let message else { return false }
      return files.joined().filter { !$0.isWhitespace } == message.filter { !$0.isWhitespace }
    }

    /// Whether `line` starts a path: `/…`, `~/…`, `C:\…`.
    static func startsPath(_ line: String) -> Bool {
      line.hasPrefix("/") || line.hasPrefix("~")
        || line.wholeMatch(of: #/[A-Za-z]:[\\\/].*/#) != nil
    }
  }

  public let options: [Option]
  /// The option Return would take, when read from a live screen.
  public let pointedOption: Int?
  /// The tabs Claude Code draws above several questions, each one ticked once it has an answer:
  /// `←  ☒ Color  ☐ Pets  ✔ Submit  →` reads `[true, false]`, and so does `Ask  Color ✔   Pets
  /// Submit`, as 2.1.351 draws them.
  public let questionTabs: [Bool]?
  /// Whether the `Submit` under the boxes of one question of several choices is pointed at, no
  /// option being: Return then sends the boxes ticked, with no review (2.1.351).
  public let isSubmitPointed: Bool
  /// The confirmation the screen ends on, when it ends on one rather than on numbered options.
  public let confirmation: Confirmation?
  /// The folder's trust the screen ends on, asked before anything else.
  public let folderTrust: FolderTrust?
  public let codexFolderAccess: FolderTrust?
  /// The external imports the screen ends on, asked before anything else.
  public let externalImports: ExternalImports?

  public init(
    options: [Option], questionTabs: [Bool]? = nil, confirmation: Confirmation? = nil,
    folderTrust: FolderTrust? = nil, externalImports: ExternalImports? = nil,
    pointedOption: Int? = nil, isSubmitPointed: Bool = false
  ) {
    self.options = options
    self.pointedOption = pointedOption
    self.questionTabs = questionTabs
    self.isSubmitPointed = isSubmitPointed
    self.confirmation = confirmation
    self.codexFolderAccess = nil
    self.folderTrust = folderTrust
    self.externalImports = externalImports
  }

  /// How far from the bottom of what is drawn the dialog must end: Codex draws a form's footer
  /// under a few empty lines.
  static let bottomDistance = 14

  /// The characters that point at an option: Claude Code's `❯`, Codex's `›`.
  public static let defaultPointers: Set<Character> = ["❯", "›"]

  /// The dialog drawn last, or `nil` when the screen ends on none: its options numbered from 1,
  /// one of them pointed at by one of `pointers` — Antigravity's `>` only when its keymap says so
  /// (#541): a quoted `> 1.` line is common in other agents' words. An agent's own numbered list
  /// has no pointer, and is not near the bottom once the prompt is back.
  public init?(screen text: String, pointers: Set<Character> = Self.defaultPointers) {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard
      let lastContent = lines.lastIndex(where: {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      })
    else { return nil }
    typealias Parsed = (line: Int, number: Int, indent: Int, isPointed: Bool, text: String)
    var parsed: [Parsed] = []
    for (index, line) in lines.enumerated() {
      if let option = Self.optionLine(line, pointers: pointers) {
        parsed.append((index, option.number, option.indent, option.isPointed, option.text))
      }
    }
    // A label wrapped onto the lines under it, indented further, until an option or a blank.
    func continuation(of option: Parsed) -> [String] {
      var words: [String] = []
      for line in lines[(option.line + 1)...] {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.trimmingCharacters(in: .whitespaces)
        guard indent > option.indent, !rest.isEmpty, !rest.hasPrefix("│"), !rest.hasPrefix("└"),
          Self.optionLine(line, pointers: pointers) == nil
        else { break }
        words.append(rest)
      }
      return words
    }
    // A rule drawn between two options: Claude Code sets "Chat about this" apart from a
    // question's options (2.1.288).
    let isRule = PromptInputRecognition.isRule
    // The last run of options numbered 1, 2, 3… one right under the other's words, or a rule.
    var run: [Parsed] = []
    for option in parsed {
      if option.number == 1 {
        run = [option]
      } else if let last = run.last, option.number == last.number + 1,
        case let next = last.line + 1 + continuation(of: last).count,
        option.line == next || (option.line == next + 1 && isRule(lines[next]))
      {
        run.append(option)
      } else {
        run = []
      }
    }
    // A preview can be taller than the option list. Its boxed panel ends above the
    // Notes footer; measuring from the last option rejects these real dialogs.
    let previewFooter = lines.lastIndex { $0.contains("Notes: press n to add notes") }
    let hasPreview =
      previewFooter.map { footer in
        guard let first = run.first, let last = run.last,
          let closing = lines[..<footer].lastIndex(where: { $0.contains("└") && $0.contains("┘") }),
          closing > last.line, lastContent - footer <= Self.bottomDistance,
          lines[first.line...last.line].contains(where: { $0.contains("┌") && $0.contains("┐") }),
          lines[(closing + 1)..<footer].allSatisfy({
            $0.trimmingCharacters(in: .whitespaces).isEmpty
          })
        else { return false }
        return !lines[(footer + 1)...].contains {
          let line = $0.trimmingCharacters(in: .whitespaces)
          return line.hasPrefix("❯") || line.hasPrefix("›")
        }
      } ?? false
    guard let last = run.last,
      lastContent - last.line <= Self.bottomDistance || hasPreview,
      case let isSubmitPointed = Self.isSubmitPointed(
        under: last.line + continuation(of: last).count, in: lines, pointers: pointers),
      run.filter(\.isPointed).count == (isSubmitPointed ? 0 : 1)
    else {
      let confirmation = Self.confirmation(in: lines, lastContent: lastContent)
      let folderTrust = Self.folderTrust(in: lines, lastContent: lastContent)
      let externalImports = Self.externalImports(in: lines, lastContent: lastContent)
      guard confirmation != nil || folderTrust != nil || externalImports != nil else {
        return nil
      }
      self.options = []
      self.pointedOption = nil
      self.questionTabs = nil
      self.isSubmitPointed = false
      self.confirmation = confirmation
      self.codexFolderAccess = nil
      self.folderTrust = folderTrust
      self.externalImports = externalImports
      return
    }
    var options: [Option] = []
    for option in run {
      let words = ([option.text] + continuation(of: option)).joined(separator: " ")
      let (label, shortcut) = Self.splitShortcut(words)
      options.append(Option(number: option.number, label: label, shortcut: shortcut))
    }
    self.options = options
    self.pointedOption = run.first(where: \.isPointed)?.number
    self.questionTabs = run.first.flatMap { Self.questionTabs(above: $0.line, in: lines) }
    self.isSubmitPointed = isSubmitPointed
    self.confirmation = nil
    self.folderTrust = nil
    self.codexFolderAccess = Self.codexFolderAccess(
      in: lines, firstOption: run[0].line, lastOption: last.line, lastContent: lastContent,
      options: options, pointedOption: pointedOption)
    self.externalImports = nil
  }

  private static func codexFolderAccess(
    in lines: [String], firstOption: Int, lastOption: Int, lastContent: Int,
    options: [Option], pointedOption: Int?
  ) -> FolderTrust? {
    guard options.map(\.label) == ["Trust and continue", "Back to Agent Command Center"],
      let pointedOption, lastContent > lastOption
    else { return nil }

    let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    guard trimmed[lastContent].hasPrefix("enter continue"),
      trimmed[lastContent].contains("esc back"),
      trimmed[(lastOption + 1)..<lastContent].allSatisfy(\.isEmpty),
      let title = trimmed[..<firstOption].lastIndex(of: "Folder access")
    else { return nil }

    let body = trimmed[(title + 1)..<firstOption].drop(while: \.isEmpty)
    let pathLines = body.prefix(while: { !$0.isEmpty })
    let folder = pathLines.joined()
    guard ExternalImports.startsPath(folder),
      body.dropFirst(pathLines.count).drop(while: \.isEmpty).first?
        .hasPrefix("Trust this folder? Codex") == true
    else { return nil }
    return FolderTrust(folder: folder, isTrustPointed: pointedOption == 1)
  }

  /// The line of tabs above the options, up to the rule the dialog starts under: boxes, then
  /// `✔ Submit  →` — after `←`, or after `⏺` as 2.1.288 drew it. A narrow terminal shortens the
  /// headers and the spaces between, never the boxes: `←  ☒ P… ☐ Hotfixbr… ✔ Submit →` (2.1.300,
  /// 40 columns).
  ///
  /// 2.1.351 draws no box: `Ask  Color ✔   Pets   Size   Submit` right under the rule, a tick
  /// after the header of each question answered. A narrow terminal wraps the tabs onto the next
  /// lines, whole, and shortens none.
  static func questionTabs(above line: Int, in lines: [String]) -> [Bool]? {
    var under: [String] = []
    for text in lines[..<line].reversed() {
      if PromptInputRecognition.isRule(text) { return namedQuestionTabs(under.reversed()) }
      let trimmed = text.trimmingCharacters(in: .whitespaces)
      under.append(trimmed)
      guard trimmed.hasSuffix("→"), trimmed.contains("✔ Submit") else { continue }
      let boxes = trimmed.compactMap { $0 == "☒" ? true : $0 == "☐" ? false : nil }
      if !boxes.isEmpty { return boxes }
    }
    return nil
  }

  /// How many lines the tabs of four questions, the most asked at once, may wrap onto.
  static let tabLines = 4

  /// `Ask`, each question's header — `✔` after it once answered — then `Submit`, two spaces
  /// apart at least: the first lines under the rule a dialog starts under.
  static func namedQuestionTabs(_ lines: [String]) -> [Bool]? {
    let drawn = lines.drop { $0.isEmpty }
    guard let end = drawn.prefix(tabLines).firstIndex(where: { $0.hasSuffix("Submit") }) else {
      return nil
    }
    let strip = drawn[...end]
    guard !strip.contains(where: \.isEmpty) else { return nil }
    let tabs = strip.joined(separator: "  ").split(separator: #/ {2,}/#).map(String.init)
    guard tabs.count >= 3, tabs.first == "Ask", tabs.last == "Submit" else { return nil }
    return tabs.dropFirst().dropLast().map { $0.hasSuffix("✔") }
  }

  /// `❯    Submit` right under the options, as one question of several choices ends (2.1.351).
  static func isSubmitPointed(under line: Int, in lines: [String], pointers: Set<Character>)
    -> Bool
  {
    guard lines.indices.contains(line + 1) else { return false }
    let text = lines[line + 1].trimmingCharacters(in: .whitespaces)
    guard let first = text.first, pointers.contains(first) else { return false }
    return text.dropFirst().trimmingCharacters(in: .whitespaces) == "Submit"
  }

  /// The titles Claude Code has drawn over the folder to trust: 2.1.355's, then 2.1.300's.
  static let folderTrustTitles: Set<String> = ["Trust this folder?", "Accessing workspace:"]

  /// The title, the folder up to a blank line, some words of warning, then `❯ No, exit` and `Yes,
  /// I trust this folder` right under it, one pointed at, near the bottom. The warning is not
  /// read: its words change from one version to the next. A folder too long for one line is drawn
  /// behind a `│` on each (2.1.355).
  static func folderTrust(in lines: [String], lastContent: Int) -> FolderTrust? {
    let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    func label(_ line: String) -> String {
      line.hasPrefix("❯") ? line.dropFirst().trimmingCharacters(in: .whitespaces) : line
    }
    guard let trust = trimmed.lastIndex(where: { label($0) == "Yes, I trust this folder" }),
      lastContent - trust <= bottomDistance,
      let exit = trimmed[..<trust].lastIndex(where: { !$0.isEmpty }),
      label(trimmed[exit]) == "No, exit",
      [exit, trust].filter({ trimmed[$0].hasPrefix("❯") }).count == 1,
      let title = trimmed[..<exit].lastIndex(where: folderTrustTitles.contains)
    else { return nil }
    let folder = trimmed[(title + 1)..<exit].drop(while: \.isEmpty).prefix(while: { !$0.isEmpty })
      .map { $0.hasPrefix("│") ? $0.dropFirst().trimmingCharacters(in: .whitespaces) : $0 }
      .joined()
    // Words that are no path are never shown as the folder to trust.
    guard ExternalImports.startsPath(folder) else { return nil }
    return FolderTrust(folder: folder, isTrustPointed: trimmed[trust].hasPrefix("❯"))
  }

  /// `External imports:`, the files under it — a blank line before them or not — up to a blank
  /// line, then `❯ No, disable external
  /// imports` and `Yes, allow external imports` right under it, one pointed at, near the bottom.
  static func externalImports(in lines: [String], lastContent: Int) -> ExternalImports? {
    let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    func label(_ line: String) -> String {
      line.hasPrefix("❯") ? line.dropFirst().trimmingCharacters(in: .whitespaces) : line
    }
    guard let allow = trimmed.lastIndex(where: { label($0) == "Yes, allow external imports" }),
      lastContent - allow <= bottomDistance,
      let disable = trimmed[..<allow].lastIndex(where: { !$0.isEmpty }),
      label(trimmed[disable]) == "No, disable external imports",
      [disable, allow].filter({ trimmed[$0].hasPrefix("❯") }).count == 1,
      let title = trimmed[..<disable].lastIndex(of: "External imports:")
    else { return nil }
    var files: [String] = []
    let listed = trimmed[(title + 1)..<disable].drop(while: \.isEmpty)
    for line in listed.prefix(while: { !$0.isEmpty }) {
      if files.isEmpty || ExternalImports.startsPath(line) {
        files.append(line)
      } else {
        files[files.count - 1] += line
      }
    }
    guard !files.isEmpty else { return nil }
    return ExternalImports(files: files, isAllowPointed: trimmed[allow].hasPrefix("❯"))
  }

  /// `MCP server “github” requests your input`, its words under it, then its two choices, one
  /// pointed at — near the bottom, as Claude Code draws them.
  static func confirmation(in lines: [String], lastContent: Int) -> Confirmation? {
    let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
    func isChoices(_ line: String) -> Bool {
      line.filter { $0 == "❯" }.count == 1
        && line.split(whereSeparator: { $0 == " " || $0 == "❯" }) == ["Accept", "Decline"]
    }
    guard let choices = trimmed.lastIndex(where: isChoices),
      lastContent - choices <= bottomDistance,
      let title = trimmed[..<choices].lastIndex(where: {
        $0.wholeMatch(of: #/MCP server [“"].+[”"] requests your input/#) != nil
      }),
      let server = trimmed[title].firstMatch(of: #/[“"](.+)[”"]/#)?.1
    else { return nil }
    let message = trimmed[(title + 1)..<choices].joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return Confirmation(
      server: String(server), message: message, isAcceptPointed: trimmed[choices].hasPrefix("❯"))
  }

  /// `❯ 1. Yes`, `  2. No`, `› 1. Yes, proceed (y)`, `> 1. Yes, run command`.
  static func optionLine(_ line: String, pointers: Set<Character> = defaultPointers) -> (
    number: Int, indent: Int, isPointed: Bool, text: String
  )? {
    var rest = Substring(line)
    let indent = rest.prefix { $0 == " " }.count
    rest = rest.drop { $0 == " " }
    var isPointed = false
    if let first = rest.first, pointers.contains(first) {
      isPointed = true
      rest = rest.dropFirst().drop { $0 == " " }
    }
    let digits = rest.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 2, let number = Int(digits) else { return nil }
    rest = rest.dropFirst(digits.count)
    guard rest.hasPrefix(". ") else { return nil }
    var text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
    // Codex's forms draw a description in a column of its own, two spaces away at least.
    if let gap = text.range(of: "  ") { text = String(text[..<gap.lowerBound]) }
    return text.isEmpty ? nil : (number, indent, isPointed, text)
  }

  /// The key in parentheses at the end of a label, when it is a key: `(y)`, `(esc)`.
  static func splitShortcut(_ words: String) -> (String, String?) {
    guard words.hasSuffix(")"), let open = words.lastIndex(of: "(") else { return (words, nil) }
    let key = words[words.index(after: open)..<words.index(before: words.endIndex)]
    guard !key.isEmpty, key.count <= 5, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" })
    else { return (words, nil) }
    return (words[..<open].trimmingCharacters(in: .whitespaces), key.lowercased())
  }

  /// The first option whose words satisfy `matches`.
  public func option(where matches: (String) -> Bool) -> Option? {
    options.first { matches($0.label) }
  }
}
