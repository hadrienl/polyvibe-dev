import Foundation
import VibeApplication
import VibeMarkdown
import VibePresentation

/// The passages of a message a bookmark is set on (#913), as the Mac's `MarkdownUnits` cuts them:
/// a paragraph, an item of a list, a line of code, a whole table. Read from the paragraphs written,
/// which both systems show.
public enum ConversationPassages {
  /// Numbers the passages of a message: each paragraph says which one it is of.
  static func number(_ paragraphs: inout [ConversationParagraph]) {
    var next = 0
    for index in paragraphs.indices {
      switch paragraphs[index].kind {
      case .row(_, isHeader: false) where index > 0 && paragraphs[index - 1].passage != nil:
        paragraphs[index].passage = paragraphs[index - 1].passage
        continue
      case .item where paragraphs[index].spans.count < 2:
        // A marker alone, over the code of its item.
        continue
      case .prose, .line, .item, .row:
        // An empty line of code is one of its lines.
        guard !paragraphs[index].spans.isEmpty || paragraphs[index].isCode else { continue }
      case .author, .title, .attachment, .rule, .control, .day:
        continue
      }
      paragraphs[index].passage = next
      next += 1
    }
  }

  /// Numbers the passages of a message the user typed. The Mac shows it as it was typed and cuts it at
  /// its blank lines alone; written here as Markdown, each paragraph is of the part it comes from.
  ///
  /// - Parameter render: the paragraphs a part of the message is written in.
  static func number(
    _ paragraphs: inout [ConversationParagraph], typed source: String,
    render: (String) -> [ConversationParagraph]
  ) {
    var parts: [String] = []
    /// The blank lines over each part.
    var gaps: [Int] = []
    var blanks = 0
    for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      if line.allSatisfy(\.isWhitespace) {
        blanks += 1
      } else if blanks > 0 || parts.isEmpty {
        parts.append(String(line))
        gaps.append(blanks)
        blanks = 0
      } else {
        parts[parts.count - 1] += "\n" + line
      }
    }
    // Code with a blank line in it is several parts, and one piece of Markdown.
    var pieces: [(first: Int, last: Int, text: String)] = []
    var fence: Substring?
    for (index, part) in parts.enumerated() {
      if fence != nil, let last = pieces.indices.last {
        pieces[last].last = index
        pieces[last].text += String(repeating: "\n", count: gaps[index] + 1) + part
      } else {
        pieces.append((index, index, part))
      }
      for line in part.split(separator: "\n") {
        fence = Self.fence(after: line, in: fence)
      }
    }
    var numbers: [Int] = []
    if pieces.count == 1, parts.count == 1 {
      numbers = Array(repeating: 0, count: paragraphs.count)
    } else {
      for piece in pieces {
        var part = piece.first
        var isApart = false
        for paragraph in render(piece.text) {
          // Several blank lines of code cut once, as anywhere.
          if paragraph.isCode, paragraph.text.allSatisfy(\.isWhitespace) {
            isApart = true
          } else if isApart {
            part = min(part + 1, piece.last)
            isApart = false
          }
          numbers.append(part)
        }
      }
    }
    for index in paragraphs.indices where paragraphs[index].kind != .rule {
      // Read otherwise in parts than whole: in the order of the parts, at least.
      paragraphs[index].passage =
        numbers.count == paragraphs.count ? numbers[index] : min(index, max(parts.count - 1, 0))
    }
  }

  /// The fence of the code open after a line: closed by one as long, of the same sign, alone.
  private static func fence(after line: Substring, in open: Substring?) -> Substring? {
    var words = line.drop(while: \.isWhitespace)
    // Code may open an item of a list, on the line of its marker.
    if open == nil, let marker = words.prefixMatch(of: /(?:[-*+]|[0-9]{1,9}[.)])\s+/) {
      words = words[marker.range.upperBound...]
    }
    guard let sign = words.first, sign == "`" || sign == "~" else { return open }
    let signs = words.prefix { $0 == sign }
    let rest = words.dropFirst(signs.count)
    if let open {
      let closes =
        open.first == sign && signs.count >= open.count && rest.allSatisfy(\.isWhitespace)
      return closes ? nil : open
    }
    // Code within a line opens nothing.
    return signs.count >= 3 && (sign == "~" || !rest.contains("`")) ? signs : nil
  }

  /// The passages of a block unfolded, for the model: where each is in the message, and its words.
  @MainActor
  package static func units(in block: ConversationBlock) -> [MarkdownUnit] {
    guard block.bookmarkMarkdown != nil else { return [] }
    let builder = ConversationTextBuilder(
      isExpanded: { _ in true }, isToggled: { _, _ in true }, isSubagentExpanded: { _ in true },
      markdown: { MarkdownCache.shared.blocks(for: $0) })
    var units: [MarkdownUnit] = []
    var start = 0
    for paragraph in builder.block(block).paragraphs {
      guard let passage = paragraph.passage else { continue }
      let words = paragraph.text
      // A line across the page is a passage of a message typed, and has no words here.
      while units.count < passage {
        units.append(
          MarkdownUnit(
            index: units.count, segment: 0, range: NSRange(location: start, length: 0), text: ""))
        start += 1
      }
      if passage < units.count {
        units[passage].text += "\n" + words
        units[passage].range.length += (words as NSString).length + 1
      } else {
        let length = (words as NSString).length
        units.append(
          MarkdownUnit(
            index: passage, segment: 0, range: NSRange(location: start, length: length),
            text: words))
      }
      start += (words as NSString).length + 1
    }
    return units
  }
}

extension ConversationTextBlock {
  /// The paragraph a passage starts at: the message's first when it is folded, or has no such
  /// passage any more.
  public func paragraph(ofPassage passage: Int) -> Int {
    paragraphs.firstIndex { $0.passage == passage } ?? min(headCount, paragraphs.count - 1)
  }

  /// The passage a paragraph is of, or the one over it: 0 above the first.
  public func passage(atParagraph index: Int) -> Int {
    paragraphs.prefix(index + 1).last { $0.passage != nil }?.passage ?? 0
  }

  /// Where the bookmarks are: the paragraphs, each with the passage it marks. Those of a message
  /// folded are one, on its title.
  public var bookmarks: [(paragraph: Int, passage: Int)] {
    var places: [(paragraph: Int, passage: Int)] = []
    for passage in marked.sorted() {
      let paragraph = paragraph(ofPassage: passage)
      guard !places.contains(where: { $0.paragraph == paragraph }) else { continue }
      places.append((paragraph, passage))
    }
    return places
  }

  /// The bookmark beside a passage: the one a click there takes away.
  public func bookmark(beside passage: Int) -> Int? {
    if marked.contains(passage) { return passage }
    let paragraph = paragraph(ofPassage: passage)
    return bookmarks.first { $0.paragraph == paragraph }?.passage
  }
}
