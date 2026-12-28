import VibeApplication

/// A block of the conversation as a view with elements of its own draws it (#881): the user's
/// bubble, a tool's card holding what it did, a block of code, a table, and the prose between
/// them. Made from the paragraphs a single text view would write, so that both say the same.
public struct ConversationPiece: Hashable, Sendable {
  public indirect enum Content: Hashable, Sendable {
    /// Prose in one text, which a selection crosses.
    case text([ConversationParagraph])
    /// An item of a list: its marker is the first span.
    case item(ConversationParagraph)
    case code([ConversationParagraph])
    case table([ConversationParagraph])
    case quote([ConversationPiece])
    case rule
    /// A message on its band, with who wrote it.
    case message(author: ConversationParagraph, [ConversationPiece])
    case attachment(ConversationParagraph)
    /// A title and, unfolded, what is under it.
    case section(ConversationParagraph, ConversationTitle, [ConversationPiece])
    case control(ConversationParagraph)
    /// The day a message opens.
    case day(ConversationParagraph)
  }

  /// In levels, from what holds it.
  public var indent: Int
  public var content: Content

  public init(indent: Int, content: Content) {
    self.indent = indent
    self.content = content
  }

  /// The words of its first text, if it has one.
  public var firstWords: String? {
    switch content {
    case .text(let lines), .code(let lines): lines.map(\.text).joined(separator: "\n")
    // Its marker is drawn apart.
    case .item(let line): line.spans.dropFirst().map(\.text).joined()
    case .table(let rows): rows.first?.text
    case .quote(let pieces), .message(_, let pieces):
      pieces.lazy.compactMap(\.firstWords).first
    case .rule, .attachment, .section, .control, .day: nil
    }
  }

  /// The pieces of a block, without the empty paragraph that ends it.
  public static func pieces(of block: ConversationTextBlock) -> [ConversationPiece] {
    var paragraphs = block.paragraphs[...]
    if let last = paragraphs.last, last.spans.isEmpty, last.style.background == nil {
      paragraphs.removeLast()
    }
    return pieces(of: paragraphs, base: 0)
  }

  private static func pieces(of paragraphs: ArraySlice<ConversationParagraph>, base: Int)
    -> [ConversationPiece]
  {
    var pieces: [ConversationPiece] = []
    var rest = paragraphs
    /// The first paragraphs that hold `condition`, taken from the rest.
    func take(while condition: (ConversationParagraph) -> Bool) -> ArraySlice<ConversationParagraph>
    {
      let taken = rest.prefix(while: condition)
      rest = rest.dropFirst(taken.count)
      return taken
    }
    while let first = rest.first {
      let level = first.style.indent
      let content: Content
      if first.style.isQuoted {
        let quoted = take { $0.style.isQuoted }.map { paragraph in
          var paragraph = paragraph
          paragraph.style.isQuoted = false
          return paragraph
        }
        let inner = quoted.map(\.style.indent).min() ?? level
        pieces.append(
          ConversationPiece(
            // Written a level in, which its bar stands for here.
            indent: max(inner - base - 1, 0),
            content: .quote(Self.pieces(of: quoted[...], base: inner))))
        continue
      }
      switch first.kind {
      case .author(let following):
        rest = rest.dropFirst()
        let body = rest.prefix(following)
        rest = rest.dropFirst(body.count)
        content = .message(author: first, Self.pieces(of: body, base: level))
      case .title(let title):
        rest = rest.dropFirst()
        let body = take { $0.style.indent > level }
        content = .section(first, title, Self.pieces(of: body, base: level + 1))
      case .row:
        rest = rest.dropFirst()
        content = .table([first] + take(while: \.isBodyRow))
      case .item:
        rest = rest.dropFirst()
        content = .item(first)
      case .rule:
        rest = rest.dropFirst()
        content = .rule
      case .attachment:
        rest = rest.dropFirst()
        content = .attachment(first)
      case .control:
        rest = rest.dropFirst()
        content = .control(first)
      case .day:
        rest = rest.dropFirst()
        content = .day(first)
      case .prose, .line:
        if first.isCode {
          rest = rest.dropFirst()
          content = .code([first] + take { $0.continuesCode && $0.style.indent == level })
        } else {
          content = .text(
            Array(
              take {
                ($0.kind == .prose || $0.kind == .line) && !$0.isCode && !$0.style.isQuoted
                  && $0.style.indent == level
              }))
        }
      }
      pieces.append(ConversationPiece(indent: max(level - base, 0), content: content))
    }
    return pieces
  }
}

extension ConversationParagraph {
  public var isTitle: Bool { if case .title = kind { true } else { false } }

  /// A row under the header of its table.
  var isBodyRow: Bool {
    if case .row(_, isHeader: false) = kind { true } else { false }
  }

  /// A line of code, of a diff or of what a tool printed.
  public var isCode: Bool {
    guard kind == .prose else { return false }
    switch style.background {
    case .code, .added, .removed: return true
    default: return false
    }
  }

  /// A line of the same block of code as the one above it: a block that follows another is apart.
  var continuesCode: Bool { isCode && style.spaceAbove == 0 }

  /// The words of a title, without the signs a view with icons draws.
  public func words(of title: ConversationTitle) -> [ConversationSpan] {
    var spans = self.spans
    if let first = spans.first, !title.prefix.isEmpty, first.text.hasPrefix(title.prefix) {
      spans[0].text.removeFirst(title.prefix.count)
      if spans[0].text.isEmpty { spans.removeFirst() }
    }
    if let last = spans.last, !title.suffix.isEmpty, last.text == title.suffix {
      spans.removeLast()
    }
    return spans
  }
}

/// What is drawn behind the lines of a block by a view that holds the page as one text (#881): a
/// card behind a tool, a bubble behind a message, a ground behind code.
public struct ConversationBand: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case message, card(ToolCallState?), code
    /// Neighbouring lines of a diff, inside the ground of its code.
    case lines
    /// A bar in front of what is quoted.
    case quote
    /// A table's frame, the ground of its header, the line over each other row.
    case table, tableHeader, tableRow
  }

  public var kind: Kind
  /// The paragraphs over it, by index in the block.
  public var paragraphs: Range<Int>
  /// `nil` for a quote's bar and a table's lines.
  public var background: ConversationParagraphStyle.Background?
  public var indent: Int

  /// The bands of a block, each before those drawn over it.
  public static func bands(of block: ConversationTextBlock) -> [ConversationBand] {
    let paragraphs = block.paragraphs
    var bands: [ConversationBand] = []
    /// The end of the run of paragraphs from `start` that hold `condition`.
    func end(from start: Int, while condition: (ConversationParagraph) -> Bool) -> Int {
      paragraphs[start...].firstIndex { !condition($0) } ?? paragraphs.count
    }
    var codeEnd = 0
    var quoteEnd = 0
    for (index, paragraph) in paragraphs.enumerated() {
      let style = paragraph.style
      if style.isQuoted, index >= quoteEnd {
        quoteEnd = end(from: index) { $0.style.isQuoted }
        bands.append(
          ConversationBand(
            kind: .quote, paragraphs: index..<quoteEnd, background: nil,
            indent: max(style.indent - 1, 0)))
      }
      switch paragraph.kind {
      case .author(let following):
        bands.append(
          ConversationBand(
            kind: .message, paragraphs: index..<min(index + following + 1, paragraphs.count),
            background: style.background, indent: style.indent))
      case .title(let title) where style.background != nil:
        let last = end(from: index + 1) { $0.style.indent > style.indent }
        bands.append(
          ConversationBand(
            kind: .card(title.state), paragraphs: index..<last, background: style.background,
            indent: style.indent))
      case .row(_, let isHeader):
        func add(_ kind: Kind, to end: Int, _ ground: ConversationParagraphStyle.Background? = nil)
        {
          bands.append(
            ConversationBand(
              kind: kind, paragraphs: index..<end, background: ground, indent: style.indent))
        }
        if isHeader {
          add(.table, to: end(from: index + 1, while: \.isBodyRow))
          add(.tableHeader, to: index + 1, .surface)
        } else {
          add(.tableRow, to: index + 1)
        }
      default: break
      }
      guard paragraph.isCode else { continue }
      let startsCode = index >= codeEnd
      if startsCode {
        codeEnd = end(from: index + 1) { $0.continuesCode && $0.style.indent == style.indent }
        bands.append(
          ConversationBand(
            kind: .code, paragraphs: index..<codeEnd, background: .code, indent: style.indent))
      }
      if style.background != .code,
        startsCode || !paragraphs[index - 1].isCode
          || paragraphs[index - 1].style.background != style.background
      {
        let last = end(from: index) { $0.isCode && $0.style.background == style.background }
        bands.append(
          ConversationBand(
            kind: .lines, paragraphs: index..<min(last, codeEnd), background: style.background,
            indent: style.indent))
      }
    }
    return bands
  }
}
