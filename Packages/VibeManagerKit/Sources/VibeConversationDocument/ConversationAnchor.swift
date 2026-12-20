/// A place in the page a text view shows: a block, and an offset in its characters (#495). The
/// line at the top of the view, kept there while blocks above it or around it are written again:
/// a text mark would fall to the start of a block written again, and every insertion there would
/// push it past them.
public struct ConversationAnchor: Equatable, Sendable {
  public var block: Int
  public var offset: Int

  public init(block: Int, offset: Int) {
    self.block = block
    self.offset = offset
  }

  /// The block holding the character at `offset` of a page whose blocks are `lengths` long, in
  /// the characters the view counts.
  public init?(offset: Int, lengths: [Int]) {
    var start = 0
    for (index, length) in lengths.enumerated() {
      if offset < start + length {
        self.init(block: index, offset: offset - start)
        return
      }
      start += length
    }
    return nil
  }

  /// Where it is once `change` is written, the page's blocks now `lengths` long. A block before
  /// or after those replaced keeps its place in its own text; in one written again, the offset
  /// stays if the block still has it — a fold that leaves the line read — or goes to its start.
  public func moved(by change: ConversationTextChange, lengths: [Int]) -> ConversationAnchor? {
    let range = change.range
    var moved = self
    if block >= range.upperBound {
      moved.block = block - range.count + change.blocks.count
    } else if block >= range.lowerBound {
      if block >= range.lowerBound + change.blocks.count {
        // Its block is gone: the first one after those written.
        moved = ConversationAnchor(block: range.lowerBound + change.blocks.count, offset: 0)
      } else if block < lengths.count, offset >= lengths[block] {
        moved.offset = 0
      }
    }
    guard moved.block < lengths.count else { return nil }
    return moved
  }
}
