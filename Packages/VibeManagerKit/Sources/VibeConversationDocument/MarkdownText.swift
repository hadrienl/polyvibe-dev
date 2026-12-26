import Foundation
import VibeMarkdown

/// A message's Markdown written as paragraphs and spans (#495), as the Mac's `MarkdownProse`
/// writes it for its text views: headings larger and bold, lists with their markers, quotes in
/// the secondary colour, code a line per paragraph on the code's background, coloured by its words
/// (`SyntaxHighlighter`), a diff by its lines; a table as aligned columns of monospaced text, which
/// one text view can hold — the Mac draws a grid.
struct MarkdownText {
  /// Where the message starts, in levels: a sub-agent's answer, inside its block.
  var indent = 0
  /// Reasoning and quotes are written in the secondary colour.
  var isSecondary = false
  /// Between two blocks of a message, in points.
  static let blockSpacing = 8.0
  /// The band behind every line of it: the user's message has the bubble's.
  var background: ConversationParagraphStyle.Background?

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
        if inner[0].kind == .prose {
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
        var inner: [ConversationParagraph] = []
        quoted.append(child, indent: indent + 1, into: &inner)
        for index in inner.indices { inner[index].style.isQuoted = true }
        paragraphs += inner
      }
    case .code(let language, let code):
      paragraphs += Self.code(code, language: language, indent: indent)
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

  /// A table as monospaced columns, each as wide as its widest cell, the header in bold under a
  /// rule.
  private func table(header: [[InlineRun]], rows: [[[InlineRun]]], indent: Int)
    -> [ConversationParagraph]
  {
    let cells = ([header] + rows).map { row in
      row.map { MarkdownDocument.plainText($0).replacingOccurrences(of: "\n", with: " ") }
    }
    let columns = cells.map(\.count).max() ?? 0
    guard columns > 0 else { return [] }
    let widths = (0..<columns).map { column in
      cells.map { $0[safe: column]?.count ?? 0 }.max() ?? 0
    }
    func line(_ row: [String]) -> String {
      (0..<columns).map { column in
        let cell = row[safe: column] ?? ""
        return cell + String(repeating: " ", count: widths[column] - cell.count)
      }
      .joined(separator: " │ ")
    }
    func row(_ row: [[InlineRun]], isHeader: Bool) -> ConversationParagraph.Kind {
      .row(
        (0..<columns).map { column in
          spans(row[safe: column] ?? [], base: ConversationSpanStyle(isBold: isHeader))
        }, isHeader: isHeader)
    }
    let rule = widths.map { String(repeating: "─", count: $0) }.joined(separator: "─┼─")
    var result = [
      ConversationParagraph(
        style: style(indent: indent),
        spans: [
          ConversationSpan(
            line(cells[0]),
            style: ConversationSpanStyle(isBold: true, isMonospaced: true, color: textColor))
        ], kind: row(header, isHeader: true)),
      ConversationParagraph(
        style: style(indent: indent),
        spans: [
          ConversationSpan(
            rule, style: ConversationSpanStyle(isMonospaced: true, color: .secondary))
        ], kind: .rule),
    ]
    for (index, texts) in cells.dropFirst().enumerated() {
      result.append(
        ConversationParagraph(
          style: style(indent: indent),
          spans: [
            ConversationSpan(
              line(texts), style: ConversationSpanStyle(isMonospaced: true, color: textColor))
          ], kind: row(rows[index], isHeader: false)))
    }
    return result
  }
}

extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
