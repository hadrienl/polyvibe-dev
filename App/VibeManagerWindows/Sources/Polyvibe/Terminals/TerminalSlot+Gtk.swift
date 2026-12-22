#if os(Linux)
  import CGtk
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeApplication

  /// Where native terminals are put. A widget has one parent, and SwiftCrossUI makes a new slot
  /// each time a view appears: a terminal leaves the slot it was in for the one that shows it.
  @MainActor
  enum TerminalSlots {
    static func put(_ widget: Gtk.Widget?, in slot: Gtk.Box) {
      let box = slot.widgetPointer
      let child = gtk_widget_get_first_child(box)
      guard child != widget?.widgetPointer else { return }
      if let child { gtk_box_remove(Self.box(box), child) }
      guard let widget else { return }
      detach(widget.widgetPointer)
      gtk_box_append(Self.box(box), widget.widgetPointer)
    }

    static func release(_ view: LinuxTerminalView) { detach(view.area.widgetPointer) }

    /// Gives the keyboard to a field just made, once it is in the window.
    static func focus(_ field: Gtk.Widget) {
      NativeHooks.afterDelay(seconds: 0.05) { gtk_widget_grab_focus(field.widgetPointer) }
    }

    /// Names the button SwiftCrossUI wrapped in containers.
    static func labelButton(_ label: String, in widget: Gtk.Widget) {
      var next: UnsafeMutablePointer<GtkWidget>? = widget.widgetPointer
      while let current = next {
        if gtk_widget_get_focusable(current) != 0 {
          NativeAccessibility.setLabel(label, of: current)
          return
        }
        next = gtk_widget_get_first_child(current)
      }
    }

    /// The parent is always one of this file's boxes.
    private static func detach(_ widget: UnsafeMutablePointer<GtkWidget>) {
      guard let parent = gtk_widget_get_parent(widget) else { return }
      gtk_box_remove(box(parent), widget)
    }

    private static func box(
      _ widget: UnsafeMutablePointer<GtkWidget>
    ) -> UnsafeMutablePointer<GtkBox> {
      UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GtkBox.self)
    }
  }

  /// A terminal, as large as the place it is given.
  struct TerminalSlot: GtkWidgetRepresentable {
    let screen: TerminalsScreen
    let place: TerminalsScreen.SlotPlace

    func makeGtkWidget(context _: Context) -> Gtk.Box { Gtk.Box(orientation: .vertical) }

    func updateGtkWidget(_ slot: Gtk.Box, context: Context) {
      let view = screen.terminal(in: place).flatMap { screen.mount($0) }?.shownView()
      view?.follow(dark: context.environment.colorScheme == .dark)
      TerminalSlots.put(view?.area, in: slot)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Box, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 200)
    }
  }

  /// The conversation, or the agent's terminal in its place: the conversation's native view stays
  /// where it is, hidden, with its scroll position.
  struct SessionContent: GtkWidgetRepresentable {
    let screen: TerminalsScreen
    let conversation: ConversationScreen

    final class Coordinator {
      let slot = Gtk.Box(orientation: .vertical)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Box {
      let box = Gtk.Box(orientation: .vertical)
      let scrolled = conversation.native.scrolled
      gtk_widget_set_vexpand(scrolled.widgetPointer, 1)
      gtk_widget_set_vexpand(context.coordinator.slot.widgetPointer, 1)
      box.add(scrolled)
      box.add(context.coordinator.slot)
      return box
    }

    func updateGtkWidget(_ box: Gtk.Box, context: Context) {
      // The colour of GTK's text, as `LinuxTerminalView.followTheme` reads it: SwiftCrossUI's
      // colour scheme does not follow `GTK_THEME`.
      screen.isDark = LinuxTerminalView.isDark(box.widgetPointer)
      let isDark = context.environment.colorScheme == .dark
      if let themes = screen.themes {
        conversation.native.applyTheme(isDark ? themes.dark : themes.light)
      }
      let view = screen.terminal(in: .session).flatMap { screen.mount($0) }?.shownView()
      view?.follow(dark: isDark)
      let slot = context.coordinator.slot
      TerminalSlots.put(view?.area, in: slot)
      gtk_widget_set_visible(slot.widgetPointer, view == nil ? 0 : 1)
      gtk_widget_set_visible(conversation.native.scrolled.widgetPointer, view == nil ? 1 : 0)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Box, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
  }

  struct DrawerHandleSlot: GtkWidgetRepresentable {
    let screen: TerminalsScreen

    func makeGtkWidget(context _: Context) -> Gtk.Box { Gtk.Box(orientation: .vertical) }

    func updateGtkWidget(_ slot: Gtk.Box, context _: Context) {
      TerminalSlots.put(screen.handle.widget, in: slot)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Box, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, 8)
    }
  }

  /// The handle between the session and its drawer: dragged, or moved with the arrow keys.
  @MainActor
  final class NativeDrawerHandle {
    let widget: Gtk.Box
    private var began: (height: Double, x: Double, y: Double, rootY: Double)?

    init(
      label: String, height: @escaping @MainActor () -> Double,
      resize: @escaping @MainActor (Double) -> Void
    ) {
      widget = Gtk.Box(orientation: .vertical)
      let pointer = widget.widgetPointer
      gtk_widget_set_focusable(pointer, 1)
      gtk_widget_set_size_request(pointer, -1, 8)
      gtk_widget_set_cursor_from_name(pointer, "ns-resize")
      gtk_widget_set_vexpand(pointer, 1)
      let line = Gtk.Widget(gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
      gtk_widget_set_valign(line.widgetPointer, GTK_ALIGN_CENTER)
      gtk_widget_set_vexpand(line.widgetPointer, 1)
      widget.add(line)
      NativeAccessibility.setLabel(label, of: widget)

      let drag: OpaquePointer = gtk_gesture_drag_new()
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-begin") { [weak self] x, y in
        guard let self, let rootY = Self.rootY(of: pointer, x: x, y: y) else { return }
        self.began = (height(), x, y, rootY)
      }
      GtkSignals.onPoint(UnsafeMutableRawPointer(drag), "drag-update") { [weak self] x, y in
        // Measured in the window: the handle itself moves with the pointer.
        guard let began = self?.began,
          let rootY = Self.rootY(of: pointer, x: began.x + x, y: began.y + y)
        else { return }
        resize(began.height + began.rootY - rootY)
      }
      gtk_widget_add_controller(pointer, drag)

      let keys: OpaquePointer = gtk_event_controller_key_new()
      GtkSignals.onKey(UnsafeMutableRawPointer(keys), "key-pressed") { key, _, _ in
        switch key {
        case UInt32(GDK_KEY_Up): resize(height() + 20)
        case UInt32(GDK_KEY_Down): resize(height() - 20)
        default: return false
        }
        return true
      }
      gtk_widget_add_controller(pointer, keys)
    }

    private static func rootY(
      of widget: UnsafeMutablePointer<GtkWidget>, x: Double, y: Double
    ) -> Double? {
      guard let root = gtk_widget_get_root(widget) else { return nil }
      var point = graphene_point_t(x: Float(x), y: Float(y))
      var moved = graphene_point_t()
      let window = UnsafeMutableRawPointer(root).assumingMemoryBound(to: GtkWidget.self)
      guard gtk_widget_compute_point(widget, window, &point, &moved) != 0 else { return nil }
      return Double(moved.y)
    }
  }
#endif
