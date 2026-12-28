import Foundation
import VibeApplication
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
