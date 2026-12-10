import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

// What the conversation says of its blocks, through the views' own wording (#492): the parts of
// `ConversationModel` that read Markdown and name tools as the messages draw them stay here.
extension ConversationModel {
  /// A session's conversation, its bookmarks measured as the messages draw their text.
  public convenience init(sessionID: SessionID, clock: CalendarClock = .shared) {
    self.init(
      sessionID: sessionID, clock: clock,
      measureUnits: { MarkdownUnits.units(in: $0.bookmarkContents) })
  }

  /// What a bookmark says of its message, as the rotor reads it: the start of its text, or what
  /// the tools did. A message Polyvibe or a coordinator sent (#568) says who wrote it, as it
  /// does folded, before its words.
  public static func bookmarkLabel(of block: ConversationBlock) -> String {
    guard let relayed = relayedMessage(of: block) else { return bookmarkExcerpt(of: block) }
    // Polyvibe's summary names the sessions already, when there are any.
    let summary = RelayedMessageView.summary(of: relayed)
    if case .application = relayed.sender, !relayed.children.isEmpty { return oneLine(summary) }
    let words = bookmarkExcerpt(of: block)
    return words.isEmpty ? summary : oneLine(summary + " · " + words)
  }

  /// The start of a bookmarked message, under who wrote it in its preview: for Polyvibe's
  /// news, the sessions it is about, never their identifiers — its words when it names none —;
  /// for a coordinator's message, its words as they read; for the user's, their words as the
  /// conversation shows them.
  public static func bookmarkExcerpt(of block: ConversationBlock) -> String {
    if let relayed = relayedMessage(of: block) {
      if case .application = relayed.sender, !relayed.children.isEmpty {
        return oneLine(relayed.children.joined(separator: ", "))
      }
      return oneLine(plainText(ofMarkdown: relayed.body))
    }
    let text: String
    switch block {
    case .entry(let entry):
      switch entry.content {
      case .userPrompt(let prompt, let attachments):
        // As its bubble shows it — a reply's own words (#565), without the paths that became
        // attachments —, and without the note Polyvibe put in front once coordination was
        // turned on or off (#352): the bubble keeps it, but it would name every such message
        // alike.
        let shown = ReplyLinks.shown(prompt, attachments: attachments).message
        text = CoordinatorInstructions.userText(of: shown) ?? shown
      case .agentText(let answer), .reasoning(let answer?):
        // As it reads, without its Markdown: only its start is shown, only its start is read.
        text = plainText(ofMarkdown: String(answer.prefix(2000)))
      case .reasoning(nil):
        text = String(localized: "Reasoning not shared by the agent", bundle: .module)
      default: text = ToolBlockView.accessibilityTitle(of: block)
      }
    case .toolGroup, .subagentGroup:
      text = ToolBlockView.accessibilityTitle(of: block)
    }
    return oneLine(text)
  }

  private static func oneLine(_ text: String) -> String {
    let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    return flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
  }

  /// Markdown as it reads, without its marks — a list's, a heading's, a quote's included —, its
  /// blocks one after the other.
  static func plainText(ofMarkdown markdown: String) -> String {
    guard let parsed = try? AttributedString(markdown: markdown) else { return markdown }
    var text = ""
    var block: PresentationIntent?
    for run in parsed.runs {
      let intent = run.presentationIntent
      // A rule says nothing.
      if intent?.components.contains(where: { $0.kind == .thematicBreak }) == true { continue }
      var piece = Substring(String(parsed[run.range].characters))
      if intent != block {
        // Parsed whole, blocks lose what stood between them: one space between each, whatever
        // a block of code ended with.
        while text.last?.isWhitespace == true { text.removeLast() }
        piece = piece.drop(while: \.isWhitespace)
        if !text.isEmpty, !piece.isEmpty { text += " " }
      }
      block = intent
      text += piece
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What the agent last said, as plain text: what Read Last Output (⌃⌥⌘O) reads in a
  /// conversation (#227). `nil` before the agent has said anything.
  public var lastAgentMessage: String? {
    for entry in latestSnapshot.entries.reversed() {
      guard case .agentText(let text) = entry.content else { continue }
      let plain = MarkdownDocument.plainText(from: text)
      if !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return plain }
    }
    return nil
  }
}
