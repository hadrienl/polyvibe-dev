import Foundation
import VibeApplication
import VibeMarkdown

/// A message's Markdown written as paragraphs and spans (#495), as the Mac's `MarkdownProse`
/// writes it for its text views: headings larger and bold, lists with their markers, quotes in
/// the secondary colour, code a line per paragraph on the code's background, coloured by its words
/// (`SyntaxHighlighter`), a diff by its lines; a table by its rows, whose
/// grid the views draw.
struct MarkdownText {
  /// Where the message starts, in levels: a sub-agent's answer, inside its block.
  var indent = 0
  /// Reasoning and quotes are written in the secondary colour.
  var isSecondary = false
  /// Between two blocks of a message, in points.
  static let blockSpacing = 8.0
  /// The band behind every line of it: the user's message has the bubble's.
  var background: ConversationParagraphStyle.Background?
  /// Whether its code may be a command for the user to run (#548): in the agent's own answers.
  var offersCommands = false

  func paragraphs(_ blocks: [MarkdownBlock]) -> [ConversationParagraph] {
    var paragraphs: [ConversationParagraph] = []
    for block in blocks {
      let first = paragraphs.count
      append(block, indent: indent, into: &paragraphs)
      // Apart from the block above it.
      guard first > 0, first < paragraphs.count else { continue }
      paragraphs[first].style.spaceAbove = max(
        paragraphs[first].style.spaceAbove, Self.blockSpacing)
    }
    return paragraphs
  }

  private var textColor: ConversationTextRole {
    isSecondary ? .secondary : (background == .bubble ? .bubbleText : .text)
  }

  private func style(indent: Int, spaceAbove: Double = 0) -> ConversationParagraphStyle {
    ConversationParagraphStyle(indent: indent, background: background, spaceAbove: spaceAbove)
  }

  private func append(
    _ block: MarkdownBlock, indent: Int, into paragraphs: inout [ConversationParagraph]
  ) {
    switch block {
    case .heading(let level, let runs):
      let scale = [1.5, 1.3, 1.15][safe: level - 1] ?? 1.05
      paragraphs.append(
        ConversationParagraph(
          style: style(indent: indent, spaceAbove: 12),
          spans: spans(runs, base: ConversationSpanStyle(isBold: true, scale: scale))))
    case .paragraph(let runs):
      paragraphs.append(
        ConversationParagraph(style: style(indent: indent), spans: spans(runs)))
    case .list(let ordered, let start, let items):
      for (index, item) in items.enumerated() {
        let marker: String
        switch item.checkbox {
        case .some(true): marker = "☑ "
        case .some(false): marker = "☐ "
        case .none: marker = ordered ? "\(start + index). " : "• "
        }
        var inner: [ConversationParagraph] = []
        for child in item.blocks { append(child, indent: indent + 1, into: &inner) }
        let markerSpan = ConversationSpan(marker, style: ConversationSpanStyle(color: textColor))
        if inner.isEmpty {
          paragraphs.append(
            ConversationParagraph(
              style: style(indent: indent), spans: [markerSpan], kind: .item))
          continue
        }
        // The marker goes in front of the item's first line, at the list's own indent.
        // Not in a block of code: its first line would leave it.
        if inner[0].kind == .prose, !inner[0].isCode {
          inner[0].spans.insert(markerSpan, at: 0)
          inner[0].style.indent = indent
          inner[0].style.spaceAbove = 0
          inner[0].kind = .item
        } else {
          inner.insert(
            ConversationParagraph(
              style: style(indent: indent), spans: [markerSpan], kind: .item), at: 0)
        }
        paragraphs += inner
      }
    case .quote(let blocks):
      var quoted = self
      quoted.isSecondary = true
      for child in blocks {
        let first = paragraphs.count
        quoted.append(child, indent: indent + 1, into: &paragraphs)
        for index in first..<paragraphs.count { paragraphs[index].style.isQuoted = true }
      }
    case .code(let language, let code):
      var lines = Self.code(code, language: language, indent: indent)
      if offersCommands { lines[0].command = ShellCommandBlock.prompt(in: code) }
      // Two blocks in a row, in a list or a quote too: the space tells where the second starts.
      if paragraphs.last?.isCode == true { lines[0].style.spaceAbove = Self.blockSpacing }
      paragraphs += lines
    case .table(let header, let rows):
      paragraphs += table(header: header, rows: rows, indent: indent)
    case .rule:
      paragraphs.append(
        ConversationParagraph(
          style: style(indent: indent),
          spans: [
            ConversationSpan(
              String(repeating: "─", count: 24), style: ConversationSpanStyle(color: .secondary))
          ], kind: .rule))
    }
  }

  /// The runs of a paragraph: their emphasis, their code, their links.
  func spans(_ runs: [InlineRun], base: ConversationSpanStyle = ConversationSpanStyle())
    -> [ConversationSpan]
  {
    runs.compactMap { run -> ConversationSpan? in
      guard !run.text.isEmpty else { return nil }
      var style = base
      style.color = textColor
      style.isBold = base.isBold || run.isBold
      style.isItalic = run.isItalic
      style.isStrikethrough = run.isStrikethrough
      if run.isCode {
        style.isMonospaced = true
        style.isCode = true
        style.color = isSecondary ? .secondary : .codeText
      }
      var action: ConversationTextAction?
      if let link = run.link {
        style.color = .accent
        style.isUnderlined = true
        action =
          link.isFileURL || link.scheme == nil
          ? ConversationTextAction.reveal(link.path) : ConversationTextAction.open(link)
      } else if run.commandPath != nil {
        // A local launcher is never run from the text (ADR 0025): shown as the path it is.
        style.isMonospaced = true
        style.color = .accent
      }
      // A soft or hard break inside a paragraph: a space, the view wraps the line itself.
      let text = run.text.replacingOccurrences(of: "\n", with: " ")
      return ConversationSpan(text, style: style, action: action)
    }
  }

  /// A block of code: a line per paragraph on the code's background, coloured by its words, or a
  /// diff by its lines.
  static func code(
    _ code: String, language: String?, indent: Int,
    background: ConversationParagraphStyle.Background = .code
  ) -> [ConversationParagraph] {
    let lowered = language?.lowercased()
    let isDiff = lowered == "diff" || lowered == "patch"
    var lines: [[ConversationSpan]] = [[]]
    var kinds: [SyntaxHighlighter.Kind] = [.plain]
    for segment in SyntaxHighlighter.segments(of: code, language: language) {
      let pieces = segment.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      for (index, piece) in pieces.enumerated() {
        if index > 0 {
          lines.append([])
          kinds.append(.plain)
        }
        if isDiff, !piece.isEmpty || index > 0 { kinds[kinds.count - 1] = segment.kind }
        guard !piece.isEmpty else { continue }
        lines[lines.count - 1].append(
          ConversationSpan(
            String(piece),
            style: ConversationSpanStyle(isMonospaced: true, color: role(of: segment.kind))))
      }
    }
    return zip(lines, kinds).map { spans, kind in
      var lineBackground = background
      if isDiff, kind == .added { lineBackground = .added }
      if isDiff, kind == .removed { lineBackground = .removed }
      return ConversationParagraph(
        style: ConversationParagraphStyle(indent: indent, background: lineBackground),
        spans: spans)
    }
  }

  static func role(of kind: SyntaxHighlighter.Kind) -> ConversationTextRole {
    switch kind {
    case .plain, .meta: return .codeText
    case .keyword: return .keyword
    case .string: return .string
    case .comment: return .comment
    case .number: return .number
    case .type: return .type
    case .function: return .function
    case .added: return .added
    case .removed: return .removed
    }
  }

  /// A table: a paragraph per row, its cells apart by a tab, which copies into a spreadsheet. The
  /// views draw its grid (`ConversationParagraph.Kind.row`).
  private func table(header: [[InlineRun]], rows: [[[InlineRun]]], indent: Int)
    -> [ConversationParagraph]
  {
    let columns = ([header] + rows).map(\.count).max() ?? 0
    guard columns > 0 else { return [] }
    return ([header] + rows).enumerated().map { index, row in
      let isHeader = index == 0
      let cells = (0..<columns).map { column in
        spans(row[safe: column] ?? [], base: ConversationSpanStyle(isBold: isHeader))
      }
      let tab = ConversationSpan("\t", style: ConversationSpanStyle(color: textColor))
      return ConversationParagraph(
        style: style(indent: indent), spans: Array(cells.joined(separator: [tab])),
        kind: .row(cells, isHeader: isHeader))
    }
  }
}

extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
