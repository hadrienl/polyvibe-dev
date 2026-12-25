import CompanionCore
import Testing

@Suite("The companion following the end of its conversation (#699)")
struct ConversationScrollFollowerTests {
  private typealias Reading = ConversationScrollFollower.Reading

  /// As the simulator reads an iPhone's conversation: a navigation bar above, a composer below.
  private static func reading(content: Double, offset: Double) -> Reading {
    Reading(contentHeight: content, topInset: 62, visibleHeight: 670, offset: offset)
  }

  @Test("The distance to the end leaves the insets out, and is none for content shorter")
  func distance() {
    #expect(Self.reading(content: 2896, offset: 2164).distanceToBottom == 0)
    #expect(Self.reading(content: 2896, offset: 2000).distanceToBottom == 164)
    // Pulled past the end, as the view bounces: still there.
    #expect(Self.reading(content: 2896, offset: 2200).distanceToBottom == 0)
    // Shorter than the view, whether drawn at its top or at its bottom.
    #expect(Self.reading(content: 200, offset: -62).distanceToBottom == 0)
    #expect(Self.reading(content: 200, offset: -532).distanceToBottom == 0)
  }

  @Test("Followed, the end going away without a scroll brings the view back to it")
  func endGoesAway() {
    var follower = ConversationScrollFollower()
    let atFirst = follower.read(Self.reading(content: 2896, offset: 2164))
    // The anchor holds the view at the end as the content grows: nothing to do.
    let anchored = follower.read(Self.reading(content: 3040, offset: 2308))
    #expect(!atFirst && !anchored)
    // The last entry grew below a view the anchor did not hold.
    let grown = follower.read(Self.reading(content: 3100, offset: 2308))
    #expect(grown)
    #expect(follower.state.isFollowing)
    // The composer rose: less is visible, the content did not move.
    var risen = ConversationScrollFollower()
    _ = risen.read(Reading(contentHeight: 2896, topInset: 62, visibleHeight: 670, offset: 2164))
    let covered = risen.read(
      Reading(contentHeight: 2896, topInset: 62, visibleHeight: 400, offset: 2164))
    #expect(covered)
  }

  @Test("Scrolled up by the reader, the view is left where it is, and what arrives is counted")
  func readerAbove() {
    var follower = ConversationScrollFollower()
    _ = follower.read(Self.reading(content: 2896, offset: 2164))
    let scrolledUp = follower.read(Self.reading(content: 2896, offset: 1500))
    #expect(!scrolledUp)
    #expect(!follower.state.isFollowing)
    let grownBelow = follower.read(Self.reading(content: 3100, offset: 1500))
    let appendedAbove = follower.entriesChanged(previousLast: "b", entries: ["a", "b", "c"])
    #expect(!grownBelow && !appendedAbove)
    #expect(follower.state.jumpToBottom == .newMessages(1))
    follower.jumpedToBottom()
    #expect(follower.state.jumpToBottom == .hidden)
    let appendedFollowed = follower.entriesChanged(
      previousLast: "c", entries: ["a", "b", "c", "d"])
    #expect(appendedFollowed)
  }

  @Test("A jump that could not leave the last screen ends with the view at the end")
  func clampedJump() {
    var follower = ConversationScrollFollower()
    _ = follower.read(Self.reading(content: 2896, offset: 2164))
    // Sent to an entry already on screen: the view does not move, no reading comes.
    follower.jumpedAway()
    #expect(follower.state.jumpToBottom == .arrow)
    follower.jumpLanded()
    #expect(follower.state.jumpToBottom == .hidden)
    // Sent far up, it stays away.
    follower.jumpedAway()
    _ = follower.read(Self.reading(content: 2896, offset: 400))
    follower.jumpLanded()
    #expect(follower.state.jumpToBottom == .arrow)
  }

  @Test("Entries added after the end are counted; a first copy, a reload or older ones are not")
  func entriesAppended() {
    typealias Follower = ConversationScrollFollower
    #expect(Follower.entriesAppended(after: "b", in: ["a", "b", "c", "d"]) == 2)
    // The last entry updated in place, as a tool ends: nothing new.
    #expect(Follower.entriesAppended(after: "b", in: ["a", "b"]) == 0)
    // The first copy of the conversation is not news.
    #expect(Follower.entriesAppended(after: String?.none, in: ["a", "b"]) == 0)
    // Older entries loaded above.
    #expect(Follower.entriesAppended(after: "c", in: ["a", "b", "c"]) == 0)
    // The oldest ones dropped from a window that slides, one added at the end.
    #expect(Follower.entriesAppended(after: "c", in: ["b", "c", "d"]) == 1)
    // Reloaded: its last entry is gone.
    #expect(Follower.entriesAppended(after: "b", in: ["x", "y", "z"]) == 0)
  }
}
