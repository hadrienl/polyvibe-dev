import Foundation
import Observation
import VibeApplication

/// The icon of the margin the pointer is on, and where it is: what the preview over the messages
/// shows, and next to what. Gone as soon as the icon moves under the pointer — the messages
/// scrolled —, and not shown again until the pointer moves once they have stopped: the rows
/// passing under a still pointer would show and hide it at each frame.
@MainActor
@Observable
package final class ConversationMarginPreview {
  package enum Target: Hashable, Sendable {
    /// The icon of the block's moments.
    case moments
    /// Its bookmark, once set.
    case bookmark
    case paragraphBookmark(Int)
  }

  package struct Hover: Equatable {
    package var blockID: String
    package var target: Target
    /// The icon's box, in `ConversationView.viewportSpace`.
    package var anchor: CGRect

    package init(blockID: String, target: Target, anchor: CGRect) {
      self.blockID = blockID
      self.target = target
      self.anchor = anchor
    }
  }

  package private(set) var hover: Hover?
  @ObservationIgnored private var quietUntil: ContinuousClock.Instant?
  @ObservationIgnored package var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
  /// Where the block shown was last found: blocks are added after it, seldom before, and the
  /// preview drawn again at each one finds it there rather than through them all.
  @ObservationIgnored private var lastIndex: Int?
  /// How long after the last step of a scroll the pointer shows nothing.
  package static let quietAfterScroll = Duration.milliseconds(250)

  package init() {}

  /// The block of the icon the pointer is on, among `blocks`: where it was last, or else sought.
  package func hoveredBlock(in blocks: [ConversationBlock]) -> ConversationBlock? {
    guard let id = hover?.blockID else { return nil }
    if let lastIndex, blocks.indices.contains(lastIndex), blocks[lastIndex].id == id {
      return blocks[lastIndex]
    }
    lastIndex = blocks.firstIndex { $0.id == id }
    return lastIndex.map { blocks[$0] }
  }

  /// The pointer is on an icon, or the icon it is on moved: under a pointer that stayed, the
  /// messages scrolled.
  package func pointerOn(blockID: String, target: Target, anchor: CGRect) {
    if let hover, hover.blockID == blockID, hover.target == target, hover.anchor != anchor {
      scrolled()
      return
    }
    if let quietUntil, now() < quietUntil { return }
    let hover = Hover(blockID: blockID, target: target, anchor: anchor)
    if hover != self.hover { self.hover = hover }
  }

  /// The icon moved, the pointer not seen moving: the preview it shows, if any, is hidden as by a
  /// scroll; none is shown for it. Only the pointer itself shows one — a row whose hover was
  /// never told ended, its conversation put away, would bring one back for an icon nobody points
  /// at.
  package func iconMoved(blockID: String, target: Target, anchor: CGRect) {
    guard let hover, hover.blockID == blockID, hover.target == target, hover.anchor != anchor
    else { return }
    scrolled()
  }

  /// The pointer left an icon, or it has nothing to show any more: hidden if it was its preview.
  package func pointerLeft(blockID: String, target: Target) {
    guard hover?.blockID == blockID, hover?.target == target else { return }
    hover = nil
  }

  /// The messages moved under the pointer.
  package func scrolled() {
    contentMoved()
    if hover != nil { hover = nil }
  }

  /// The messages moved, perhaps not on screen — rows above measured again —: what is shown
  /// stays while its icon does not move, but no row brought under the pointer shows its own.
  package func contentMoved() {
    quietUntil = now() + Self.quietAfterScroll
  }

  /// The conversation put away: nothing shown when it comes back, the pointer elsewhere.
  package func hide() {
    if hover != nil { hover = nil }
  }
}
