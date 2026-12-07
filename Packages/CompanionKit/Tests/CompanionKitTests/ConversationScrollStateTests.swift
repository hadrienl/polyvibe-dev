import CompanionCore
import Testing

/// Moved from the Mac's conversation (#619) when the companion took the same button (#699).
@Suite("Following the end of the conversation")
struct ConversationScrollStateTests {
  @Test("Following stops when the reader scrolls up, and what arrives meanwhile is counted")
  func rules() {
    var state = ConversationScrollState()
    let followed = state.blocksAppended(2)
    #expect(followed)
    state.scrolled(distanceToBottom: 300, contentMovedDown: 300)
    let scrolled = state.blocksAppended(3)
    #expect(!scrolled)
    #expect(state.unseenCount == 3)
    state.scrolled(distanceToBottom: 0, contentMovedDown: -300)
    #expect(state.isFollowing && state.unseenCount == 0)
    state.scrolled(distanceToBottom: 300, contentMovedDown: 300)
    _ = state.blocksAppended(1)
    state.jumpedToBottom()
    #expect(state.isFollowing && state.unseenCount == 0)
    let nothing = state.blocksAppended(0)
    #expect(!nothing)
  }

  @Test("A block growing the end, before the view follows it, does not stop the following")
  func growthKeepsFollowing() {
    var state = ConversationScrollState()
    // The block is laid out below the visible part; the top of the content has not moved.
    state.scrolled(distanceToBottom: 400, contentMovedDown: 0)
    let followed = state.blocksAppended(1)
    #expect(followed)
    #expect(state.unseenCount == 0)
  }

  @Test("Coming back to the end, or near it, clears what was counted")
  func backAtTheEnd() {
    var state = ConversationScrollState()
    state.scrolled(distanceToBottom: 500, contentMovedDown: 500)
    _ = state.blocksAppended(32)
    #expect(state.unseenCount == 32)
    state.scrolled(distanceToBottom: 10, contentMovedDown: -490)
    #expect(state.isFollowing && state.unseenCount == 0)
  }

  @Test(
    "The button back to the end: nothing at the end, an arrow above, the count once some arrive")
  func jumpToBottomButton() {
    var state = ConversationScrollState()
    #expect(state.jumpToBottom == .hidden)
    _ = state.blocksAppended(2)
    #expect(state.jumpToBottom == .hidden)
    state.scrolled(distanceToBottom: 300, contentMovedDown: 300)
    #expect(state.jumpToBottom == .arrow)
    _ = state.blocksAppended(3)
    #expect(state.jumpToBottom == .newMessages(3))
    state.jumpedToBottom()
    #expect(state.jumpToBottom == .hidden)
    // Sent up to a block, by the overview or a reply: the arrow too.
    state.jumpedAway()
    #expect(state.jumpToBottom == .arrow)
    state.scrolled(distanceToBottom: 10, contentMovedDown: -290)
    #expect(state.jumpToBottom == .hidden)
  }

  @Test("Entries added after the end are counted; a first copy, a reload or older ones are not")
  func entriesAppended() {
    #expect(
      ConversationScrollState.entriesAppended(from: ["a", "b"], to: ["a", "b", "c", "d"]) == 2)
    // The last entry updated in place, as a tool ends: nothing new.
    #expect(ConversationScrollState.entriesAppended(from: ["a", "b"], to: ["a", "b"]) == 0)
    // The first copy of the conversation is not news.
    #expect(ConversationScrollState.entriesAppended(from: [String](), to: ["a", "b"]) == 0)
    // Older entries loaded above.
    #expect(ConversationScrollState.entriesAppended(from: ["b", "c"], to: ["a", "b", "c"]) == 0)
    // The oldest ones dropped from a window that slides, one added at the end.
    #expect(
      ConversationScrollState.entriesAppended(from: ["a", "b", "c"], to: ["b", "c", "d"]) == 1)
    // Reloaded: its last entry is gone.
    #expect(ConversationScrollState.entriesAppended(from: ["a", "b"], to: ["x", "y", "z"]) == 0)
  }
}
