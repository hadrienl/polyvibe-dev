/// A message cut into prose — headings, paragraphs, lists and quotes that follow one another, which
/// one text view draws and selects from one paragraph to the next — and the blocks that need a view
/// of their own: code, tables, rules, a paragraph with a command link (#189).
///
/// Shared by the Mac's text views (`MarkdownProse`) and those of Windows and Linux (#495).
public enum MarkdownSegments {
  public enum Segment: Hashable, Sendable {
    case prose([MarkdownBlock])
    case block(MarkdownBlock)
  }

  public static func isProse(_ block: MarkdownBlock) -> Bool {
    switch block {
    case .heading(_, let runs), .paragraph(let runs):
      return !runs.contains { $0.commandPath != nil }
    case .list(_, _, let items): return items.allSatisfy { $0.blocks.allSatisfy(isProse) }
    case .quote(let blocks): return blocks.allSatisfy(isProse)
    case .code, .table, .rule: return false
    }
  }

  public static func segments(_ blocks: [MarkdownBlock]) -> [Segment] {
    var result: [Segment] = []
    var prose: [MarkdownBlock] = []
    for block in blocks {
      if isProse(block) {
        prose.append(block)
      } else {
        if !prose.isEmpty { result.append(.prose(prose)) }
        prose = []
        result.append(.block(block))
      }
    }
    if !prose.isEmpty { result.append(.prose(prose)) }
    return result
  }
}
