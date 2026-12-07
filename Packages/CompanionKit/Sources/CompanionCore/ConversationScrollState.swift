/// Whether the view follows the end of the conversation, and how much arrived while it did not.
///
/// Pure, so that the rule is tested without a scroll view: following stops as soon as the reader
/// scrolls up, resumes when they come back down, and what arrived meanwhile is counted.
///
/// Read from the scroll geometry rather than from a marker at the end appearing and disappearing:
/// a block arriving pushed such a marker out before the view followed it, which stopped the
/// following while the reader sat at the end, and counted as unseen what they had in front of them.
///
/// Shared by the Mac's conversation (#619) and the companion's (#699), which draw the same button.
public struct ConversationScrollState: Hashable, Sendable {
  public private(set) var isFollowing = true
  public private(set) var unseenCount = 0

  /// How far from the end still counts as being there.
  static let bottomTolerance = 24.0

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

  /// How many entries a new copy of the conversation adds after the end of the previous one, for
  /// a view that receives it whole (#699). None when the previous copy was empty — the first one
  /// read is not news — nor when its last entry is gone: the conversation was reloaded, not added
  /// to. Entries loaded above leave its last one last, and count for nothing either.
  public static func entriesAppended<ID: Equatable>(from old: [ID], to new: [ID]) -> Int {
    guard let last = old.last, let index = new.lastIndex(of: last) else { return 0 }
    return new.count - index - 1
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
