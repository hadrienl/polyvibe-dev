import Foundation
import VibeApplication

/// A block of the conversation written as text (#495): its paragraphs, one after the other, for one
/// native text view that holds the whole page, a `GtkTextView` on Linux: one view for every message is
/// what lets a selection cross messages. Windows draws elements of its own from the same paragraphs
/// (`ConversationPiece`).
///
/// Every block ends with an empty paragraph, the space between two blocks: a view writes each
/// paragraph followed by a line break, and the blocks follow one another without anything added.
public struct ConversationTextBlock: Hashable, Sendable, Identifiable {
  /// The `ConversationBlock`'s identifier: the same block keeps it as it grows.
  /// The bookmark beside a block (#903).
  public enum Mark: Hashable, Sendable {
    /// It can have one: shown while the pointer is on the block.
    case offered
    case set
  }

  public let id: String
  public var paragraphs: [ConversationParagraph]
  /// `nil` where there is none to set: bookmarks go with the overview.
  public var mark: Mark?
  /// The passages that have a bookmark (`ConversationParagraph.passage`), when `mark` is `set`.
  public var marked: Set<Int> = []
  /// Whether the command of a block of code written for the user can be run now (#548); `nil` where
  /// there is none, or an agent without a shell mode: no button.
  public var canRun: Bool?
  /// Whether its message can be asked about in the session's aside (#921).
  public var offersAside = false

  /// The lines over and under the page, for the messages it does not hold: not blocks of the
  /// conversation.
  public static let earlierID = "earlier"
  public static let laterID = "later"
  public var isPageLine: Bool { id == Self.earlierID || id == Self.laterID }

  public init(id: String, paragraphs: [ConversationParagraph]) {
    self.id = id
    self.paragraphs = paragraphs
  }

  /// Whether one of its blocks of code is a command to run.
  var holdsCommand: Bool { paragraphs.contains { $0.command != nil } }

  /// The paragraphs over its message: the day it opens (#913).
  public var headCount: Int { paragraphs.first?.kind == .day ? 1 : 0 }

  /// Its text as a view holds it: each paragraph followed by a line break.
  public var text: String {
    paragraphs.map { $0.text + "\n" }.joined()
  }
}

/// A line of the conversation as its view lays it out — wrapped at the view's width.
public struct ConversationParagraph: Hashable, Sendable {
  /// What it is, for a view that draws more than text (`ConversationPiece`).
  public enum Kind: Hashable, Sendable {
    /// Prose, apart from its neighbours.
    case prose
    /// A line among others of the same list: what a tool was asked, a note.
    case line
    /// An item of a list: its first span is its marker.
    case item
    case rule
    /// Who wrote the message, over its next `following` paragraphs.
    case author(following: Int)
    /// A file sent with a message.
    case attachment
    /// A title over what is indented under it, which a click may fold.
    case title(ConversationTitle)
    /// A row of a table, cell by cell: its text has a tab between them.
    case row([[ConversationSpan]], isHeader: Bool)
    /// What is under a message: an action on it, the time it was sent.
    case control
    /// The day the message under it opens, across the column (#913).
    case day
  }

  public var style: ConversationParagraphStyle
  public var spans: [ConversationSpan]
  public var kind: Kind
  /// On the first line of a block of code the agent wrote for the user to run: what its button
  /// types (`ShellCommandBlock`, #548).
  public var command: String?
  /// The file an attachment's line names: an image is shown with it (`ConversationPictures`).
  public var attachment: MessageAttachment?
  /// The passage of its message it is of, which a bookmark is set on (`ConversationPassages`).
  public var passage: Int?

  public init(
    style: ConversationParagraphStyle = ConversationParagraphStyle(), spans: [ConversationSpan],
    kind: Kind = .prose
  ) {
    self.style = style
    self.spans = spans
    self.kind = kind
  }

  /// Its text, without the line break that ends it. A span never holds one: a code block is a
  /// paragraph per line.
  public var text: String { spans.map(\.text).joined() }
}

/// What the title of a block says besides its words.
public struct ConversationTitle: Hashable, Sendable {
  /// The SF Symbol the Mac shows in front of it.
  public var symbolName: String?
  /// How the call ended, or that it runs; `nil` for a title that is not a call's.
  public var state: ToolCallState?
  /// `nil` when it does not fold.
  public var isExpanded: Bool?
  /// The signs written in its text for a view that has no icon: before it, after it.
  public var prefix: String
  public var suffix: String

  public init(
    symbolName: String? = nil, state: ToolCallState? = nil, isExpanded: Bool? = nil,
    prefix: String = "", suffix: String = ""
  ) {
    self.symbolName = symbolName
    self.state = state
    self.isExpanded = isExpanded
    self.prefix = prefix
    self.suffix = suffix
  }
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
  /// Part of a passage quoted.
  public var isQuoted: Bool
  /// Written from the right: under a bubble.
  public var isTrailing: Bool

  public init(
    indent: Int = 0, background: Background? = nil, spaceAbove: Double = 0, isQuoted: Bool = false,
    isTrailing: Bool = false
  ) {
    self.indent = indent
    self.background = background
    self.spaceAbove = spaceAbove
    self.isQuoted = isQuoted
    self.isTrailing = isTrailing
  }
}

/// A piece of a paragraph with one style.
public struct ConversationSpan: Hashable, Sendable {
  public var text: String
  public var style: ConversationSpanStyle
  /// What a click on it does: a link opens, a block's title folds or unfolds it.
  public var action: ConversationTextAction?
  /// Said under the pointer: the full date of a time.
  public var tooltip: String?

  public init(
    _ text: String, style: ConversationSpanStyle = ConversationSpanStyle(),
    action: ConversationTextAction? = nil, tooltip: String? = nil
  ) {
    self.text = text
    self.style = style
    self.action = action
    self.tooltip = tooltip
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
  /// An image a message came with (#913): a copy of it is opened, never the file.
  case view(MessageAttachment)
  /// A tool's block or a group of them, folded or unfolded (`ConversationModel.setExpanded`).
  case fold(ConversationFold)
  /// The earlier messages of the conversation, a page more.
  case showEarlier
  /// The messages after a page that stops before the end, a page more (#903).
  case showLater
  /// The bookmark of a passage of a block, by its identifier, set or taken away (#903, #913).
  case toggleBookmark(String, passage: Int = 0)
  /// An answer of the agent, by its entry's identifier: read aloud, or silenced (#511).
  case readAloud(String)
  /// A message, by its entry's identifier, asked about in the session's aside (#921): the passage
  /// selected in it, or the whole of it.
  case aside(String, excerpt: String? = nil)
  /// A command the agent wrote for the user (#548), run in the session as if typed.
  case runCommand(String)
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
