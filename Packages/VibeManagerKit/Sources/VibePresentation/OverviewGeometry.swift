import Foundation
import VibeApplication

/// Where the overview's moments and its frame are, and what a point of it touches (#567, #572):
/// the same on the Mac, and on Windows and Linux (#903).
@MainActor
public enum OverviewGeometry {
  /// Left of the drawing, where the moments' icons are.
  nonisolated public static let tagMargin = 18.0
  /// The height of a moment's icon.
  nonisolated public static let iconSize = 11.0

  /// The moments drawn as one icon, among `moments`, and where their icon is: the first one's
  /// block, never above the overview's top.
  public static func clusters(
    of moments: [ConversationMoments.Placed], layout: ConversationOverviewLayout,
    scale: ConversationOverviewLayout.Scale
  ) -> [(moments: Range<Int>, y: Double)] {
    // In order: those of blocks the layout does not have yet are the last.
    let placed = moments.prefix { $0.blockIndex < layout.count }
    let tops = placed.map { momentTop($0, layout: layout) }
    return ConversationOverviewLayout.clusters(tops, scale: scale).map {
      ($0, iconY(top: tops[$0.lowerBound], scale: scale))
    }
  }

  /// The icon a moment was hovered in, as the overview is laid out now: the moments drawn with
  /// it, and where. `nil` once the moment is gone. Laid out again, it may be drawn with others.
  public static func cluster(
    starting moment: ConversationMoment, moments: [ConversationMoments.Placed],
    layout: ConversationOverviewLayout, scale: ConversationOverviewLayout.Scale
  ) -> (moments: Range<Int>, y: Double)? {
    clusters(of: moments, layout: layout, scale: scale).first { cluster in
      moments[cluster.moments].contains { $0.moment == moment }
    }
  }

  /// The moments under the pointer: an icon within a few points of it, or the line of a bookmark
  /// across the overview. `touched` is the moment a click brings up: the one the icon shows, or
  /// the bookmark whose line it is.
  public static func cluster(
    near point: CGPoint, moments: [ConversationMoments.Placed],
    layout: ConversationOverviewLayout, scale: ConversationOverviewLayout.Scale
  ) -> (moments: Range<Int>, y: Double, touched: Int)? {
    var nearest: (moments: Range<Int>, y: Double, touched: Int, distance: Double)?
    for cluster in clusters(of: moments, layout: layout, scale: scale) {
      let iconDistance = abs(cluster.y - point.y)
      // The whole square of the icon, its hollows included, not only its strokes.
      let onIcon = iconSquare(y: cluster.y).contains(point)
      // Each bookmark's line is drawn at its own block, the first of its cluster or not.
      func lineDistance(_ index: Int) -> Double {
        abs(iconY(top: momentTop(moments[index], layout: layout), scale: scale) - point.y)
      }
      let line = cluster.moments
        .filter { moments[$0].moment.kind == .bookmark }
        .map { (index: $0, distance: lineDistance($0)) }
        .min { $0.distance < $1.distance }
      let onLine = line.map { $0.distance <= 5 } ?? false
      let distance = onIcon ? iconDistance : line?.distance ?? iconDistance
      if onIcon || onLine, nearest.map({ distance < $0.distance }) ?? true {
        let icon = ConversationMoments.iconIndex(in: moments, group: cluster.moments)
        let touched = onIcon ? icon : line?.index ?? icon
        nearest = (cluster.moments, cluster.y, touched, distance)
      }
    }
    return nearest.map { ($0.moments, $0.y, $0.touched) }
  }

  /// The block a click at `point` brings up: that of the moment touched. Named by the model's
  /// blocks, which the moments are of: the layout may not have caught up with them yet.
  public static func blockID(
    clickedAt point: CGPoint, model: ConversationModel, layout: ConversationOverviewLayout,
    scale: ConversationOverviewLayout.Scale
  ) -> String? {
    guard
      let cluster = cluster(
        near: point, moments: model.shownMoments, layout: layout, scale: scale)
    else { return nil }
    let index = model.shownMoments[cluster.touched].blockIndex
    return model.blocks.indices.contains(index) ? model.blocks[index].id : nil
  }

  /// What answers the pointer for an icon centred at `y`: the margin's width, as tall.
  public static func iconSquare(y: Double) -> CGRect {
    CGRect(x: 0, y: y - tagMargin / 2, width: tagMargin, height: tagMargin)
  }

  public static func momentTop(
    _ placed: ConversationMoments.Placed, layout: ConversationOverviewLayout
  )
    -> Double
  {
    layout.tops[placed.blockIndex] + placed.unitOffset + placed.unitFraction
      * layout.heights[placed.blockIndex]
  }

  /// Where a moment's icon is centred, and a bookmark's line: at the top of its block.
  public static func iconY(top: Double, scale: ConversationOverviewLayout.Scale) -> Double {
    max(scale.y(of: top) + 1.5, iconSize / 2)
  }

  /// How far into what is read the frame is taken, in the conversation's points: where it was
  /// taken; anywhere else, its middle, so that what is read is centred on the click. Not in the
  /// overview's points: the frame is not as tall everywhere on a logarithmic scale, and the point
  /// taken would leave the pointer as it is dragged.
  public static func grab(
    at y: Double, thumb: (top: Double, height: Double)?, readableHeight: Double,
    scale: ConversationOverviewLayout.Scale
  ) -> Double {
    guard let thumb, y >= thumb.top, y <= thumb.top + thumb.height else {
      return readableHeight / 2
    }
    // A frame drawn taller than what is read, at its least height: never past its foot.
    let taken = scale.documentY(at: y) - scale.documentY(at: thumb.top)
    return min(max(taken, 0), readableHeight)
  }

  public static func thumb(
    tracker: ConversationOverviewTracker, layout: ConversationOverviewLayout,
    scale: ConversationOverviewLayout.Scale
  ) -> (top: Double, height: Double)? {
    guard let top = tracker.top, let index = layout.index(of: top.blockID) else { return nil }
    let y = layout.y(of: .init(index: index, offset: top.offset))
    return (scale.y(of: y), max(scale.length(tracker.readableHeight, at: y), 4))
  }
}
