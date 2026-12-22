#if os(Linux)
  import CGtk
  import CWebKitGtk
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeBrowser

  /// The box the page in front is shown in. The others are in no window: WebKit keeps them running.
  @MainActor
  final class WebPageHolder {
    let widget: Gtk.Widget
    private let box: UnsafeMutableRawPointer

    init() {
      let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
      g_object_ref_sink(UnsafeMutableRawPointer(box))
      self.box = UnsafeMutableRawPointer(box)
      widget = Gtk.Widget(box)
    }

    func show(_ page: (any BrowserPage)?) {
      polyvibe_web_holder_show(box, (page as? WebKitGTKPage)?.native)
    }

    func focus(_ page: (any BrowserPage)?) {
      (page as? WebKitGTKPage)?.focus()
    }
  }

  struct WebPageView: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      panel.start()
      return panel.holder.widget
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {
      // The page in front is followed by `WebPanel`, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 520, proposal.height ?? 400)
    }
  }

  /// The panel's left edge, dragged to resize it.
  struct WebPanelEdge: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      let edge = gtk_separator_new(GTK_ORIENTATION_VERTICAL)!
      gtk_widget_set_cursor_from_name(edge, "col-resize")
      let drag = gtk_gesture_drag_new()!
      let panel = panel
      var start = 0.0
      var moved = 0.0
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-begin") { _, _ in
        start = panel.width.value
        moved = 0
      }
      // The offset is counted from the edge, which moves with the drag.
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-update") { x, _ in
        moved += x
        panel.resize(by: moved, from: start)
      }
      gtk_widget_add_controller(edge, drag)
      return Gtk.Widget(edge)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {
      // Nothing changes on it.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(6, proposal.height ?? 400)
    }
  }
#endif
