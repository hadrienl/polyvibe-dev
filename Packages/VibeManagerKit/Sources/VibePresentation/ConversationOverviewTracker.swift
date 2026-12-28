import Foundation
import Observation
import VibeApplication

/// Where the rows of the conversation are, as they are built (#567): what the overview places
/// its frame with, and what the bookmark commands start from.
///
/// The list builds only the rows on screen: each tells its frame in the messages while it is
/// built, and its height is kept once it is gone. SwiftUI's own position is not used for the
/// frame: it estimates the rows never built its own way, and the frame would not fall on the
/// blocks the overview draws.
@MainActor
@Observable
public final class ConversationOverviewTracker {
  /// The block at the top of what is read, below the toolbar, and how far into it.
  public struct Top: Hashable, Sendable {
    public var blockID: String
    public var offset: Double

    package init(blockID: String, offset: Double) {
      self.blockID = blockID
      self.offset = offset
    }
  }

  /// The height of each row built, by block, kept once it is gone.
  @ObservationIgnored public private(set) var measured: [String: Double] = [:]
  /// The rows built now, in the messages' coordinates.
  @ObservationIgnored package private(set) var frames: [String: CGRect] = [:]
  /// Bumped when heights measured changed, at most every `measureDelay`: the overview lays out
  /// again then, rather than for each row a scroll builds.
  public private(set) var measureRevision = 0
  @ObservationIgnored private var measurePending = false
  static let measureDelay = Duration.milliseconds(150)
  /// What each block looks like drawn small, read once for the conversation.
  @ObservationIgnored public let shapes = ConversationOverviewShapes()
  public private(set) var top: Top?
  /// The height of what is read, between the toolbar and the foot.
  public private(set) var readableHeight = 0.0
  @ObservationIgnored private var readableTop = 0.0

  public init() {}

  package func rowLaidOut(_ id: String, frame: CGRect) {
    frames[id] = frame
    if abs((measured[id] ?? -1) - frame.height) > 0.5 {
      measured[id] = frame.height
      scheduleMeasureRevision()
    }
    updateTop()
  }

  /// The rows a native view holds now, all of them, at once (#903): those it no longer has are
  /// gone, their heights kept.
  package func rowsLaidOut(_ rows: [(id: String, frame: CGRect)]) {
    frames = Dictionary(rows.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
    var isChanged = false
    for (id, frame) in frames where abs((measured[id] ?? -1) - frame.height) > 0.5 {
      measured[id] = frame.height
      isChanged = true
    }
    if isChanged { scheduleMeasureRevision() }
    updateTop()
  }

  private func scheduleMeasureRevision() {
    guard !measurePending else { return }
    measurePending = true
    Task { [weak self] in
      try? await Task.sleep(for: Self.measureDelay)
      guard let self else { return }
      self.measurePending = false
      self.measureRevision += 1
    }
  }

  package func rowGone(_ id: String) {
    frames[id] = nil
  }

  /// Where the part read now starts in the messages, and how tall it is.
  package func scrolled(readableTop: Double, readableHeight: Double) {
    self.readableTop = readableTop
    if abs(self.readableHeight - readableHeight) > 0.5 { self.readableHeight = readableHeight }
    updateTop()
  }

  /// Where a block starts in the messages: where its row is, if it is built; else as far from
  /// the row built nearest it as the overview lays them apart, within `reach` — rows the list has
  /// not built yet are given heights of its own, which nothing tells, so a block further away is
  /// left to it. A drag upwards, where the block is the one just above what is built, lands there
  /// rather than at the block's start and then back in it at the next move (#567).
  package func documentTop(of index: Int, in layout: ConversationOverviewLayout, reach: Double)
    -> Double?
  {
    guard layout.ids.indices.contains(index) else { return nil }
    if let frame = frames[layout.ids[index]] { return Double(frame.minY) }
    var nearest: (distance: Double, top: Double)?
    for (id, frame) in frames {
      guard let built = layout.index(of: id) else { continue }
      let distance = layout.tops[index] - layout.tops[built]
      if abs(distance) <= reach, nearest.map({ abs(distance) < abs($0.distance) }) ?? true {
        nearest = (distance, Double(frame.minY) + distance)
      }
    }
    return nearest?.top
  }

  /// Whether a block built now shows in what is read.
  package func isRead(_ id: String) -> Bool {
    guard let frame = frames[id] else { return false }
    return frame.maxY > readableTop && frame.minY < readableTop + readableHeight
  }

  /// A unit's first line, rather than any part of its possibly very long message.
  package func isRead(_ id: String, offset: Double) -> Bool {
    guard let frame = frames[id] else { return false }
    let y = Double(frame.minY) + offset
    return y >= readableTop - ConversationBookmarks.startTolerance
      && y < readableTop + readableHeight
  }

  /// Forgets the heights measured at another width or text size: estimated again until their
  /// rows are built anew. Those built now are measured as they are.
  package func forgetMeasures() {
    measured = frames.mapValues { Double($0.height) }
  }

  /// Where a block built now starts in the messages; `nil` for one that is not.
  package func top(of id: String) -> Double? { frames[id].map { Double($0.minY) } }

  private func updateTop() {
    // The last row starting above the top of what is read; the first one built when all start
    // below it.
    var best: (id: String, frame: CGRect)?
    var first: (id: String, frame: CGRect)?
    for (id, frame) in frames {
      if frame.minY <= readableTop + 0.5, best.map({ frame.minY > $0.frame.minY }) ?? true {
        best = (id, frame)
      }
      if first.map({ frame.minY < $0.frame.minY }) ?? true { first = (id, frame) }
    }
    let found = (best ?? first).map {
      Top(blockID: $0.id, offset: max(readableTop - $0.frame.minY, 0))
    }
    if found != top { top = found }
  }
}
