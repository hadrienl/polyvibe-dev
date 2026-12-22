import Foundation

/// A block of the conversation written as text (#495): its paragraphs, one after the other, for one
/// native text view that holds the whole page — a `GtkTextView` on Linux, a `TextBlock` of WinUI on
/// Windows. One view for every message is what lets a selection cross messages there, and costs one
/// element where WinUI counts each one (#763).
///
/// Every block ends with an empty paragraph, the space between two blocks: a view writes each
/// paragraph followed by a line break, and the blocks follow one another without anything added.
public struct ConversationTextBlock: Hashable, Sendable, Identifiable {
  /// The `ConversationBlock`'s identifier: the same block keeps it as it grows.
  public let id: String
  public var paragraphs: [ConversationParagraph]

  public init(id: String, paragraphs: [ConversationParagraph]) {
    self.id = id
    self.paragraphs = paragraphs
  }

  /// Its text as a view holds it: each paragraph followed by a line break.
  public var text: String {
    paragraphs.map { $0.text + "\n" }.joined()
  }
}

/// A line of the conversation as its view lays it out — wrapped at the view's width.
public struct ConversationParagraph: Hashable, Sendable {
  public var style: ConversationParagraphStyle
  public var spans: [ConversationSpan]

  public init(
    style: ConversationParagraphStyle = ConversationParagraphStyle(), spans: [ConversationSpan]
  ) {
    self.style = style
    self.spans = spans
  }

  /// Its text, without the line break that ends it. A span never holds one: a code block is a
  /// paragraph per line.
  public var text: String { spans.map(\.text).joined() }
}

public struct ConversationParagraphStyle: Hashable, Sendable {
  /// The band behind the whole line: code, a diff's added or removed line, the user's message, a
  /// tool's block.
  public enum Background: Hashable, Sendable, CaseIterable {
    case code, added, removed, bubble, surface, warning
  }

  /// How far in it starts, in levels of a list or of a block inside a block.
  public var indent: Int
  public var background: Background?
  /// A heading, or the first line of a message, keeps some space above it, in points.
  public var spaceAbove: Double

  public init(indent: Int = 0, background: Background? = nil, spaceAbove: Double = 0) {
    self.indent = indent
    self.background = background
    self.spaceAbove = spaceAbove
  }
}

/// A piece of a paragraph with one style.
public struct ConversationSpan: Hashable, Sendable {
  public var text: String
  public var style: ConversationSpanStyle
  /// What a click on it does: a link opens, a block's title folds or unfolds it.
  public var action: ConversationTextAction?

  public init(
    _ text: String, style: ConversationSpanStyle = ConversationSpanStyle(),
    action: ConversationTextAction? = nil
  ) {
    self.text = text
    self.style = style
    self.action = action
  }
}

public struct ConversationSpanStyle: Hashable, Sendable {
  public var isBold: Bool
  public var isItalic: Bool
  public var isMonospaced: Bool
  public var isStrikethrough: Bool
  public var isUnderlined: Bool
  /// Inline code: monospaced, on the code's background where the view can draw one under a word.
  public var isCode: Bool
  public var color: ConversationTextRole
  /// Relative to the conversation's text size: headings are larger, notes smaller.
  public var scale: Double

  public init(
    isBold: Bool = false, isItalic: Bool = false, isMonospaced: Bool = false,
    isStrikethrough: Bool = false, isUnderlined: Bool = false, isCode: Bool = false,
    color: ConversationTextRole = .text, scale: Double = 1
  ) {
    self.isBold = isBold
    self.isItalic = isItalic
    self.isMonospaced = isMonospaced
    self.isStrikethrough = isStrikethrough
    self.isUnderlined = isUnderlined
    self.isCode = isCode
    self.color = color
    self.scale = scale
  }
}

/// The colour a span takes, named by what it is: the theme of the conversation says which colour
/// that is (`ConversationTheme`).
public enum ConversationTextRole: Hashable, Sendable, CaseIterable {
  case text, secondary, accent, bubbleText, codeText
  case keyword, string, comment, number, type, function
  case added, removed, success, failure, warning
}

/// What a click on a span does. A fold carries the state it leads to: the text is written again
/// once it is folded or unfolded.
public enum ConversationTextAction: Hashable, Sendable {
  /// A web or mail address (`MarkdownDocument.safeLink`), opened in the default browser.
  case open(URL)
  /// A file a message names: shown in the file manager, never opened (ADR 0025).
  case reveal(String)
  /// A tool's block or a group of them, folded or unfolded (`ConversationModel.setExpanded`).
  case fold(ConversationFold)
  /// The earlier messages of the conversation, a page more.
  case showEarlier
  /// An answer of the agent, by its entry's identifier: read aloud, or silenced (#511).
  case readAloud(String)
}

public struct ConversationFold: Hashable, Sendable {
  public enum Target: Hashable, Sendable {
    /// A block, or a section of one, by the identifier its expansion is kept under.
    case toggle(String)
    /// A sub-agent's block: unfolding one may read its transcript.
    case subagent(callID: String)
    /// A sub-agent's activity: read while it is unfolded.
    case subagentActivity(callID: String)
  }

  public let target: Target
  /// Unfolded after the click.
  public let expands: Bool

  public init(_ target: Target, expands: Bool) {
    self.target = target
    self.expands = expands
  }
}
