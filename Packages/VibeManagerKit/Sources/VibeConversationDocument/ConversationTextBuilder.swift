import Foundation
import VibeApplication
import VibeMarkdown
import VibePresentation

/// Writes the blocks of a conversation as text (#495), as the Mac's views show them
/// (`ConversationView`, `MessageViews`, `ToolBlockView`, `SubagentViews`): the user's messages on
/// the bubble's band under « You », the agent's answers as Markdown, reasoning and tools folded
/// under a title a click unfolds, sub-agents with their mission, activity and answer, and the
/// notices of the conversation in a secondary line.
///
/// What it folds and unfolds is the model's (`ConversationModel.isExpanded`): the builder is given
/// how to read it, so that it is tested without a model.
@MainActor
public struct ConversationTextBuilder {
  /// Whether a block shows its details.
  public var isExpanded: (ConversationBlock) -> Bool
  /// Whether a section kept under an identifier is unfolded, and its default.
  public var isToggled: (String, Bool) -> Bool
  /// Whether a sub-agent's block is unfolded.
  public var isSubagentExpanded: (ToolCall) -> Bool
  /// A message's Markdown, parsed once (`MarkdownCache`).
  public var markdown: (String) -> [MarkdownBlock]
  /// Whether the answer of this identifier is being read aloud (#511); `nil` where there is no
  /// voice, and no answer offers to be read.
  public var isReading: ((String) -> Bool)?
  /// Whether what is said can be asked about in the session's aside (#921).
  public var offersAside: Bool

  public init(
    isExpanded: @escaping (ConversationBlock) -> Bool,
    isToggled: @escaping (String, Bool) -> Bool,
    isSubagentExpanded: @escaping (ToolCall) -> Bool,
    markdown: @escaping (String) -> [MarkdownBlock] = MarkdownDocument.blocks(from:),
    isReading: ((String) -> Bool)? = nil, offersAside: Bool = false
  ) {
    self.isExpanded = isExpanded
    self.isToggled = isToggled
    self.isSubagentExpanded = isSubagentExpanded
    self.markdown = markdown
    self.isReading = isReading
    self.offersAside = offersAside
  }

  /// A block, with the empty line that ends it.
  ///
  /// - Parameter day: the words of the day it opens, over it.
  public func block(_ block: ConversationBlock, day: String? = nil) -> ConversationTextBlock {
    var paragraphs = self.paragraphs(block, indent: 0)
    if block.bookmarkMarkdown != nil, !Self.isTyped(block) {
      ConversationPassages.number(&paragraphs)
    }
    if let day {
      paragraphs.insert(
        ConversationParagraph(
          spans: [
            ConversationSpan(day, style: ConversationSpanStyle(color: .secondary, scale: 0.8))
          ], kind: .day), at: 0)
    }
    paragraphs.append(ConversationParagraph(spans: []))
    var text = ConversationTextBlock(id: block.id, paragraphs: paragraphs)
    text.offersAside = offersAside && Self.said(in: block) != nil
    return text
  }

  /// What the user or the agent says in a block, which an aside can be asked about (#921): neither a
  /// tool's work nor what the application or a coordinator wrote.
  static func said(in block: ConversationBlock) -> (
    text: String, author: ReplyQuote.Author, date: Date?
  )? {
    guard case .entry(let entry) = block else { return nil }
    let said: (text: String, author: ReplyQuote.Author)
    switch entry.content {
    case .agentText(let text): said = (text, .agent)
    case .userPrompt(let text, let attachments) where RelayedMessage(text) == nil:
      said = (ReplyLinks.shown(text, attachments: attachments).message, .user)
    default: return nil
    }
    guard !said.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return (said.text, said.author, entry.date)
  }

  /// A line of its own, the same for every conversation: one that is read or not written yet.
  public static func status(_ text: String, id: String = "status") -> ConversationTextBlock {
    ConversationTextBlock(
      id: id,
      paragraphs: [
        ConversationParagraph(
          spans: [ConversationSpan(text, style: ConversationSpanStyle(color: .secondary))]),
        ConversationParagraph(spans: []),
      ])
  }

  /// The line over the page, when earlier messages are not shown: a click shows more of them.
  public static func earlierMessages(count: Int) -> ConversationTextBlock {
    ConversationTextBlock(
      id: ConversationTextBlock.earlierID,
      paragraphs: [
        ConversationParagraph(
          spans: [
            ConversationSpan(
              "↑ " + String(localized: "\(count) earlier messages", bundle: .module),
              style: ConversationSpanStyle(isUnderlined: true, color: .accent),
              action: .showEarlier)
          ]),
        ConversationParagraph(spans: []),
      ])
  }

  /// The line under a page that stops before the end of the conversation (#903).
  public static func laterMessages(count: Int) -> ConversationTextBlock {
    ConversationTextBlock(
      id: ConversationTextBlock.laterID,
      paragraphs: [
        ConversationParagraph(
          spans: [
            ConversationSpan(
              "↓ " + String(localized: "\(count) later messages", bundle: .module),
              style: ConversationSpanStyle(isUnderlined: true, color: .accent),
              action: .showLater)
          ]),
        ConversationParagraph(spans: []),
      ])
  }

  func paragraphs(_ block: ConversationBlock, indent: Int) -> [ConversationParagraph] {
    switch block {
    case .toolGroup(_, let entries):
      return toolGroup(block, entries: entries, indent: indent)
    case .subagentGroup(_, let runs):
      return subagentGroup(block, runs: runs, indent: indent)
    case .entry(let entry):
      return self.entry(entry, block: block, indent: indent)
    }
  }

  private func entry(_ entry: ConversationEntry, block: ConversationBlock, indent: Int)
    -> [ConversationParagraph]
  {
    switch entry.content {
    case .userPrompt(let text, let attachments):
      return userPrompt(
        text, attachments: attachments, date: entry.date, indent: indent,
        aside: aside(on: block, indent: indent))
    case .agentText(let text):
      // Only the agent's own answers: a command in a sub-agent's work or a plan was not written for
      // the user to run (#548).
      return MarkdownText(indent: indent, offersCommands: indent == 0).paragraphs(markdown(text))
        + footer(
          entry.id, date: entry.date, indent: indent, aside: aside(on: block, indent: indent))
    case .reasoning(let text):
      return reasoning(text, id: entry.id, indent: indent)
    case .tool(let call) where call.kind == .subagent:
      return subagent(call, indent: indent)
    case .tool:
      return toolBlock(block, indent: indent)
    case .notice(.shell(let run)):
      return shellRun(run, indent: indent)
    case .notice(let notice):
      return [self.notice(notice, indent: indent)]
    }
  }

  // MARK: - Messages

  /// Whether the user typed the message: `userPrompt` numbers its passages, without the quote over it.
  private static func isTyped(_ block: ConversationBlock) -> Bool {
    guard case .entry(let entry) = block, case .userPrompt(let text, _) = entry.content else {
      return false
    }
    return RelayedMessage(text) == nil
  }

  private func userPrompt(
    _ text: String, attachments: [MessageAttachment], date: Date?, indent: Int,
    aside: ConversationSpan?
  ) -> [ConversationParagraph] {
    // Polyvibe's or the coordinator's, not the user's: who wrote it says so.
    if let relayed = RelayedMessage(text) {
      let author: String
      switch relayed.sender {
      case .application: author = "Polyvibe"
      case .coordinator(let name):
        author = String(localized: "Coordinator “\(name)”", bundle: .module)
      }
      let body = MarkdownText(indent: indent, background: .surface)
        .paragraphs(markdown(relayed.body))
      return [
        label(author, indent: indent, background: .surface, following: body.count)
      ] + body + time(date, indent: indent)
    }
    // Without the paths that became attachments, and the passage a reply quotes over it (#565).
    let (quote, shown) = ReplyLinks.shown(text, attachments: attachments)
    var paragraphs: [ConversationParagraph] = []
    if let quote {
      paragraphs.append(
        ConversationParagraph(
          style: ConversationParagraphStyle(
            indent: indent + 1, background: .bubble, isQuoted: true),
          spans: [
            ConversationSpan(
              quote.excerpt.replacingOccurrences(of: "\n", with: " "),
              style: ConversationSpanStyle(isItalic: true, color: .secondary))
          ]))
    }
    if !shown.isEmpty {
      let writer = MarkdownText(indent: indent, background: .bubble)
      var body = writer.paragraphs(markdown(shown))
      if indent == 0 {
        ConversationPassages.number(&body, typed: shown) { writer.paragraphs(markdown($0)) }
      }
      paragraphs += body
    }
    paragraphs.insert(
      label(
        String(localized: "You", bundle: .module), indent: indent, background: .bubble,
        following: paragraphs.count), at: 0)
    for (rank, attachment) in attachments.enumerated() {
      // An image pasted without a name has its rank, as on the Mac.
      let name =
        attachment.name ?? attachment.file?.lastPathComponent
        ?? (attachment.kind == .image
          ? String(localized: "Image \(rank + 1)", bundle: .module) : "")
      guard !name.isEmpty else { continue }
      var line = ConversationParagraph(
        style: ConversationParagraphStyle(
          indent: indent, background: .bubble, isTrailing: true),
        spans: [
          ConversationSpan(
            "📎 " + name, style: ConversationSpanStyle(color: .accent),
            action: attachment.file.map { .reveal($0.path) })
        ], kind: .attachment)
      line.attachment = attachment
      paragraphs.append(line)
    }
    return paragraphs + time(date, indent: indent, isTrailing: true, aside: aside)
  }

  /// « Aside » under a message (#921), the way of the keyboard too: its menu has the passage selected.
  private func aside(on block: ConversationBlock, indent: Int) -> ConversationSpan? {
    guard offersAside, indent == 0, Self.said(in: block) != nil else { return nil }
    return ConversationSpan(
      String(localized: "Aside", bundle: .module),
      style: ConversationSpanStyle(color: .secondary, scale: 0.9), action: .aside(block.id))
  }

  /// What is under a message, on one line.
  private static func line(_ spans: [ConversationSpan?]) -> [ConversationSpan] {
    let gap = ConversationSpan("   ", style: ConversationSpanStyle(color: .secondary))
    return Array(spans.compactMap { $0 }.map { [$0] }.joined(separator: [gap]))
  }

  /// When a message was sent, small under it, its full date under the pointer (#913). Nothing for a
  /// message without a date, nor in a sub-agent's work.
  private func time(
    _ date: Date?, indent: Int, isTrailing: Bool = false, aside: ConversationSpan? = nil
  ) -> [ConversationParagraph] {
    let spans = Self.line([aside, timeSpan(date)])
    guard indent == 0, !spans.isEmpty else { return [] }
    return [
      ConversationParagraph(
        style: ConversationParagraphStyle(spaceAbove: 4, isTrailing: isTrailing), spans: spans,
        kind: .control)
    ]
  }

  private func timeSpan(_ date: Date?) -> ConversationSpan? {
    date.map {
      ConversationSpan(
        ConversationDates.time($0), style: ConversationSpanStyle(color: .secondary, scale: 0.8),
        tooltip: ConversationDates.fullDate($0))
    }
  }

  /// Under an answer: the Mac's ▶, a click on which reads it aloud, or stops it, the aside, then its
  /// time. Not in a sub-agent's work.
  private func footer(_ id: String, date: Date?, indent: Int, aside: ConversationSpan?)
    -> [ConversationParagraph]
  {
    guard indent == 0, let isReading else { return time(date, indent: indent, aside: aside) }
    let title =
      isReading(id)
      ? "■ " + String(localized: "Stop Reading", bundle: .module)
      : "▶ " + String(localized: "Read Aloud", bundle: .module)
    return [
      ConversationParagraph(
        style: ConversationParagraphStyle(spaceAbove: 4),
        spans: Self.line([
          ConversationSpan(
            title, style: ConversationSpanStyle(color: .secondary, scale: 0.9),
            action: .readAloud(id)),
          aside, timeSpan(date),
        ]), kind: .control)
    ]
  }

  /// Who wrote a message, over it.
  private func label(
    _ text: String, indent: Int, background: ConversationParagraphStyle.Background,
    following: Int
  ) -> ConversationParagraph {
    ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent, background: background, spaceAbove: 4),
      spans: [
        ConversationSpan(
          text, style: ConversationSpanStyle(isBold: true, color: .secondary, scale: 0.9))
      ], kind: .author(following: following))
  }

  private func reasoning(_ text: String?, id: String, indent: Int) -> [ConversationParagraph] {
    guard let text, !text.isEmpty else {
      return [
        ConversationParagraph(
          style: ConversationParagraphStyle(indent: indent),
          spans: [
            ConversationSpan(
              String(localized: "Reasoning not shared by the agent", bundle: .module),
              style: ConversationSpanStyle(isItalic: true, color: .secondary, scale: 0.9))
          ])
      ]
    }
    let isExpanded = isToggled(id, false)
    var paragraphs = [
      ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent),
        spans: [
          ConversationSpan(
            Self.chevron(isExpanded) + String(localized: "Reasoning", bundle: .module),
            style: ConversationSpanStyle(isItalic: true, color: .secondary, scale: 0.9),
            action: .fold(ConversationFold(.toggle(id), expands: !isExpanded)))
        ],
        kind: .title(
          ConversationTitle(isExpanded: isExpanded, prefix: Self.chevron(isExpanded))))
    ]
    if isExpanded {
      paragraphs += MarkdownText(indent: indent + 1, isSecondary: true).paragraphs(markdown(text))
    }
    return paragraphs
  }

  private func shellRun(_ run: ShellRun, indent: Int) -> [ConversationParagraph] {
    var paragraphs = [
      ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent, background: .surface),
        spans: [
          ConversationSpan(
            "! " + run.command,
            style: ConversationSpanStyle(isBold: true, isMonospaced: true, color: .text))
        ], kind: .title(ConversationTitle(symbolName: "terminal", prefix: "! ")))
    ]
    if let output = run.output, !output.text.isEmpty {
      paragraphs += self.output(output, indent: indent + 1)
    }
    if let output = run.errorOutput, !output.text.isEmpty {
      paragraphs += self.output(output, indent: indent + 1, isError: true)
    }
    return paragraphs
  }

  private func notice(_ notice: ConversationNotice, indent: Int) -> ConversationParagraph {
    let text: String
    var role = ConversationTextRole.secondary
    var isMonospaced = false
    switch notice {
    case .chapter(let name, _): text = "── \(name) ──"
    case .accountLimit(let previous, let next, _, _):
      text = String(
        localized: "\(previous) reached its limit, continuing with \(next)", bundle: .module)
    case .interrupted: text = String(localized: "Interrupted", bundle: .module)
    case .compacted: text = String(localized: "Context compacted", bundle: .module)
    case .olderFormat:
      text = String(
        localized: "This transcript is too old to show the agent's tools.", bundle: .module)
    case .command(let command):
      text = command
      isMonospaced = true
    case .shell(let run):
      text = "! " + run.command
      isMonospaced = true
    case .error(let error):
      text = "⚠ " + error
      role = .failure
    case .information(let information): text = information
    }
    return ConversationParagraph(
      style: ConversationParagraphStyle(indent: indent),
      spans: [
        ConversationSpan(
          text, style: ConversationSpanStyle(isMonospaced: isMonospaced, color: role, scale: 0.9))
      ])
  }

  // MARK: - Pieces shared by tools and sub-agents

  /// Written after the title of a call that went well: the others say it in words.
  static let success = "  ✓"

  static func chevron(_ isExpanded: Bool) -> String {
    isExpanded ? "▾ " : "▸ "
  }

  /// What a call printed: monospaced, in the failure's colour when it is an error, with what was
  /// left out of its middle.
  func output(_ output: ToolOutput, indent: Int, isError: Bool = false)
    -> [ConversationParagraph]
  {
    let role: ConversationTextRole = isError || output.isError ? .failure : .codeText
    var paragraphs = output.text.split(
      omittingEmptySubsequences: false, whereSeparator: \.isNewline
    ).map {
      line in
      ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent, background: .code),
        spans: line.isEmpty
          ? []
          : [
            ConversationSpan(
              String(line), style: ConversationSpanStyle(isMonospaced: true, color: role))
          ])
    }
    if output.omittedByteCount > 0 {
      let size = ByteCountFormatter.string(
        fromByteCount: Int64(output.omittedByteCount), countStyle: .file)
      paragraphs.append(
        ConversationParagraph(
          style: ConversationParagraphStyle(indent: indent),
          spans: [
            ConversationSpan(
              String(localized: "\(size) left out of the middle", bundle: .module),
              style: ConversationSpanStyle(color: .secondary, scale: 0.9))
          ]))
    }
    return paragraphs
  }

  /// The words of a state, as the Mac's views say them.
  public static func label(for state: ToolCallState) -> String {
    switch state {
    case .running: return String(localized: "running", bundle: .module)
    case .awaitingPermission:
      return String(localized: "waiting for your permission", bundle: .module)
    case .succeeded: return String(localized: "succeeded", bundle: .module)
    case .failed: return String(localized: "failed", bundle: .module)
    case .refused: return String(localized: "not allowed", bundle: .module)
    case .interrupted: return String(localized: "interrupted", bundle: .module)
    }
  }

  static func role(for state: ToolCallState) -> ConversationTextRole {
    switch state {
    case .failed: return .failure
    case .succeeded: return .success
    case .refused, .awaitingPermission: return .warning
    default: return .secondary
    }
  }
}
