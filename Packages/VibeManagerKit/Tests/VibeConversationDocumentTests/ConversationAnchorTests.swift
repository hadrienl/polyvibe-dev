import Testing

@testable import VibeConversationDocument

/// The line at the top of the view, kept there while the page around it is written again (#495).
@Suite("The line at the top of the conversation")
struct ConversationAnchorTests {
  private func change(_ range: Range<Int>, blocks: Int, kind: ConversationTextChange.Kind)
    -> ConversationTextChange
  {
    ConversationTextChange(
      range: range,
      blocks: (0..<blocks).map { ConversationTextBlock(id: "\($0)", paragraphs: []) }, kind: kind)
  }

  @Test("A character of the page is in its block, at its offset there")
  func found() {
    #expect(ConversationAnchor(offset: 0, lengths: [3, 4]) == ConversationAnchor(block: 0, offset: 0))
    #expect(ConversationAnchor(offset: 5, lengths: [3, 4]) == ConversationAnchor(block: 1, offset: 2))
    #expect(ConversationAnchor(offset: 7, lengths: [3, 4]) == nil)
  }

  @Test("Blocks added above move it down by as many blocks, its line the same")
  func earlier() {
    let anchor = ConversationAnchor(block: 1, offset: 5)
    #expect(
      anchor.moved(by: change(0..<0, blocks: 3, kind: .start), lengths: [1, 1, 1, 9, 9])
        == ConversationAnchor(block: 4, offset: 5))
  }

  @Test("Its own block written again: the line read stays, or the block's start")
  func rewritten() {
    let anchor = ConversationAnchor(block: 1, offset: 5)
    // Unfolded, or written in the other theme: the same offset.
    #expect(
      anchor.moved(by: change(1..<2, blocks: 1, kind: .middle), lengths: [4, 20])
        == ConversationAnchor(block: 1, offset: 5))
    // Folded shorter than the line read: the block's start.
    #expect(
      anchor.moved(by: change(1..<2, blocks: 1, kind: .middle), lengths: [4, 3])
        == ConversationAnchor(block: 1, offset: 0))
    // Gone: the first block after those written.
    #expect(
      ConversationAnchor(block: 2, offset: 1).moved(
        by: change(1..<3, blocks: 1, kind: .middle), lengths: [4, 3, 6])
        == ConversationAnchor(block: 2, offset: 0))
  }

  @Test("A block folded above it: the same block, at its new index")
  func foldAbove() {
    #expect(
      ConversationAnchor(block: 3, offset: 2).moved(
        by: change(0..<2, blocks: 1, kind: .middle), lengths: [1, 5, 5])
        == ConversationAnchor(block: 2, offset: 2))
  }
}
