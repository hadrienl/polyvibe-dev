#if !canImport(CompanionCore)
  /// CompanionCore's rule (#699), copied for Windows and Linux: that package is the Mac's and the
  /// iPhone's, and neither resolves it. Nothing of its own: a change there is made here too, and
  /// ConversationScrollRuleTests holds both to the same rule.
  public struct ConversationScrollState: Hashable, Sendable {
    public private(set) var isFollowing = true
    public private(set) var unseenCount = 0

    /// How far from the end still counts as being there.
    public static let bottomTolerance = 24.0

    public init() {}

    /// The view scrolled, or its content changed size.
    ///
    /// - Parameters:
    ///   - distanceToBottom: how much content lies below the visible part.
    ///   - contentMovedDown: how far the content's top moved down since the last reading — positive
    ///     only when the reader scrolled up, since what grows at the end leaves the top in place.
    public mutating func scrolled(distanceToBottom: Double, contentMovedDown: Double) {
      if distanceToBottom <= Self.bottomTolerance {
        isFollowing = true
        unseenCount = 0
      } else if contentMovedDown > 0.5 {
        isFollowing = false
      }
    }

    /// Blocks were added at the end. Returns whether the view should scroll to them.
    public mutating func blocksAppended(_ count: Int) -> Bool {
      guard count > 0 else { return false }
      if isFollowing { return true }
      unseenCount += count
      return false
    }

    /// The reader asked to go to the end.
    public mutating func jumpedToBottom() {
      isFollowing = true
      unseenCount = 0
    }

    /// The reader asked to see something above: the end is no longer followed.
    public mutating func jumpedAway() {
      isFollowing = false
    }

    /// What the button back to the end shows (#619).
    public enum JumpToBottom: Hashable, Sendable {
      /// The end is followed: nothing to go back to.
      case hidden
      /// The reader went up and nothing arrived since: an arrow alone, small over the text read.
      case arrow
      /// Messages arrived while the reader was above: the same button, with their count.
      case newMessages(Int)
    }

    public var jumpToBottom: JumpToBottom {
      if isFollowing { return .hidden }
      return unseenCount > 0 ? .newMessages(unseenCount) : .arrow
    }
  }
#endif
