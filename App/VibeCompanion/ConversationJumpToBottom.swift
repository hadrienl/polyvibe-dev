import CompanionCore
import SwiftUI

/// Back to the end of the conversation, centred over the composer while the reader is above (#699),
/// as on the Mac (#619).
///
/// An arrow alone while nothing arrived; the same button grows into « 3 new messages » once
/// something did, rather than a second one appearing elsewhere.
///
/// A view of its own so that only it reads what it shows: the messages are not drawn again each
/// time the reader leaves the end or comes back to it.
struct JumpToBottomButton: View {
  let following: ConversationFollowing
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var state: ConversationScrollState.JumpToBottom { following.jumpToBottom }

  var body: some View {
    ZStack {
      if state != .hidden {
        button
          .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state)
  }

  private var button: some View {
    Button {
      following.jumpToEnd()
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "arrow.down")
        if case .newMessages(let count) = state {
          newMessages(count).lineLimit(1).fixedSize()
        }
      }
      .font(.footnote.weight(.semibold))
      .padding(.horizontal, state == .arrow ? 0 : 14)
      // The arrow alone is a circle as tall as the pill with words, and as a finger needs.
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Capsule())
      .glassEffect(.regular.interactive(), in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
  }

  private var name: Text {
    if case .newMessages(let count) = state { return newMessages(count) }
    return Text(
      "Scroll to Bottom",
      comment:
        "Over the conversation, once the reader has scrolled up: goes back to its end (#699).")
  }
}

private func newMessages(_ count: Int) -> Text {
  Text(
    "\(count) new messages",
    comment: "Over the conversation, once the reader has scrolled up and messages arrived (#699).")
}

/// Where the end of the conversation is, as a jump to it aims: below the last entry's margin.
enum ConversationEnd: Hashable {
  case id
}

/// The following of the end of a conversation (#699), observed apart: the button reads what it
/// shows, the conversation only when to go to the end.
@MainActor @Observable
final class ConversationFollowing {
  /// What the button back to the end shows.
  private(set) var jumpToBottom = ConversationScrollState.JumpToBottom.hidden
  /// Bumped when the view should go to the end: a counter, so that twice in a row still moves.
  private(set) var endRequest = EndRequest(count: 0, animated: false)
  @ObservationIgnored private var follower = ConversationScrollFollower()
  /// The animated scroll to the end under way, by its request: the rows it reveals are measured as
  /// it goes, and the content grows under it. Brought to the end at once meanwhile, the view would
  /// leap there instead of scrolling; it is set right once the scroll has landed.
  @ObservationIgnored private var jumpInFlight: Int?
  @ObservationIgnored private var phase = ScrollPhase.idle
  private var scrollingToEnd: Bool { jumpInFlight != nil }

  struct EndRequest: Equatable {
    var count: Int
    /// Asked by the reader, rather than kept as the agent writes.
    var animated: Bool
  }

  /// Whether the end is followed, read without being observed.
  var isFollowing: Bool { follower.state.isFollowing }

  func read(_ geometry: ScrollGeometry) {
    let reading = ConversationScrollFollower.Reading(
      contentHeight: geometry.contentSize.height, topInset: geometry.contentInsets.top,
      visibleHeight: geometry.containerSize.height, offset: geometry.contentOffset.y)
    if follower.read(reading), !scrollingToEnd { requestEnd(animated: false) }
    publish()
  }

  func entriesChanged(previousLast: String?, entries: [String]) {
    if follower.entriesChanged(previousLast: previousLast, entries: entries), !scrollingToEnd {
      requestEnd(animated: false)
    }
    publish()
  }

  /// The button, or a message sent: what the reader wrote is not counted as news.
  func jumpToEnd() {
    follower.jumpedToBottom()
    requestEnd(animated: true)
    jumpInFlight = endRequest.count
    publish()
  }

  /// Where the scroll view's motion is: an animated scroll lands when it comes back to rest, and
  /// a finger on the view takes over from it.
  func scrollPhaseChanged(to newPhase: ScrollPhase) {
    phase = newPhase
    guard scrollingToEnd else { return }
    switch newPhase {
    case .idle: landed()
    case .tracking, .interacting: jumpInFlight = nil
    default: break
    }
  }

  /// The animation of a request completed: it lands there only if the view never moved — already
  /// at the end —, the phases saying so otherwise. An earlier request, overtaken, says nothing.
  func endAnimationCompleted(_ request: Int) {
    guard jumpInFlight == request, phase == .idle else { return }
    landed()
  }

  /// What the rows the scroll revealed added below is caught up at once, if the view is still
  /// followed.
  private func landed() {
    jumpInFlight = nil
    if follower.state.isFollowing, let reading = follower.lastReading,
      reading.distanceToBottom > 0.5
    {
      requestEnd(animated: false)
    }
  }

  func jumpedAway() {
    follower.jumpedAway()
    publish()
  }

  func jumpLanded() {
    follower.jumpLanded()
    publish()
  }

  private func requestEnd(animated: Bool) {
    endRequest = EndRequest(count: endRequest.count + 1, animated: animated)
  }

  /// Read on every frame of a scroll: only a change should reach the button.
  private func publish() {
    let state = follower.state.jumpToBottom
    if state != jumpToBottom { jumpToBottom = state }
  }
}

/// Where the first entry of the conversation was, and where the reader is (#936): what keeps them
/// in place when earlier entries come in above. Read only when they come, never observed.
@MainActor
final class ConversationTopKeeper {
  /// The coordinate space of the conversation's content.
  static let space = "conversation.content"

  var geometry: ScrollGeometry?
  /// The first entry and its frame in the content, as last laid out.
  var firstFrame: (id: String, frame: CGRect)?

  /// Within a screen of the top of the content.
  var isNearTop: Bool {
    guard let geometry else { return false }
    return geometry.contentOffset.y + geometry.contentInsets.top < geometry.containerSize.height
  }

  /// The anchor that puts the entry that was first back where it was on screen, `nil` when it
  /// was not measured.
  func anchor(of id: String) -> Double? {
    guard let firstFrame, firstFrame.id == id, let geometry else { return nil }
    return ConversationPrepend.anchor(
      rowTop: firstFrame.frame.minY, rowHeight: firstFrame.frame.height,
      visibleTop: geometry.contentOffset.y + geometry.contentInsets.top,
      visibleHeight: geometry.containerSize.height)
  }
}
