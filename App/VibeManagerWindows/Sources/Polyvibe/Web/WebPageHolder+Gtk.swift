#if os(Linux)
  import CGtk
  import CWebKitGtk
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeBrowser
  import VibeDesktopComposition

  /// Gives a widget that outlives its view a new parent each time the view is made: SwiftCrossUI
  /// leaves it in the view it dropped, and GTK refuses a widget that has a parent.
  @MainActor
  private func hosted(_ widget: Gtk.Widget) -> Gtk.Widget {
    let pointer = widget.widgetPointer
    if let parent = gtk_widget_get_parent(pointer) {
      gtk_box_remove(UnsafeMutableRawPointer(parent).assumingMemoryBound(to: GtkBox.self), pointer)
    }
    let host = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
    // The widget fills its host, which takes no more than the size it is given.
    gtk_widget_set_vexpand(pointer, 1)
    gtk_widget_set_vexpand(host, 0)
    gtk_box_append(UnsafeMutableRawPointer(host).assumingMemoryBound(to: GtkBox.self), pointer)
    return Gtk.Widget(host)
  }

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

    /// How far the page goes past the window's right side: 0 when it is whole.
    var overflow: Double? {
      let page = widget.widgetPointer
      guard let root = gtk_widget_get_root(page) else { return nil }
      let window = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
      var bounds = graphene_rect_t()
      guard gtk_widget_compute_bounds(page, window, &bounds) != 0 else { return nil }
      let right = Double(bounds.origin.x + bounds.size.width)
      return max(0, right - Double(gtk_widget_get_width(window)))
    }
  }

  /// The address field: a `GtkEntry` of Polyvibe's own.
  @MainActor
  final class WebAddressField {
    let widget: Gtk.Widget
    private(set) var isFocused = false
    private let entry: UnsafeMutablePointer<GtkWidget>

    init(
      placeholder: String, submit: @escaping (String) -> Void,
      focusChanged: @escaping (Bool) -> Void
    ) {
      let entry = gtk_entry_new()!
      g_object_ref_sink(UnsafeMutableRawPointer(entry))
      self.entry = entry
      widget = Gtk.Widget(entry)
      gtk_entry_set_placeholder_text(
        UnsafeMutableRawPointer(entry).assumingMemoryBound(to: GtkEntry.self), placeholder)
      gtk_widget_set_tooltip_text(entry, placeholder)
      NativeAccessibility.setLabel(placeholder, of: entry)
      GtkSignals.onVoid(UnsafeMutableRawPointer(entry), "activate") {
        submit(String(cString: gtk_editable_get_text(OpaquePointer(entry))))
      }
      let focus = gtk_event_controller_focus_new()!
      GtkSignals.onVoid(UnsafeMutableRawPointer(focus), "enter") { [weak self] in
        self?.isFocused = true
        focusChanged(true)
      }
      GtkSignals.onVoid(UnsafeMutableRawPointer(focus), "leave") { [weak self] in
        self?.isFocused = false
        focusChanged(false)
      }
      gtk_widget_add_controller(entry, focus)
    }

    var text: String { String(cString: gtk_editable_get_text(OpaquePointer(entry))) }

    func set(_ text: String) {
      let editable = OpaquePointer(entry)
      guard String(cString: gtk_editable_get_text(editable)) != text else { return }
      gtk_editable_set_text(editable, text)
    }

    /// Takes the keyboard, its text selected.
    func focus() {
      gtk_widget_grab_focus(entry)
    }

    /// Its menu is a child of the field, which keeps the keyboard.
    var isMenuOpen: Bool { false }

    func selectAll() { gtk_editable_select_region(OpaquePointer(entry), 0, -1) }
  }

  struct WebAddressView: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      panel.startAddress()
      return hosted(panel.address.widget)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {
      // The address is followed by `WebPanel`, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(max(proposal.width ?? 200, 60), 34 * DesktopDisplay.shared.textScale)
    }
  }

  struct WebPageView: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      panel.start()
      return hosted(panel.holder.widget)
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

  /// Measures the room the session and the web view share: drawn under them, as large as it.
  struct WebRoomReporter: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      let area = gtk_drawing_area_new()!
      gtk_widget_set_can_target(area, 0)
      let desktop = panel.desktop
      // Said while GTK lays the window out: what it changes waits for the next turn.
      GtkSignals.onIntInt(UnsafeMutableRawPointer(area), "resize") { width, _ in
        Task { @MainActor in desktop.roomChanged(to: Double(width)) }
      }
      return Gtk.Widget(area)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {
      // Nothing changes on it.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 10, proposal.height ?? 10)
    }
  }

  /// The panel's left edge, dragged to resize it.
  struct WebPanelEdge: GtkWidgetRepresentable {
    let panel: WebPanel

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      let edge = gtk_separator_new(GTK_ORIENTATION_VERTICAL)!
      NativeLook.add("polyvibe-edge", to: edge)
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
