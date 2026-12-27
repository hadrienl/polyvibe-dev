import Foundation
import VibeApplication
import VibePresentation

/// The conversation drawn small, as the Mac's `ConversationOverview` draws it, in rectangles and
/// then in pixels (#903): SwiftCrossUI has no canvas, and thousands of shapes would each be an
/// element for WinUI. A picture is the same for both systems, and is made again only when the
/// conversation, its bookmarks or the theme change: never while it scrolls.
public struct OverviewDrawing: Sendable {
  public struct Rect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var color: ThemeColor
  }

  /// Moments drawn as one icon in the left margin, which the view draws with its own.
  public struct Icon: Equatable, Sendable {
    public var moment: ConversationMoment
    /// Where it is centred.
    public var y: Double
    /// How many it stands for.
    public var count: Int
  }

  public let width: Double
  public let height: Double
  /// In the order they are painted.
  public private(set) var rects: [Rect] = []
  public private(set) var icons: [Icon] = []

  @MainActor
  public init(
    layout: ConversationOverviewLayout, scale: ConversationOverviewLayout.Scale,
    moments: [ConversationMoments.Placed], theme: ConversationTheme, width: Double, height: Double
  ) {
    self.width = width
    self.height = height
    guard let metrics = layout.metrics else { return }
    drawBlocks(layout, metrics: metrics, scale: scale, theme: theme)
    let left = OverviewGeometry.tagMargin
    let accent = theme.accent.faded(0.6)
    for placed in moments
    where placed.moment.kind == .bookmark && placed.blockIndex < layout.count {
      let y = OverviewGeometry.iconY(
        top: OverviewGeometry.momentTop(placed, layout: layout), scale: scale)
      rects.append(
        Rect(x: left - 2, y: y - 0.75, width: width - left - 2, height: 1.5, color: accent))
    }
    for cluster in OverviewGeometry.clusters(of: moments, layout: layout, scale: scale)
    where cluster.y <= height + OverviewGeometry.iconSize {
      let shown = moments[ConversationMoments.iconIndex(in: moments, group: cluster.moments)]
      icons.append(Icon(moment: shown.moment, y: cluster.y, count: cluster.moments.count))
    }
  }

  mutating func paint(_ rect: Rect) { rects.append(rect) }

  private mutating func drawBlocks(
    _ layout: ConversationOverviewLayout, metrics: ConversationOverviewLayout.Metrics,
    scale: ConversationOverviewLayout.Scale, theme: ConversationTheme
  ) {
    let ink = theme.text.faded(0.4)
    let left = OverviewGeometry.tagMargin
    let width = max(self.width - left - 6, 1)
    var frames: [Rect] = []
    var bubbles: [Rect] = []
    var tools: [Rect] = []
    var text: [Rect] = []
    var quiet: [Rect] = []
    var failures: [Rect] = []
    var lastRow = [Int](repeating: .min, count: 5)
    for index in 0..<layout.count {
      let shape = layout.shapes[index]
      let top = scale.y(of: layout.tops[index])
      guard top <= height else { break }
      let height = max(scale.length(layout.heights[index], at: layout.tops[index]), 1)
      let kind = Self.index(of: shape.mark)
      let row = Int(top * 2)
      // Under a point, a block of the same kind already drawn there stands for it.
      guard height >= 2 || row != lastRow[kind] else { continue }
      lastRow[kind] = row
      var rect = Rect(x: left, y: top, width: width, height: height, color: theme.border)
      switch shape.mark {
      case .prompt:
        let longest = Double(shape.lineLengths.max() ?? 0)
        let fraction = min(longest / Double(metrics.charactersPerBubbleLine), 1)
        rect.width = max(width * 0.8 * fraction, width * 0.2)
        rect.x = left + width - rect.width
        rect.color = theme.bubble
        bubbles.append(rect)
        if height >= 4 {
          Self.addLines(
            shape, characters: metrics.charactersPerBubbleLine,
            in: rect.inset(2, min(2, height / 4)), color: ink, to: &text)
        }
      case .text:
        Self.addLines(
          shape, characters: metrics.charactersPerLine, in: rect, color: ink, to: &text)
      case .tool, .failure:
        if shape.mark == .failure { rect.color = theme.failure }
        if height >= 6 {
          frames.append(rect)
          var inside = rect.inset(1, 1)
          inside.color = theme.raised
          frames.append(inside)
        } else if shape.mark == .failure {
          failures.append(rect)
        } else {
          tools.append(rect)
        }
      case .quiet:
        rect.width = width * 0.3
        rect.height = min(height, 1.5)
        rect.color = theme.text.faded(0.2)
        quiet.append(rect)
      }
    }
    rects = frames + bubbles + tools + text + quiet + failures
  }

  private static func index(of mark: ConversationOverviewLayout.Mark) -> Int {
    switch mark {
    case .prompt: 0
    case .text: 1
    case .tool: 2
    case .failure: 3
    case .quiet: 4
    }
  }

  /// The lines of a text, one every point and a half at most, spread evenly over its block.
  private static func addLines(
    _ shape: ConversationOverviewLayout.Shape, characters: Int, in rect: Rect, color: ThemeColor,
    to lines: inout [Rect]
  ) {
    let total = shape.lineCount(width: characters)
    guard total > 0, rect.height > 0 else { return }
    let pitch = rect.height / Double(total)
    let stride = max(Int((1.5 / pitch).rounded(.up)), 1)
    let thickness = max(min(pitch * Double(stride) * 0.55, 2.5), 0.8)
    var visual = 0
    for length in shape.lineLengths {
      let count = max((length + characters - 1) / characters, 1)
      // The first of its lines drawn, then every `stride` lines.
      var line = (stride - visual % stride) % stride
      while line < count {
        let isLast = line == count - 1
        let fraction =
          isLast ? Double(length - (count - 1) * characters) / Double(characters) : 1
        lines.append(
          Rect(
            x: rect.x, y: rect.y + Double(visual + line) * pitch,
            width: rect.width * max(min(fraction, 1), 0.05), height: thickness, color: color))
        line += stride
      }
      visual += count
    }
  }

  // MARK: - Pixels

  /// Its size in pixels on a screen of this scale.
  public func pixelSize(scale: Double) -> (width: Int, height: Int) {
    (max(Int((width * scale).rounded()), 1), max(Int((height * scale).rounded()), 1))
  }

  /// The rectangles painted, a pixel after the other from the top left: premultiplied, blue in the
  /// lowest byte — cairo's ARGB32 and WinUI's BGRA8, on a little-endian machine. An edge between two
  /// pixels is shared between them.
  public func pixels(scale: Double) -> [UInt32] {
    let size = pixelSize(scale: scale)
    var pixels = [UInt32](repeating: 0, count: size.width * size.height)
    pixels.withUnsafeMutableBufferPointer { target in
      for rect in rects {
        Self.fill(
          target, size, x: rect.x * scale...(rect.x + max(rect.width, 0)) * scale,
          y: rect.y * scale...(rect.y + max(rect.height, 0)) * scale, color: rect.color)
      }
    }
    return pixels
  }

  private static func fill(
    _ pixels: UnsafeMutableBufferPointer<UInt32>, _ size: (width: Int, height: Int),
    x: ClosedRange<Double>, y: ClosedRange<Double>, color: ThemeColor
  ) {
    let x = x.clamped(to: 0...Double(size.width))
    let y = y.clamped(to: 0...Double(size.height))
    guard x.upperBound > x.lowerBound, y.upperBound > y.lowerBound else { return }
    let columns = Int(x.lowerBound)..<min(Int(x.upperBound.rounded(.up)), size.width)
    let rows = Int(y.lowerBound)..<min(Int(y.upperBound.rounded(.up)), size.height)
    func part(_ index: Int, of range: ClosedRange<Double>) -> Double {
      min(Double(index + 1), range.upperBound) - max(Double(index), range.lowerBound)
    }
    for row in rows {
      let covered = part(row, of: y)
      let whole = Source(color, covered: covered)
      for column in columns {
        let isEdge = column == columns.lowerBound || column == columns.upperBound - 1
        let source = isEdge ? Source(color, covered: covered * part(column, of: x)) : whole
        let index = row * size.width + column
        pixels[index] = source.over(pixels[index])
      }
    }
  }

  /// A colour ready to be laid over a pixel, in 255ths.
  private struct Source {
    var pixel: UInt32
    /// What is left of what is under it.
    var rest: UInt32

    init(_ color: ThemeColor, covered: Double) {
      let alpha = min(max(color.opacity * covered, 0), 1)
      func byte(_ value: Double) -> UInt32 {
        UInt32((min(max(value, 0), 1) * alpha * 255).rounded())
      }
      let opacity = byte(1)
      pixel = opacity << 24 | byte(color.red) << 16 | byte(color.green) << 8 | byte(color.blue)
      rest = 255 - opacity
    }

    func over(_ under: UInt32) -> UInt32 {
      if rest == 0 || under == 0 { return pixel }
      func channel(_ shift: UInt32) -> UInt32 {
        let sum = (pixel >> shift & 0xFF) + ((under >> shift & 0xFF) * rest + 127) / 255
        return min(sum, 255) << shift
      }
      return channel(24) | channel(16) | channel(8) | channel(0)
    }
  }
}

extension OverviewDrawing.Rect {
  fileprivate func inset(_ dx: Double, _ dy: Double) -> Self {
    var rect = self
    rect.x += dx
    rect.y += dy
    rect.width = max(width - 2 * dx, 0)
    rect.height = max(height - 2 * dy, 0)
    return rect
  }
}

extension ThemeColor {
  /// The same, less opaque.
  public func faded(_ opacity: Double) -> ThemeColor {
    ThemeColor(red: red, green: green, blue: blue, opacity: self.opacity * opacity)
  }
}
