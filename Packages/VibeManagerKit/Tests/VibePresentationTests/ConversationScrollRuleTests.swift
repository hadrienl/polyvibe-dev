import Testing
import VibeDomain

@testable import VibePresentation

/// The rule of following the end (#699), as the model of each platform has it: CompanionCore's on
/// the Mac, its copy on Windows and Linux. The same expectations hold both.
@MainActor
@Suite("Following the end of a conversation, on every platform")
struct ConversationScrollRuleTests {
  @Test("Following stops as the reader goes up, counts what arrives, and resumes at the end")
  func rule() {
    var state = ConversationModel(sessionID: SessionID(), measureUnits: { _ in [] }).scroll
    #expect(state.isFollowing)
    #expect(state.jumpToBottom == .hidden)
    let followsNewBlocks = state.blocksAppended(2)
    #expect(followsNewBlocks)
    let followsNothing = state.blocksAppended(0)
    #expect(!followsNothing)

    // Content growing below does not stop it; the reader scrolling up does.
    state.scrolled(distanceToBottom: 300, contentMovedDown: 0)
    #expect(state.isFollowing)
    state.scrolled(distanceToBottom: 300, contentMovedDown: 40)
    #expect(!state.isFollowing)
    #expect(state.jumpToBottom == .arrow)
    let followsWhileReading = state.blocksAppended(3)
    #expect(!followsWhileReading)
    #expect(state.jumpToBottom == .newMessages(3))

    // Near the end is the end.
    state.scrolled(distanceToBottom: 24, contentMovedDown: 0)
    #expect(state.isFollowing)
    #expect(state.unseenCount == 0)

    state.jumpedAway()
    #expect(state.jumpToBottom == .arrow)
    state.jumpedToBottom()
    #expect(state.jumpToBottom == .hidden)
  }
}
