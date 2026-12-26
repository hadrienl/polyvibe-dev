#if os(Linux)
  import CGtk
  import Gtk
  import GtkBackend
  import SwiftCrossUI

  /// The sidebar's edge, dragged to resize it (#881).
  struct SidebarGrip: GtkWidgetRepresentable {
    static let width = 6.0

    @MainActor
    final class Coordinator {
      var began: (width: Double, x: Double, y: Double, rootX: Double)?
    }

    let column: SidebarColumn

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
      let grip: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      gtk_widget_set_cursor_from_name(grip, "col-resize")
      NativeLook.add("polyvibe-grip", to: grip)
      let coordinator = context.coordinator
      let column = column
      let drag: OpaquePointer = gtk_gesture_drag_new()
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-begin") { [coordinator] x, y in
        guard let rootX = Self.rootX(of: grip, x: x, y: y) else { return }
        coordinator.began = (column.width, x, y, rootX)
      }
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-update") { [coordinator] x, y in
        // Measured in the window: the grip itself moves with the pointer.
        guard let began = coordinator.began,
          let rootX = Self.rootX(of: grip, x: began.x + x, y: began.y + y)
        else { return }
        column.resize(to: began.width + rootX - began.rootX)
      }
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-end") { [coordinator] _, _ in
        guard coordinator.began != nil else { return }
        coordinator.began = nil
        column.resized()
      }
      gtk_widget_add_controller(grip, drag)
      return Gtk.Widget(grip)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(Self.width, proposal.height ?? 400)
    }

    private static func rootX(of widget: WidgetPointer, x: Double, y: Double) -> Double? {
      guard let root = gtk_widget_get_root(widget) else { return nil }
      var point = graphene_point_t(x: Float(x), y: Float(y))
      var moved = graphene_point_t()
      let window = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
      guard gtk_widget_compute_point(widget, window, &point, &moved) != 0 else { return nil }
      return Double(moved.x)
    }
  }
#endif
