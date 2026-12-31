#if os(Linux)
  import CGtk
  import Foundation
  import Gtk
  import VibeDesktopComposition
  import VibePresentation

  typealias WidgetPointer = UnsafeMutablePointer<GtkWidget>

  /// GLib signals whose closure lives as long as the widget: these widgets are made again at each
  /// opening, where `GtkSignals` connects for the life of the process.
  enum Signal {
    private final class Box<Closure> {
      let closure: Closure
      init(_ closure: Closure) { self.closure = closure }
    }

    @discardableResult
    private static func connect<Closure>(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ handler: GCallback, _ closure: Closure
    ) -> gulong {
      g_signal_connect_data(
        instance, name, handler, Unmanaged.passRetained(Box(closure) as AnyObject).toOpaque(),
        { data, _ in
          if let data { Unmanaged<AnyObject>.fromOpaque(data).release() }
        }, GConnectFlags(rawValue: 0))
    }

    private static func closure<Closure>(_ data: UnsafeMutableRawPointer, as _: Closure.Type)
      -> Closure?
    {
      (Unmanaged<AnyObject>.fromOpaque(data).takeUnretainedValue() as? Box<Closure>)?.closure
    }

    typealias Action = @MainActor () -> Void
    typealias Request = @MainActor () -> Bool
    typealias Key = @MainActor (UInt32, GdkModifierType) -> Bool
    typealias Press = @MainActor (Int, Double, Double) -> Void

    /// `void (instance, data)`: `clicked`, `closed`, `destroy`, `changed`.
    @discardableResult
    static func on(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ action: @escaping Action
    ) -> gulong {
      let handler: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = {
        _, data in
        guard let data else { return }
        let action = Signal.closure(data, as: Action.self)
        MainActor.assumeIsolated { action?() }
      }
      return connect(instance, name, unsafeBitCast(handler, to: GCallback.self), action)
    }

    /// `void (instance, pspec, data)`: `notify::…`.
    static func onNotify(
      _ instance: UnsafeMutableRawPointer, _ property: String, _ action: @escaping Action
    ) {
      let handler:
        @convention(c) (
          UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
        ) -> Void = { _, _, data in
          guard let data else { return }
          let action = Signal.closure(data, as: Action.self)
          MainActor.assumeIsolated { action?() }
        }
      connect(
        instance, "notify::" + property, unsafeBitCast(handler, to: GCallback.self), action)
    }

    /// `gboolean (instance, data)`: `close-request`.
    static func onRequest(
      _ instance: UnsafeMutableRawPointer, _ name: String, _ request: @escaping Request
    ) {
      let handler: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> gboolean =
        {
          _, data in
          guard let data else { return 0 }
          let request = Signal.closure(data, as: Request.self)
          return MainActor.assumeIsolated { request?() ?? false } ? 1 : 0
        }
      connect(instance, name, unsafeBitCast(handler, to: GCallback.self), request)
    }

    static func onKey(_ instance: UnsafeMutableRawPointer, _ key: @escaping Key) {
      let handler:
        @convention(c) (
          UnsafeMutableRawPointer?, UInt32, UInt32, GdkModifierType, UnsafeMutableRawPointer?
        ) -> gboolean = { _, keyval, _, state, data in
          guard let data else { return 0 }
          let key = Signal.closure(data, as: Key.self)
          return MainActor.assumeIsolated { key?(keyval, state) ?? false } ? 1 : 0
        }
      connect(instance, "key-pressed", unsafeBitCast(handler, to: GCallback.self), key)
    }

    static func onRelease(_ instance: UnsafeMutableRawPointer, _ press: @escaping Press) {
      let handler:
        @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double, UnsafeMutableRawPointer?)
          -> Void = { _, count, x, y, data in
            guard let data else { return }
            let press = Signal.closure(data, as: Press.self)
            MainActor.assumeIsolated { press?(Int(count), x, y) }
          }
      connect(instance, "released", unsafeBitCast(handler, to: GCallback.self), press)
    }
  }

  private func raw(_ widget: WidgetPointer) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(widget)
  }

  extension UnsafeMutablePointer where Pointee == GtkWidget {
    func cast<T>(_: T.Type) -> UnsafeMutablePointer<T> {
      UnsafeMutableRawPointer(self).assumingMemoryBound(to: T.self)
    }
  }

  /// What a screen reader calls a widget, when it is not what the widget shows.
  @MainActor
  enum NativeAccessibility {
    static func setLabel(_ label: String, of widget: Gtk.Widget) {
      setLabel(label, of: widget.widgetPointer)
    }

    static func setLabel(_ label: String, of widget: WidgetPointer) {
      // GTK names a button after the text drawn in it, and that comes before the label given.
      gtk_accessible_reset_relation(OpaquePointer(widget), GTK_ACCESSIBLE_RELATION_LABELLED_BY)
      // Tab goes on to the next control, as on Windows: a text that keeps it is a trap (#500).
      if g_type_check_instance_is_a(
        UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self),
        gtk_text_view_get_type()) != 0
      {
        gtk_text_view_set_accepts_tab(widget.cast(GtkTextView.self), 0)
      }
      setText(label, GTK_ACCESSIBLE_PROPERTY_LABEL, of: widget)
    }

    static func setText(
      _ text: String, _ property: GtkAccessibleProperty, of widget: WidgetPointer
    ) {
      var value = GValue()
      // G_TYPE_STRING, a macro Swift does not import.
      g_value_init(&value, GType(16 << 2))
      g_value_set_string(&value, text)
      var property = property
      gtk_accessible_update_property_value(OpaquePointer(widget), 1, &property, &value)
      g_value_unset(&value)
    }
  }

  /// A `GtkPopover` pointing at a widget SwiftCrossUI or the sidebar made. It is that widget's
  /// child for the time it is open, and let go before the widget is.
  @MainActor
  final class GtkInspectorPopover {
    var onClosed: (@MainActor () -> Void)?
    private var popover: WidgetPointer?
    /// The widget the popover is on, and the signal that says it goes.
    private var anchor: (widget: WidgetPointer, destroyed: gulong)?

    func open(_ content: WidgetPointer, at anchor: PopoverAnchor) {
      close()
      guard let popover = gtk_popover_new() else { return }
      self.popover = popover
      let native = popover.cast(GtkPopover.self)
      gtk_popover_set_child(native, content)
      let parent = anchor.element.widgetPointer
      gtk_widget_set_parent(popover, parent)
      if let area = anchor.area {
        var rectangle = GdkRectangle(
          x: Int32(area.x), y: Int32(area.y), width: Int32(area.width),
          height: Int32(area.height))
        gtk_popover_set_pointing_to(native, &rectangle)
        gtk_popover_set_position(native, GTK_POS_RIGHT)
      }
      Signal.on(raw(popover), "closed") { [weak self] in self?.closed(popover) }
      // The widget goes with its session's bar: a popover still its child would outlive it.
      let destroyed = Signal.on(raw(parent), "destroy") { [weak self] in
        self?.closed(popover, now: true)
      }
      self.anchor = (parent, destroyed)
      gtk_popover_popup(native)
    }

    func close() {
      guard let popover else { return }
      gtk_popover_popdown(popover.cast(GtkPopover.self))
    }

    private func closed(_ closed: WidgetPointer, now: Bool = false) {
      guard popover == closed else { return }
      popover = nil
      if let anchor, !now { g_signal_handler_disconnect(raw(anchor.widget), anchor.destroyed) }
      anchor = nil
      if now {
        gtk_widget_unparent(closed)
      } else {
        // Not from its own signal: GTK is still closing it.
        let address = UInt(bitPattern: closed)
        NativeHooks.postToMain {
          guard let widget = WidgetPointer(bitPattern: address) else { return }
          gtk_popover_set_child(widget.cast(GtkPopover.self), nil)
          gtk_widget_unparent(widget)
        }
      }
      onClosed?()
    }
  }

  /// The colours of the figures GTK's own style has no class for.
  @MainActor
  private enum InspectorStyle {
    private static var isInstalled = false

    static func install() {
      guard !isInstalled, let display = gdk_display_get_default() else { return }
      isInstalled = true
      let provider = gtk_css_provider_new()
      gtk_css_provider_load_from_data(
        provider,
        """
        progressbar.polyvibe-good > trough > progress { background-color: #26a269; border-color: #26a269; }
        progressbar.polyvibe-warning > trough > progress { background-color: #c64600; border-color: #c64600; }
        progressbar.polyvibe-critical > trough > progress { background-color: #c01c28; border-color: #c01c28; }
        label.polyvibe-critical { font-weight: bold; }
        """, -1)
      gtk_style_context_add_provider_for_display(
        display, OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
  }

  /// `InspectorLine`s in a column that scrolls past its greatest height.
  @MainActor
  final class GtkLinesView {
    /// Held here: a popover that closes lets go of it.
    nonisolated(unsafe) let element: WidgetPointer
    private let column: WidgetPointer
    private let scrolls: Bool
    private let width: Int
    private let perform: @MainActor (InspectorCommand) -> Void
    private var buttons: [InspectorCommand: WidgetPointer] = [:]

    init(
      scrolls: Bool = true, width: Int = InspectorLine.width,
      perform: @escaping @MainActor (InspectorCommand) -> Void
    ) {
      InspectorStyle.install()
      self.perform = perform
      self.scrolls = scrolls
      self.width = width
      column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
      if scrolls {
        gtk_widget_set_size_request(column, gint(width), -1)
        gtk_widget_set_margin_start(column, 8)
        gtk_widget_set_margin_end(column, 8)
        gtk_widget_set_margin_top(column, 8)
        gtk_widget_set_margin_bottom(column, 8)
        element = gtk_scrolled_window_new()
        let scrolled = OpaquePointer(element)
        gtk_scrolled_window_set_policy(scrolled, GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_propagate_natural_height(scrolled, 1)
        gtk_scrolled_window_set_max_content_height(scrolled, gint(InspectorLine.maximumHeight))
        gtk_scrolled_window_set_child(scrolled, column)
      } else {
        element = column
      }
      g_object_ref_sink(raw(element))
    }

    deinit { g_object_unref(UnsafeMutableRawPointer(element)) }

    func setMaximumHeight(_ height: Int) {
      guard scrolls else { return }
      gtk_scrolled_window_set_max_content_height(OpaquePointer(element), gint(height))
    }

    func show(_ lines: [InspectorLine]) {
      let focused = buttons.first { gtk_widget_has_focus($0.value) != 0 }?.key
      while let child = gtk_widget_get_first_child(column) {
        gtk_box_remove(column.cast(GtkBox.self), child)
      }
      buttons = [:]
      for line in lines {
        let widget = make(line)
        gtk_widget_set_margin_start(widget, gint(line.indent * 12))
        // An account's is its cost's.
        if let help = line.help, !line.isAccount { gtk_widget_set_tooltip_text(widget, help) }
        gtk_box_append(column.cast(GtkBox.self), widget)
      }
      // The button pressed is drawn again: the keyboard stays on it.
      if let focused, let button = buttons[focused] { gtk_widget_grab_focus(button) }
    }

    private func make(_ line: InspectorLine) -> WidgetPointer {
      switch line.kind {
      case .heading(let text):
        let label = Self.label(text)
        gtk_widget_add_css_class(label, "heading")
        return label
      case .caption(let text):
        let label = Self.label(text, tone: line.tone)
        gtk_widget_add_css_class(label, "caption")
        return label
      case .value(let title, let value):
        let box: WidgetPointer = gtk_box_new(
          line.isStacked(in: width) ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL,
          line.isStacked(in: width) ? 0 : 12)
        let name = Self.label(title, tone: line.tone == .secondary ? .secondary : .primary)
        gtk_widget_set_hexpand(name, 1)
        gtk_box_append(box.cast(GtkBox.self), name)
        let figure = Self.label(value, tone: line.tone)
        gtk_widget_add_css_class(figure, "numeric")
        gtk_box_append(box.cast(GtkBox.self), figure)
        if let spoken = line.spoken { NativeAccessibility.setLabel(spoken, of: figure) }
        return box
      case .gauge(let fraction):
        let bar: WidgetPointer = gtk_progress_bar_new()
        gtk_progress_bar_set_fraction(OpaquePointer(bar), fraction)
        switch line.tone {
        case .good: gtk_widget_add_css_class(bar, "polyvibe-good")
        case .warning: gtk_widget_add_css_class(bar, "polyvibe-warning")
        case .critical: gtk_widget_add_css_class(bar, "polyvibe-critical")
        case .primary, .secondary: break
        }
        return bar
      case .separator:
        return gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)
      case .button(let title, let command):
        let button: WidgetPointer = gtk_button_new_with_label(title)
        gtk_widget_set_halign(button, GTK_ALIGN_START)
        connect(button, command)
        return button
      case .link(let title, let command):
        let button: WidgetPointer = gtk_button_new_with_label(title)
        for name in ["flat", "link"] { gtk_widget_add_css_class(button, name) }
        if let words = gtk_button_get_child(button.cast(GtkButton.self)) {
          gtk_widget_add_css_class(words, "caption")
        }
        gtk_widget_set_halign(button, GTK_ALIGN_START)
        connect(button, command)
        return button
      case .account(let name, let symbolName, let plan, let value):
        let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
        let title = Self.label(name)
        gtk_widget_add_css_class(title, "heading")
        var parts = [NativeLook.image(Symbol(agent: symbolName)), title]
        if let plan {
          let detail = Self.label(plan, tone: .secondary)
          gtk_widget_add_css_class(detail, "caption")
          parts.append(detail)
        }
        // The last of them takes the room before the cost.
        gtk_widget_set_hexpand(parts[parts.count - 1], 1)
        let cost = Self.label(value, tone: line.tone)
        gtk_widget_add_css_class(cost, "numeric")
        if let help = line.help { gtk_widget_set_tooltip_text(cost, help) }
        for part in parts + [cost] { gtk_box_append(row.cast(GtkBox.self), part) }
        return row
      case .disclosure(let title, let summary, let isExpanded, let command):
        let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        gtk_box_append(row.cast(GtkBox.self), NativeLook.image(isExpanded ? .open : .closed))
        let name = Self.label(title)
        gtk_widget_set_hexpand(name, 1)
        gtk_box_append(row.cast(GtkBox.self), name)
        if let summary {
          let figure = Self.label(summary, tone: .secondary)
          gtk_widget_add_css_class(figure, "numeric")
          gtk_box_append(row.cast(GtkBox.self), figure)
        }
        let button: WidgetPointer = gtk_button_new()
        gtk_button_set_child(button.cast(GtkButton.self), row)
        gtk_widget_add_css_class(button, "flat")
        NativeAccessibility.setLabel(
          line.spoken ?? ([title, summary].compactMap { $0 }).joined(separator: ", "), of: button)
        Self.setExpanded(isExpanded, of: button)
        connect(button, command)
        return button
      }
    }

    private func connect(_ button: WidgetPointer, _ command: InspectorCommand) {
      buttons[command] = button
      Signal.on(raw(button), "clicked") { [weak self] in
        // Its lines are drawn again, this button with them: once GTK is done with the click.
        NativeHooks.postToMain { self?.perform(command) }
      }
    }

    private static func setExpanded(_ isExpanded: Bool, of button: WidgetPointer) {
      var value = GValue()
      g_value_init(&value, GType(6 << 2))  // G_TYPE_INT, the type of this state.
      g_value_set_int(&value, isExpanded ? 1 : 0)
      var state = GTK_ACCESSIBLE_STATE_EXPANDED
      gtk_accessible_update_state_value(OpaquePointer(button), 1, &state, &value)
      g_value_unset(&value)
    }

    private static func label(_ text: String, tone: InspectorLine.Tone = .primary)
      -> WidgetPointer
    {
      let label: WidgetPointer = gtk_label_new(text)
      let native = OpaquePointer(label)
      gtk_label_set_wrap(native, 1)
      gtk_label_set_wrap_mode(native, PANGO_WRAP_WORD_CHAR)
      gtk_label_set_xalign(native, 0)
      gtk_label_set_max_width_chars(native, 40)
      switch tone {
      case .primary, .good: break
      case .secondary: gtk_widget_add_css_class(label, "dim-label")
      case .warning: gtk_widget_add_css_class(label, "polyvibe-warning")
      case .critical: gtk_widget_add_css_class(label, "polyvibe-critical")
      }
      return label
    }
  }

  /// The notes of a session: their header, what went wrong, and the text, a `GtkTextView` with
  /// GTK's own undo. An address in it is a link a click opens; the "Links" button lists them for
  /// the keyboard.
  @MainActor
  final class GtkNotesView {
    nonisolated(unsafe) let element: WidgetPointer
    private let editing: NotesEditing
    private let title: WidgetPointer
    private let state: WidgetPointer
    private let lines: GtkLinesView
    private let links: WidgetPointer
    private let text: WidgetPointer
    private let placeholder: WidgetPointer
    private let buffer: UnsafeMutablePointer<GtkTextBuffer>
    private let linkTag: UnsafeMutablePointer<GtkTextTag>?
    private var shownLinks: [NotesEditing.Link] = []
    /// The model is writing the text: it is not the user's.
    private var applying = false

    /// What its window's title bar holds: what the notes say, their links and the way back.
    nonisolated(unsafe) let tools: WidgetPointer?

    init(
      editing: NotesEditing, isDetached: Bool, move: @escaping @MainActor () -> Void,
      leave: @escaping @MainActor () -> Void
    ) {
      self.editing = editing
      element = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)
      g_object_ref_sink(raw(element))
      for margin in [
        gtk_widget_set_margin_start, gtk_widget_set_margin_end, gtk_widget_set_margin_top,
        gtk_widget_set_margin_bottom,
      ] { margin(element, 8) }

      let top: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
      title = gtk_label_new("")
      gtk_label_set_xalign(OpaquePointer(title), 0)
      gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
      // A long name is cut: it does not widen the popover past the size the user keeps.
      gtk_label_set_max_width_chars(OpaquePointer(title), 1)
      gtk_widget_set_hexpand(title, 1)
      gtk_widget_add_css_class(title, "heading")
      state = gtk_label_new("")
      gtk_widget_add_css_class(state, "dim-label")
      links = gtk_menu_button_new()
      gtk_menu_button_set_label(OpaquePointer(links), NotesPane.linksTitle)
      gtk_menu_button_set_has_frame(OpaquePointer(links), 0)
      let moveButton: WidgetPointer = gtk_button_new()
      gtk_button_set_child(
        moveButton.cast(GtkButton.self), NativeLook.image(isDetached ? .reattach : .detach))
      gtk_widget_add_css_class(moveButton, "flat")
      let moveTitle = isDetached ? NotesPane.attachTitle : NotesPane.detachTitle
      gtk_widget_set_tooltip_text(moveButton, moveTitle)
      NativeAccessibility.setLabel(moveTitle, of: moveButton)
      for widget in [title, state, links, moveButton] {
        gtk_box_append(top.cast(GtkBox.self), widget)
      }
      if isDetached {
        // In its window's title bar, which says the title.
        gtk_widget_set_visible(title, 0)
        g_object_ref_sink(UnsafeMutableRawPointer(top))
        tools = top
      } else {
        gtk_box_append(element.cast(GtkBox.self), top)
        tools = nil
      }

      lines = GtkLinesView(scrolls: false) { [weak editing] in editing?.perform($0) }
      gtk_box_append(element.cast(GtkBox.self), lines.element)

      text = gtk_text_view_new()
      let view = text.cast(GtkTextView.self)
      buffer = gtk_text_view_get_buffer(view)
      gtk_text_view_set_wrap_mode(view, GTK_WRAP_WORD_CHAR)
      gtk_text_view_set_accepts_tab(view, 0)
      for margin in [
        gtk_text_view_set_left_margin, gtk_text_view_set_right_margin,
        gtk_text_view_set_top_margin, gtk_text_view_set_bottom_margin,
      ] { margin(view, 8) }
      gtk_text_buffer_set_enable_undo(buffer, 1)
      NativeAccessibility.setLabel(editing.accessibilityLabel, of: text)
      let scrolled: WidgetPointer = gtk_scrolled_window_new()
      gtk_scrolled_window_set_child(OpaquePointer(scrolled), text)
      // Its frame is the sheet's, rounded: the text does not go past its corners.
      gtk_widget_add_css_class(scrolled, "polyvibe-field")
      gtk_widget_set_overflow(scrolled, GTK_OVERFLOW_HIDDEN)
      gtk_widget_set_vexpand(scrolled, 1)
      let overlay: WidgetPointer = gtk_overlay_new()
      gtk_overlay_set_child(OpaquePointer(overlay), scrolled)
      placeholder = gtk_label_new(NotesEditing.placeholder)
      gtk_label_set_wrap(OpaquePointer(placeholder), 1)
      gtk_label_set_xalign(OpaquePointer(placeholder), 0)
      gtk_widget_add_css_class(placeholder, "dim-label")
      gtk_widget_set_halign(placeholder, GTK_ALIGN_START)
      gtk_widget_set_valign(placeholder, GTK_ALIGN_START)
      gtk_widget_set_margin_start(placeholder, 10)
      gtk_widget_set_margin_top(placeholder, 10)
      gtk_widget_set_margin_end(placeholder, 10)
      gtk_widget_set_can_target(placeholder, 0)
      gtk_overlay_add_overlay(OpaquePointer(overlay), placeholder)
      gtk_box_append(element.cast(GtkBox.self), overlay)

      let tag = gtk_text_tag_new("link")
      Self.styleLink(tag, isDark: false)
      gtk_text_tag_table_add(gtk_text_buffer_get_tag_table(buffer), tag)
      linkTag = tag

      Signal.on(raw(moveButton), "clicked") { NativeHooks.postToMain { move() } }
      Signal.on(UnsafeMutableRawPointer(buffer), "changed") { [weak self] in self?.changed() }
      Signal.onNotify(UnsafeMutableRawPointer(buffer), "cursor-position") { [weak self] in
        self?.keepSelection()
      }
      GtkSignals.onVoid(raw(text), "map") { [weak self] in self?.followTheme() }
      DesktopAppearance.shared.onStyle { [weak self] isDark in
        guard let self else { return false }
        Self.styleLink(self.linkTag, isDark: isDark)
        return true
      }
      if let focus = gtk_event_controller_focus_new() {
        Signal.on(UnsafeMutableRawPointer(focus), "leave") { [weak editing] in editing?.save() }
        gtk_widget_add_controller(text, focus)
      }
      if let key = gtk_event_controller_key_new() {
        Signal.onKey(UnsafeMutableRawPointer(key)) { keyval, _ in
          guard keyval == guint(GDK_KEY_Escape) else { return false }
          NativeHooks.postToMain { leave() }
          return true
        }
        gtk_widget_add_controller(text, key)
      }
      if let click = gtk_gesture_click_new() {
        // On release, unless the press selected text.
        Signal.onRelease(UnsafeMutableRawPointer(click)) { [weak self] count, x, y in
          guard count == 1 else { return }
          self?.clicked(x: x, y: y)
        }
        gtk_widget_add_controller(text, click)
      }
      editing.onTextReplaced { [weak self] in self?.writeText() }
      writeText()
      restoreSelection()
    }

    deinit {
      if let tools { g_object_unref(UnsafeMutableRawPointer(tools)) }
      g_object_unref(UnsafeMutableRawPointer(element))
    }

    /// GTK sets a tag's properties through a variadic function: one at a time, by value.
    private static func styleLink(_ tag: UnsafeMutablePointer<GtkTextTag>?, isDark: Bool) {
      guard let tag else { return }
      let object = UnsafeMutableRawPointer(tag).assumingMemoryBound(to: CGtk.GObject.self)
      var colour = GValue()
      g_value_init(&colour, GType(16 << 2))
      let accent = DesktopPalette.color(
        .accent, isDark: isDark,
        increasedContrast: DesktopDisplay.shared.increasedContrast)
      g_value_set_string(&colour, accent.hex)
      g_object_set_property(object, "foreground", &colour)
      g_value_unset(&colour)
      var underline = GValue()
      g_value_init(&underline, pango_underline_get_type())
      g_value_set_enum(&underline, gint(PANGO_UNDERLINE_SINGLE.rawValue))
      g_object_set_property(object, "underline", &underline)
      g_value_unset(&underline)
    }

    /// `changed` is told at once: only pasted line endings may wait.
    func commit() { removeCarriageReturns() }

    func end() {
      commit()
      keepSelection()
      editing.onTextReplaced {}
      // Nothing more is the user's: the widget may live until its popover has closed.
      applying = true
    }

    func setSize(_ size: (width: Double, height: Double)) {
      gtk_widget_set_size_request(element, gint(size.width), gint(size.height))
    }

    func focus() { gtk_widget_grab_focus(text) }

    func show(_ header: NotesEditing.Header) {
      gtk_label_set_text(OpaquePointer(title), header.title)
      gtk_label_set_text(OpaquePointer(state), header.state)
      gtk_widget_set_tooltip_text(state, header.help)
      NativeAccessibility.setLabel(header.spoken, of: state)
      lines.show(header.lines)
      gtk_widget_set_visible(lines.element, header.lines.isEmpty ? 0 : 1)
      // The notes were read, or could not be.
      gtk_text_view_set_editable(text.cast(GtkTextView.self), editing.isEditable ? 1 : 0)
    }

    // MARK: - The text

    /// The model's text into the view: not an edit to undo.
    private func writeText() {
      let wanted = editing.text
      guard wanted != current else {
        restoreSelection()
        textShown()
        return
      }
      applying = true
      gtk_text_buffer_begin_irreversible_action(buffer)
      gtk_text_buffer_set_text(buffer, wanted, gint(wanted.utf8.count))
      gtk_text_buffer_end_irreversible_action(buffer)
      applying = false
      restoreSelection()
      textShown()
    }

    /// What the view shows, for the interface proof.
    var shownText: String { current }

    func type(_ string: String) {
      gtk_text_buffer_set_text(buffer, string, gint(string.utf8.count))
    }

    private var current: String {
      var start = GtkTextIter()
      var end = GtkTextIter()
      gtk_text_buffer_get_bounds(buffer, &start, &end)
      guard let characters = gtk_text_buffer_get_text(buffer, &start, &end, 1) else { return "" }
      defer { g_free(characters) }
      return String(cString: characters)
    }

    private func changed() {
      guard !applying else { return }
      let typed = current
      editing.edited(typed)
      if typed.utf8.contains(13) {
        // Not from this signal: GTK is still inserting what was pasted.
        NativeHooks.postToMain { [weak self] in self?.removeCarriageReturns() }
      } else {
        textShown()
      }
    }

    /// Lines pasted from Windows end as the model's, so that positions are the same in both: part
    /// of what an undo takes back.
    private func removeCarriageReturns() {
      let scalars = Array(current.unicodeScalars)
      guard !applying, scalars.contains("\r") else { return }
      applying = true
      gtk_text_buffer_begin_user_action(buffer)
      for index in scalars.indices.reversed() where scalars[index] == "\r" {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(buffer, &start, gint(index))
        gtk_text_buffer_get_iter_at_offset(buffer, &end, gint(index + 1))
        gtk_text_buffer_delete(buffer, &start, &end)
        if index + 1 == scalars.count || scalars[index + 1] != "\n" {
          gtk_text_buffer_insert(buffer, &start, "\n", 1)
        }
      }
      gtk_text_buffer_end_user_action(buffer)
      applying = false
      editing.edited(current)
      keepSelection()
      textShown()
    }

    /// A tag has no style of its own: it takes the theme's from the colour of the text around it.
    private func followTheme() {
      var colour = GdkRGBA()
      gtk_style_context_get_color(gtk_widget_get_style_context(text), &colour)
      Self.styleLink(linkTag, isDark: colour.red + colour.green + colour.blue > 1.5)
    }

    /// The placeholder and the links, after the text.
    private func textShown() {
      followTheme()
      gtk_widget_set_visible(placeholder, gtk_text_buffer_get_char_count(buffer) == 0 ? 1 : 0)
      let found = editing.links()
      let units = Array(editing.text.utf16)
      var start = GtkTextIter()
      var end = GtkTextIter()
      gtk_text_buffer_get_bounds(buffer, &start, &end)
      gtk_text_buffer_remove_tag(buffer, linkTag, &start, &end)
      for link in found {
        let from = Self.characters(in: units, upTo: link.range.location)
        let to = from + Self.characters(in: units, from: link.range.location, link.range.length)
        gtk_text_buffer_get_iter_at_offset(buffer, &start, gint(from))
        gtk_text_buffer_get_iter_at_offset(buffer, &end, gint(to))
        gtk_text_buffer_apply_tag(buffer, linkTag, &start, &end)
      }
      if found != shownLinks || gtk_menu_button_get_popover(OpaquePointer(links)) == nil {
        shownLinks = found
        makeLinksMenu()
      }
    }

    private func makeLinksMenu() {
      gtk_widget_set_visible(links, shownLinks.isEmpty ? 0 : 1)
      let popover: WidgetPointer = gtk_popover_new()
      let list: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      for link in shownLinks {
        let button: WidgetPointer = gtk_button_new_with_label(link.url.absoluteString)
        gtk_widget_add_css_class(button, "flat")
        if let label = gtk_button_get_child(button.cast(GtkButton.self)) {
          gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_MIDDLE)
          gtk_label_set_max_width_chars(OpaquePointer(label), 48)
          gtk_label_set_xalign(OpaquePointer(label), 0)
        }
        Signal.on(raw(button), "clicked") { [weak self] in
          guard let self else { return }
          gtk_menu_button_popdown(OpaquePointer(links))
          editing.open(link)
        }
        gtk_box_append(list.cast(GtkBox.self), button)
      }
      gtk_popover_set_child(popover.cast(GtkPopover.self), list)
      gtk_menu_button_set_popover(OpaquePointer(links), popover)
    }

    private func clicked(x: Double, y: Double) {
      guard gtk_text_buffer_get_has_selection(buffer) == 0 else { return }
      let view = text.cast(GtkTextView.self)
      var bufferX: gint = 0
      var bufferY: gint = 0
      gtk_text_view_window_to_buffer_coords(
        view, GTK_TEXT_WINDOW_WIDGET, gint(x), gint(y), &bufferX, &bufferY)
      var iter = GtkTextIter()
      guard gtk_text_view_get_iter_at_location(view, &iter, bufferX, bufferY) != 0 else { return }
      let position = Self.units(
        in: editing.text, characters: Int(gtk_text_iter_get_offset(&iter)))
      if let link = shownLinks.first(where: { NSLocationInRange(position, $0.range) }) {
        editing.open(link)
      }
    }

    // MARK: - The cursor

    private func keepSelection() {
      guard !applying else { return }
      var start = GtkTextIter()
      var end = GtkTextIter()
      gtk_text_buffer_get_selection_bounds(buffer, &start, &end)
      let string = editing.text
      let from = Self.units(in: string, characters: Int(gtk_text_iter_get_offset(&start)))
      let to = Self.units(in: string, characters: Int(gtk_text_iter_get_offset(&end)))
      editing.selection = NSRange(location: from, length: max(to - from, 0))
    }

    private func restoreSelection() {
      let units = Array(editing.text.utf16)
      let selection = editing.selection
      let from = Self.characters(in: units, upTo: selection.location)
      let to = from + Self.characters(in: units, from: selection.location, selection.length)
      var start = GtkTextIter()
      var end = GtkTextIter()
      gtk_text_buffer_get_iter_at_offset(buffer, &start, gint(from))
      gtk_text_buffer_get_iter_at_offset(buffer, &end, gint(to))
      applying = true
      gtk_text_buffer_select_range(buffer, &end, &start)
      applying = false
    }

    /// GTK counts Unicode scalars where the model counts UTF-16 units.
    private static func characters(in units: [UInt16], upTo location: Int) -> Int {
      characters(in: units, from: 0, location)
    }

    private static func characters(in units: [UInt16], from start: Int, _ length: Int) -> Int {
      let lower = min(max(start, 0), units.count)
      let upper = min(lower + max(length, 0), units.count)
      return units[lower..<upper].count { !UTF16.isTrailSurrogate($0) }
    }

    private static func units(in string: String, characters: Int) -> Int {
      string.unicodeScalars.prefix(characters).reduce(0) { $0 + UTF16.width($1) }
    }
  }

  extension Gtk.ApplicationWindow {
    /// Brings the application's window forward, with the keyboard.
    func takeKeyboard() { gtk_window_present(widgetPointer.cast(GtkWindow.self)) }
  }

  /// The notes, or the aside (#921), in a window of their own, above Polyvibe's.
  @MainActor
  final class GtkNotesWindow {
    var onClosed: (@MainActor () -> Void)?
    var onActive: (@MainActor (Bool) -> Void)?
    private(set) var isActive = false
    private var window: WidgetPointer?
    private var bar: WidgetPointer?
    private var tools: WidgetPointer?
    private let heading: WidgetPointer = gtk_label_new("")
    private let session: WidgetPointer = gtk_label_new("")

    init(size: (width: Double, height: Double), above main: Gtk.ApplicationWindow?) {
      guard let window = gtk_window_new() else { return }
      self.window = window
      let native = window.cast(GtkWindow.self)
      // GTK's own title bar, as the main window's: one drawn by the window manager would not follow
      // the application's theme.
      if let bar: WidgetPointer = gtk_header_bar_new() {
        let words: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
        for (label, style) in [(heading, "title"), (session, "subtitle")] {
          gtk_label_set_ellipsize(OpaquePointer(label), PANGO_ELLIPSIZE_END)
          gtk_widget_add_css_class(label, style)
          gtk_box_append(words.cast(GtkBox.self), label)
        }
        gtk_header_bar_set_title_widget(OpaquePointer(bar), words)
        gtk_window_set_titlebar(native, bar)
        self.bar = bar
      }
      gtk_window_set_default_size(native, gint(size.width), gint(size.height))
      if let main {
        gtk_window_set_transient_for(native, main.widgetPointer.cast(GtkWindow.self))
        gtk_window_set_destroy_with_parent(native, 1)
      }
      Signal.onRequest(raw(window), "close-request") { [weak self] in
        // Closed by its user: the pane answers, and this window is closed with it.
        NativeHooks.postToMain { self?.onClosed?() }
        return true
      }
      Signal.onNotify(raw(window), "is-active") { [weak self] in
        self?.isActive = gtk_window_is_active(native) != 0
        self?.onActive?(gtk_window_is_active(native) != 0)
      }
    }

    var size: (width: Double, height: Double)? {
      guard let window else { return nil }
      return (Double(gtk_widget_get_width(window)), Double(gtk_widget_get_height(window)))
    }

    func setTitle(_ title: String) {
      guard let window else { return }
      gtk_window_set_title(window.cast(GtkWindow.self), title)
      // “Notes · Payment”, on two lines: the session's name does not fit beside the buttons.
      let parts = title.components(separatedBy: " · ")
      gtk_label_set_text(OpaquePointer(heading), parts[0])
      gtk_label_set_text(OpaquePointer(session), parts.dropFirst().joined(separator: " · "))
      gtk_widget_set_visible(session, parts.count > 1 ? 1 : 0)
    }

    /// The buttons of the notes shown, in the title bar: those of the notes before leave it.
    func show(tools new: WidgetPointer?) {
      guard window != nil, let bar else { return }
      if let tools { gtk_header_bar_remove(OpaquePointer(bar), tools) }
      tools = new
      if let new { gtk_header_bar_pack_end(OpaquePointer(bar), new) }
    }

    func open(_ content: WidgetPointer, takesKeyboard: Bool) {
      guard let window else { return }
      let native = window.cast(GtkWindow.self)
      gtk_window_set_child(native, content)
      if takesKeyboard {
        gtk_window_present(native)
      } else {
        gtk_widget_set_visible(window, 1)
      }
    }

    func takeKeyboard() {
      if let window { gtk_window_present(window.cast(GtkWindow.self)) }
    }

    func close() {
      guard let window else { return }
      show(tools: nil)
      self.window = nil
      onClosed = nil
      onActive = nil
      gtk_window_set_child(window.cast(GtkWindow.self), nil)
      gtk_window_destroy(window.cast(GtkWindow.self))
    }
  }
#endif
