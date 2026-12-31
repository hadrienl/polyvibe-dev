#if os(Linux) || os(Windows)
  #if os(Windows)
    import UWP
    import VibeDesktopComposition
    import WinUI
    import WindowsFoundation
  #endif

  /// The Mac's `bubble.left.and.text.bubble.right` (#921): a bubble behind another that holds a text,
  /// in outline, then filled while there is an aside. Neither Segoe Fluent Icons nor Adwaita has it.
  /// Closed contours on a side of 16 points, even-odd, in the words of an SVG path: `M`, `L`, `H`,
  /// `V`, `A` and `Z` alone, each apart, for Windows to read them too.
  enum AsideIcon {
    static let side = 16.0

    private static let front =
      "M 7.5 5.5 H 13.5 A 2 2 0 0 1 15.5 7.5 V 11 A 2 2 0 0 1 13.5 13 V 15.5 L 11 13 H 7.5 "
      + "A 2 2 0 0 1 5.5 11 V 7.5 A 2 2 0 0 1 7.5 5.5 Z"
    private static let text = "M 8.3 8 H 12.7 V 9 H 8.3 Z M 8.3 9.7 H 11.2 V 10.7 H 8.3 Z"

    static let outline =
      "M 2.5 0.5 H 9 A 2 2 0 0 1 11 2.5 V 4.5 H 9.5 V 2 H 2 V 6.5 H 4.5 V 8 H 4 L 2 10 V 7.95 "
      + "A 2 2 0 0 1 0.5 6 V 2.5 A 2 2 0 0 1 2.5 0.5 Z \(front) M 7 7 H 14 V 11.5 H 7 Z \(text)"

    static let filled =
      "M 2.5 0.5 H 9 A 2 2 0 0 1 11 2.5 V 4.5 H 6.5 A 2 2 0 0 0 4.5 6.5 V 8 H 4 L 2 10 V 7.95 "
      + "A 2 2 0 0 1 0.5 6 V 2.5 A 2 2 0 0 1 2.5 0.5 Z \(front) \(text)"
  }

  #if os(Windows)
    /// The icon in the title bar, and its red dot.
    @MainActor
    final class AsidePicture {
      let element = WinUI.Canvas()
      private let bubbles = WinUI.Path()
      private let dot = WinUI.Path()
      private var isFilled: Bool?

      init() {
        element.width = AsideIcon.side
        element.height = AsideIcon.side
        // Over the icon's corner, as on the Mac: a canvas cuts nothing.
        let circle = WinUI.EllipseGeometry()
        circle.center = Point(x: Float(AsideIcon.side - 1), y: 1)
        circle.radiusX = 3
        circle.radiusY = 3
        dot.data = circle
        for part in [bubbles, dot] { element.children.append(part) }
        WinUI.AutomationProperties.setAccessibilityView(element, .raw)
      }

      func show(isFilled: Bool, isMarked: Bool) {
        if self.isFilled != isFilled {
          self.isFilled = isFilled
          bubbles.data = Self.geometry(isFilled ? AsideIcon.filled : AsideIcon.outline)
        }
        dot.visibility = isMarked ? .visible : .collapsed
      }

      /// In the window's scheme, told as it changes.
      func paint(isDark: Bool) {
        bubbles.fill = WinUI.SolidColorBrush(NativeLook.textColor(isDark: isDark))
        dot.fill = WinUI.SolidColorBrush(NativePalette.color(.error, isDark: isDark))
      }

      /// The path's contours, one figure each.
      private static func geometry(_ path: String) -> WinUI.PathGeometry {
        let geometry = WinUI.PathGeometry()
        var words = path.split(separator: " ").makeIterator()
        func number() -> Double { words.next().flatMap { Double($0) } ?? 0 }
        var (x, y) = (0.0, 0.0)
        func point() -> Point { Point(x: Float(x), y: Float(y)) }
        var figure = WinUI.PathFigure()
        func line() {
          let segment = WinUI.LineSegment()
          segment.point = point()
          figure.segments.append(segment)
        }
        while let word = words.next() {
          switch word {
          case "M":
            (x, y) = (number(), number())
            figure = WinUI.PathFigure()
            figure.startPoint = point()
          case "L":
            (x, y) = (number(), number())
            line()
          case "H":
            x = number()
            line()
          case "V":
            y = number()
            line()
          case "A":
            let size = Size(width: Float(number()), height: Float(number()))
            // Not turned, and the short way round.
            _ = (number(), number())
            let isClockwise = number() == 1
            (x, y) = (number(), number())
            let arc = WinUI.ArcSegment()
            arc.size = size
            arc.sweepDirection = isClockwise ? .clockwise : .counterclockwise
            arc.point = point()
            figure.segments.append(arc)
          default:
            figure.isClosed = true
            geometry.figures.append(figure)
          }
        }
        return geometry
      }
    }
  #endif
#endif
