/// The companion's conversation following its end (#699): the scroll view's readings, the entries
/// it receives whole and the jumps asked, turned into the rule of `ConversationScrollState`, and
/// into the moments the view is to be brought back to its end.
///
/// SwiftUI's bottom anchor holds a view only when it sits right at the end: a view left a few
/// points above it, still taken for the end, is brought there from here.
public struct ConversationScrollFollower: Equatable, Sendable {
  public private(set) var state = ConversationScrollState()
  /// The last reading of the scroll view, read again once a jump has landed.
  public private(set) var lastReading: Reading?

  public init() {}

  /// Where the scroll view is.
  public struct Reading: Equatable, Sendable {
    /// How far the content is scrolled, from its top.
    public let offset: Double
    /// How much content lies below what is visible.
    public let distanceToBottom: Double

    public init(offset: Double, distanceToBottom: Double) {
      self.offset = offset
      self.distanceToBottom = distanceToBottom
    }

    /// From a scroll view's geometry, as SwiftUI gives it on iOS: the offset counted from the
    /// content's top, the visible height what the insets — the bars, the composer — leave. The
    /// content is at its end when its offset is its height less the top inset and that height;
    /// shorter than the view, it is always there.
    public init(contentHeight: Double, topInset: Double, visibleHeight: Double, offset: Double) {
      self.offset = offset
      distanceToBottom = max(0, contentHeight - topInset - visibleHeight - offset)
    }
  }

  /// The scroll view moved, or its content or its insets changed. Returns whether the view should
  /// be brought back to the end: it is followed, and the end went away from it without the reader
  /// scrolling — the last entry grew, the composer rose.
  public mutating func read(_ reading: Reading) -> Bool {
    defer { lastReading = reading }
    let movedDown = lastReading.map { $0.offset - reading.offset } ?? 0
    state.scrolled(distanceToBottom: reading.distanceToBottom, contentMovedDown: movedDown)
    guard let last = lastReading, state.isFollowing, reading.distanceToBottom > 0.5 else {
      return false
    }
    // What the reader's scroll does not account for: a scroll up adds to the distance what it
    // moved the content down.
    return reading.distanceToBottom - last.distanceToBottom - movedDown > 0.5
  }

  /// The conversation received anew, its entries by id. Returns whether the view should be
  /// brought to the end, for entries added there while it is followed.
  public mutating func entriesChanged<ID: Equatable>(previousLast: ID?, entries: [ID]) -> Bool {
    state.blocksAppended(Self.entriesAppended(after: previousLast, in: entries))
  }

  /// How many entries follow the previous copy's last one, in a conversation received whole.
  /// None when the previous copy was empty — the first one read is not news — nor when its last
  /// entry is gone: the conversation was reloaded, not added to. Entries loaded above leave its
  /// last one last, and count for nothing either.
  public static func entriesAppended<ID: Equatable>(after last: ID?, in entries: [ID]) -> Int {
    guard let last, let index = entries.lastIndex(of: last) else { return 0 }
    return entries.count - index - 1
  }

  /// The reader asked for the end, or sent a message: the view is to be brought there.
  public mutating func jumpedToBottom() {
    state.jumpedToBottom()
  }

  /// The view is sent up to an entry: what arrives meanwhile must not take it away.
  public mutating func jumpedAway() {
    state.jumpedAway()
  }

  /// A jump ended where the content let it: an entry in the last screen leaves the view at the
  /// end, which no reading says when the view did not move.
  public mutating func jumpLanded() {
    guard let lastReading else { return }
    state.scrolled(distanceToBottom: lastReading.distanceToBottom, contentMovedDown: 0)
  }
}
