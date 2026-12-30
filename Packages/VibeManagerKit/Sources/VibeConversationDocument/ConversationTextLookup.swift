/// Finds the span under a position of a native text view (#495), from the blocks it shows.
///
/// The views count positions their own way — GTK in Unicode scalars, WinUI in UTF-16 code units —
/// and write each paragraph followed by one line break: `count` says how long a text is for them.
public enum ConversationTextLookup {
  /// The length of a block in the view: its spans, and a line break after each paragraph.
  public static func length(of block: ConversationTextBlock, count: (String) -> Int) -> Int {
    block.paragraphs.reduce(0) { total, paragraph in
      total + paragraph.spans.reduce(0) { $0 + count($1.text) } + 1
    }
  }

  /// What is copied of the characters `range`: the messages alone, without the days over them nor
  /// what is under them, as on the Mac (#458). `nil` when nothing is left out.
  public static func copied(
    _ range: Range<Int>, in blocks: [ConversationTextBlock], lengths: [Int], count: (String) -> Int
  ) -> [Range<Int>]? {
    var kept: [Range<Int>] = []
    var from = range.lowerBound
    var isWhole = true
    var start = 0
    for (block, length) in zip(blocks, lengths) {
      defer { start += length }
      guard start < range.upperBound, start + length > range.lowerBound else { continue }
      var position = start
      for paragraph in block.paragraphs {
        let end = position + paragraph.spans.reduce(0) { $0 + count($1.text) } + 1
        defer { position = end }
        guard paragraph.kind == .day || paragraph.kind == .control,
          position < range.upperBound, end > range.lowerBound
        else { continue }
        isWhole = false
        if position > from { kept.append(from..<position) }
        from = min(end, range.upperBound)
      }
    }
    guard !isWhole else { return nil }
    if from < range.upperBound { kept.append(from..<range.upperBound) }
    return kept
  }

  /// The action of the title whose line holds `offset`: a whole title folds its block, its icons
  /// and what is beside its words included.
  public static func titleAction(
    at offset: Int, in blocks: [ConversationTextBlock], lengths: [Int], count: (String) -> Int
  ) -> ConversationTextAction? {
    guard offset >= 0 else { return nil }
    var start = 0
    for (block, length) in zip(blocks, lengths) {
      defer { start += length }
      guard offset < start + length else { continue }
      var position = start
      for paragraph in block.paragraphs {
        position += paragraph.spans.reduce(0) { $0 + count($1.text) } + 1
        guard offset < position else { continue }
        guard case .title = paragraph.kind else { return nil }
        return paragraph.spans.lazy.compactMap(\.action).first
      }
    }
    return nil
  }

  /// What the span at `offset` says under the pointer.
  public static func tooltip(
    at offset: Int, in blocks: [ConversationTextBlock], lengths: [Int], count: (String) -> Int
  ) -> String? {
    span(at: offset, in: blocks, lengths: lengths, count: count)?.tooltip
  }

  /// The action of the span at `offset`, given each block's length as `length(of:count:)` gives
  /// it; `nil` on a line break, on text without one, or past the end.
  public static func action(
    at offset: Int, in blocks: [ConversationTextBlock], lengths: [Int], count: (String) -> Int
  ) -> ConversationTextAction? {
    span(at: offset, in: blocks, lengths: lengths, count: count)?.action
  }

  private static func span(
    at offset: Int, in blocks: [ConversationTextBlock], lengths: [Int], count: (String) -> Int
  ) -> ConversationSpan? {
    guard offset >= 0 else { return nil }
    var start = 0
    for (block, length) in zip(blocks, lengths) {
      defer { start += length }
      guard offset < start + length else { continue }
      var position = start
      for paragraph in block.paragraphs {
        for span in paragraph.spans {
          let spanLength = count(span.text)
          if offset < position + spanLength { return span }
          position += spanLength
        }
        // The line break that ends the paragraph.
        if offset == position { return nil }
        position += 1
      }
      return nil
    }
    return nil
  }
}
