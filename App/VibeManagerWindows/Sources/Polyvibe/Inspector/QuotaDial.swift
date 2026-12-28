#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #else
    import UWP
    import WinUI
    import WindowsFoundation
  #endif

  extension AccountQuotasPane.Button {
    /// The needle's colour, after the words of its tooltip: the Mac's green, orange and red.
    fileprivate var role: DesktopPalette.Role {
      switch level {
      case .normal: .good
      case .near: .warning
      case .reached: .error
      case .unknown: .secondary
      }
    }
  }

  /// The Mac's `QuotaDial` (#599): a half circle, its needle from the left, nothing, to the right,
  /// everything.
  private struct DialShape {
    static let width = 18.0
    static let height = 14.0
    static let center = (x: width / 2, y: height * 0.78)
    static let radius = min(width / 2, height * 0.78) - 1.5

    /// The needle's end.
    static func tip(_ needle: Double) -> (x: Double, y: Double) {
      let angle = Double.pi * (1 + needle)
      return (center.x + cos(angle) * (radius - 1.5), center.y + sin(angle) * (radius - 1.5))
    }
  }

  #if os(Linux)
    @MainActor
    final class QuotaDial {
      private let area = Gtk.DrawingArea()
      private var shown: AccountQuotasPane.Button?
      var widget: WidgetPointer { area.widgetPointer }

      init() {
        gtk_widget_set_size_request(widget, gint(DialShape.width), gint(DialShape.height))
        gtk_widget_set_halign(widget, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(widget, GTK_ALIGN_CENTER)
        area.setDrawFunc { [weak self] cairo, _, _ in
          MainActor.assumeIsolated { self?.draw(on: cairo) }
        }
      }

      func show(_ button: AccountQuotasPane.Button) {
        shown = button
        gtk_widget_queue_draw(widget)
      }

      private func draw(on cairo: OpaquePointer) {
        guard let shown else { return }
        // The button's own text, whatever the theme.
        var ink = GdkRGBA()
        gtk_style_context_get_color(gtk_widget_get_style_context(widget), &ink)
        let isDark = ink.red + ink.green + ink.blue > 1.5
        let color = DesktopPalette.color(
          shown.role, isDark: isDark, increasedContrast: DesktopDisplay.shared.increasedContrast)
        let (center, tip) = (DialShape.center, DialShape.tip(shown.needle))
        cairo_set_source_rgba(
          cairo, Double(ink.red), Double(ink.green), Double(ink.blue), Double(ink.alpha) * 0.55)
        cairo_set_line_width(cairo, 1.6)
        cairo_arc(cairo, center.x, center.y, DialShape.radius, .pi, 2 * .pi)
        cairo_stroke(cairo)
        cairo_set_source_rgb(cairo, color.red, color.green, color.blue)
        cairo_set_line_width(cairo, 2)
        cairo_set_line_cap(cairo, CAIRO_LINE_CAP_ROUND)
        cairo_move_to(cairo, center.x, center.y)
        cairo_line_to(cairo, tip.x, tip.y)
        cairo_stroke(cairo)
        cairo_arc(cairo, center.x, center.y, 2, 0, 2 * .pi)
        cairo_fill(cairo)
      }
    }
  #else
    @MainActor
    final class QuotaDial {
      let element = WinUI.Canvas()
      private let arc = WinUI.Path()
      private let needle = WinUI.Path()
      private let hub = WinUI.Path()
      private var shown: AccountQuotasPane.Button?
      private var isDark = false

      init() {
        element.width = DialShape.width
        element.height = DialShape.height
        let center = DialShape.center
        let radius = DialShape.radius
        let half = ArcSegment()
        half.sweepDirection = .clockwise
        half.size = Size(width: Float(radius), height: Float(radius))
        half.point = Self.point(center.x + radius, center.y)
        arc.data = Self.geometry(from: Self.point(center.x - radius, center.y), half)
        arc.strokeThickness = 1.6
        arc.opacity = 0.55
        needle.strokeThickness = 2
        needle.strokeStartLineCap = .round
        needle.strokeEndLineCap = .round
        let circle = EllipseGeometry()
        circle.center = Self.point(center.x, center.y)
        circle.radiusX = 2
        circle.radiusY = 2
        hub.data = circle
        for part in [arc, needle, hub] { element.children.append(part) }
        WinUI.AutomationProperties.setAccessibilityView(element, .raw)
      }

      func show(_ button: AccountQuotasPane.Button) {
        shown = button
        let tip = DialShape.tip(button.needle)
        let line = LineSegment()
        line.point = Self.point(tip.x, tip.y)
        needle.data = Self.geometry(
          from: Self.point(DialShape.center.x, DialShape.center.y), line)
        paint(isDark: isDark)
      }

      /// In the window's scheme, told as it changes.
      func paint(isDark: Bool) {
        self.isDark = isDark
        arc.stroke = WinUI.SolidColorBrush(NativeLook.textColor(isDark: isDark))
        guard let shown else { return }
        let brush = WinUI.SolidColorBrush(NativePalette.color(shown.role, isDark: isDark))
        needle.stroke = brush
        hub.fill = brush
      }

      private static func point(_ x: Double, _ y: Double) -> Point {
        Point(x: Float(x), y: Float(y))
      }

      private static func geometry(from start: Point, _ segment: WinUI.PathSegment)
        -> PathGeometry
      {
        let figure = PathFigure()
        figure.startPoint = start
        figure.segments.append(segment)
        let geometry = PathGeometry()
        geometry.figures.append(figure)
        return geometry
      }
    }
  #endif
#endif
