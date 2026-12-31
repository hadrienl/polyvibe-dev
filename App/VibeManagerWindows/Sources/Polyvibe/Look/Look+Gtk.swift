#if os(Linux)
  import CGtk
  import Foundation
  import Gtk
  import GtkBackend
  import SwiftCrossUI
  import VibeDesktopComposition

  /// What the look asks of GTK 4 directly (#881). The colours and the shapes are classes of
  /// `GnomeStyle`'s sheet, which follows the desktop's theme by itself.
  @MainActor
  enum NativeLook {
    static func add(_ name: String, to widget: WidgetPointer) {
      if gtk_widget_has_css_class(widget, name) == 0 { gtk_widget_add_css_class(widget, name) }
    }

    /// Those Adwaita has not, or draws as something else: an arrow with its shaft, which reads as
    /// "send" and not as "unfold", an insect, a network, a box to file things in, a label, a
    /// conversation without the "+" of a new one, a globe without a pointer over it, a branch, the
    /// tag of a bookmark, a commit on its line, a funnel of three lines.
    private static let own: [String: String] = [
      "send": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M8 1.6 2.3 7.3l1.4 1.4L7 5.4V14h2V5.4l3.3 3.3 1.4-1.4z"/></svg>
      """,
      "bug": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M5.2 4.6a2.8 2.8 0 0 1 5.6 0zM4 6h3.4v8.4A4 4 0 0 1 4 10.500zM8.600 6H12v4.500a4 4 \
      0 0 1-3.400 3.900zM.8 8.300h2.400v1.400H.8zM12.800 8.300h2.400v1.400h-2.400zM1.300 \
      4.200l1-1 1.900 1.900-1 1zM14.700 4.200l-1-1-1.900 1.900 1 1zM1.300 13.300l1 1 \
      2-2-1-1zM14.700 13.300l-1 1-2-2 1-1z"/></svg>
      """,
      "network": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M5.500 \
      1h5v4.500H8.800v2H14V10.500h1.500V15h-5v-4.500h2V9h-9v1.500h2V15h-5v-4.500H2V7.500h5.200v-2H5.500z"/></svg>
      """,
      "archive": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M1 2h14v4h-1v8H2V6H1zm1.500 1.500v1h11v-1zM3.500 \
      6v6.500h9V6zM6 7.500h4V9H6z"/></svg>
      """,
      "badges": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M1 1h6.600L15 8.400 8.400 15 1 7.600zm1.500 1.500V7l5.900 \
      5.900 4.500-4.500L7 2.500zM5 3.700a1.300 1.300 0 1 1 0 2.600 1.300 1.300 0 0 1 \
      0-2.600z"/></svg>
      """,
      "conversation": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M3 1.500h10a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H8L4.500 \
      15v-3.500H3a2 2 0 0 1-2-2v-6a2 2 0 0 1 2-2zM2.500 3v7h11V3zM4.500 \
      4.500h7V6h-7zM4.500 7.250h5v1.500h-5z"/></svg>
      """,
      "web": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M8 1a7 7 0 1 0 0 14A7 7 0 0 0 8 1zm0 1.500a5.500 5.500 0 1 1 0 11 \
      5.500 5.500 0 0 1 0-11z"/><path fill="#2e3436" fill-rule="evenodd" d="M8 1C5.500 1 4.500 \
      4.500 4.500 8s1 7 3.500 7 3.500-3.500 3.500-7S10.500 1 8 1zm0 1.500c1 0 2 2.500 2 \
      5.500s-1 5.500-2 5.500S6 11 6 8s1-5.500 2-5.500z"/><path fill="#2e3436" \
      d="M2 7.250h12v1.500H2z"/></svg>
      """,
      "lock": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M4 7V5a4 4 0 0 1 8 0v2h1v7H3V7zm1.500 0h5V5a2.500 2.500 0 0 0-5 \
      0z"/></svg>
      """,
      "pin": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M5 1h6v1.500h-1V6l2 2.500V10H8.750v5h-1.500v-5H4V8.500L6 6V2.500H5z"/></svg>
      """,
      "spark": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M6.500 2 8 6.500 12.500 8 8 9.500 6.500 14 5 9.500.5 8 5 6.500z"/><path fill="#2e3436" \
      d="M12.500 1l.7 2.300 2.300.7-2.300.7-.7 2.300-.7-2.300L9.500 4l2.300-.7z"/></svg>
      """,
      "branch": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M4 1a2 2 0 1 0 0 4 2 2 0 0 0 0-4z"/><path fill="#2e3436" \
      d="M4 11a2 2 0 1 0 0 4 2 2 0 0 0 0-4z"/><path fill="#2e3436" \
      d="M12 3a2 2 0 1 0 0 4 2 2 0 0 0 0-4z"/><path fill="#2e3436" \
      d="M3.250 4.500h1.500v7h-1.500z"/><path fill="#2e3436" \
      d="M11.250 6.500h1.500v1a3 3 0 0 1-3 3H4.500V9h5.250a1.500 1.500 0 0 0 1.500-1.500z"/></svg>
      """,
      "bookmark": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M1 4h9.500L15 8l-4.500 4H1z"/></svg>
      """,
      "commit": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="M8 3.500a4.500 4.500 0 1 0 0 9 4.500 4.500 0 0 0 0-9zM8 5.500a2.500 \
      2.500 0 1 1 0 5 2.500 2.500 0 0 1 0-5z"/><path fill="#2e3436" \
      d="M0 7.250h4v1.500H0zM12 7.250h4v1.500h-4z"/></svg>
      """,
      "filter": """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      d="M1 3h14v1.700H1zM3.500 7.150h9v1.700h-9zM6 11.300h4V13H6z"/></svg>
      """,
      "aside": aside(AsideIcon.outline),
      "aside-shown": aside(AsideIcon.filled),
    ]
    private static func aside(_ path: String) -> String {
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#2e3436" \
      fill-rule="evenodd" d="\(path)"/></svg>
      """
    }
    private static var hasOwnIcons = false

    /// Gives the icon theme those of ours: it reads files alone. Without them, the theme's own.
    private static func addOwnIcons(to theme: OpaquePointer) {
      guard !hasOwnIcons else { return }
      hasOwnIcons = true
      guard let runtime = g_get_user_runtime_dir() else { return }
      let folder = URL(fileURLWithPath: String(cString: runtime))
        .appendingPathComponent("polyvibe-icons", isDirectory: true)
      // In a theme's folder: GTK draws an icon outside of one in its file's colour, black in the dark.
      let actions = folder.appendingPathComponent("hicolor/scalable/actions", isDirectory: true)
      try? FileManager.default.createDirectory(at: actions, withIntermediateDirectories: true)
      for (name, picture) in own {
        try? Data(picture.utf8).write(
          to: actions.appendingPathComponent("polyvibe-\(name)-symbolic.svg"), options: .atomic)
      }
      gtk_icon_theme_add_search_path(theme, folder.path)
    }

    /// The name of the icon the theme has for it.
    static func name(of symbol: Symbol) -> String {
      guard let display = gdk_display_get_default(),
        let theme = gtk_icon_theme_get_for_display(display)
      else { return symbol.names[0] }
      addOwnIcons(to: theme)
      return symbol.names.first { gtk_icon_theme_has_icon(theme, $0) != 0 }
        ?? symbol.names[symbol.names.count - 1]
    }

    /// An icon, left out of what a screen reader is told: what it stands for is said beside it.
    static func image(_ symbol: Symbol, size: Int = 16) -> WidgetPointer {
      let image: WidgetPointer = gtk_image_new_from_icon_name(name(of: symbol))
      gtk_image_set_pixel_size(OpaquePointer(image), gint(size))
      add("polyvibe-symbol", to: image)
      return image
    }

    static func apply(_ look: ButtonLook, to button: Gtk.Widget) {
      switch look {
      case .standard: break
      case .accent: add("polyvibe-accent", to: button.widgetPointer)
      case .subtle: add("polyvibe-subtle", to: button.widgetPointer)
      }
    }

    static func makeSubtle(firstButtonIn widget: Gtk.Widget) {
      if let button = button(in: widget.widgetPointer) { add("polyvibe-subtle", to: button) }
    }

    /// Bare, for a button SwiftCrossUI drew plain.
    static func makeBare(_ button: Gtk.Widget) { add("polyvibe-subtle", to: button.widgetPointer) }

    static func makeIcon(
      _ symbol: Symbol, side: Int, name: String, firstButtonIn widget: Gtk.Widget
    ) {
      guard let button = button(in: widget.widgetPointer) else { return }
      add("polyvibe-subtle", to: button)
      add(side > Look.rowButton ? "polyvibe-tool" : "polyvibe-row-tool", to: button)
      gtk_button_set_child(button.cast(GtkButton.self), image(symbol))
      NativeAccessibility.setLabel(name, of: button)
    }

    private static func button(in widget: WidgetPointer) -> WidgetPointer? {
      let isButton = widget.withMemoryRebound(to: GTypeInstance.self, capacity: 1) {
        g_type_check_instance_is_a($0, gtk_button_get_type()) != 0
      }
      if isButton { return widget }
      var child = gtk_widget_get_first_child(widget)
      while let current = child {
        if let found = button(in: current) { return found }
        child = gtk_widget_get_next_sibling(current)
      }
      return nil
    }

    /// The magnifier of a search field.
    static func addSearchIcon(to entry: Gtk.Widget) {
      gtk_entry_set_icon_from_icon_name(
        entry.widgetPointer.cast(GtkEntry.self), GTK_ENTRY_ICON_PRIMARY, name(of: .search))
    }

    /// A button of the header bar: its icon, its name as a tooltip and for a screen reader.
    static func toolButton(
      _ symbol: Symbol, title: String, action: @escaping @MainActor () -> Void
    ) -> WidgetPointer {
      let button: WidgetPointer = gtk_button_new()
      gtk_button_set_child(button.cast(GtkButton.self), image(symbol))
      gtk_widget_set_tooltip_text(button, title)
      NativeAccessibility.setLabel(title, of: button)
      GtkSignals.onVoid(UnsafeMutableRawPointer(button), "clicked", action)
      return button
    }
  }

  struct NativeSymbol: GtkWidgetRepresentable {
    @MainActor
    final class Coordinator {
      var shown: SymbolAppearance?
    }

    let latest: Latest<SymbolAppearance>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      Gtk.Widget(NativeLook.image(latest.value.symbol, size: Int(latest.value.size)))
    }

    func updateGtkWidget(_ image: Gtk.Widget, context: Context) {
      let wanted = latest.value
      gtk_widget_set_opacity(image.widgetPointer, context.environment.isEnabled ? 1 : 0.4)
      guard context.coordinator.shown != wanted else { return }
      context.coordinator.shown = wanted
      let widget = image.widgetPointer
      gtk_image_set_from_icon_name(OpaquePointer(widget), NativeLook.name(of: wanted.symbol))
      gtk_image_set_pixel_size(OpaquePointer(widget), gint(wanted.size))
      for tone in [
        "polyvibe-secondary", "polyvibe-accent", "polyvibe-warning", "polyvibe-on-accent",
      ] {
        gtk_widget_remove_css_class(widget, tone)
      }
      switch wanted.tone {
      case .primary: break
      case .secondary: NativeLook.add("polyvibe-secondary", to: widget)
      case .accent: NativeLook.add("polyvibe-accent", to: widget)
      case .warning: NativeLook.add("polyvibe-warning", to: widget)
      case .onAccent, .white: NativeLook.add("polyvibe-on-accent", to: widget)
      }
    }

    func sizeThatFits(
      _: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(latest.value.size, latest.value.size)
    }
  }

  /// A badge's letter, as large as the badge: GTK gives a label of one letter more room than
  /// SwiftCrossUI counted, all of it on its right.
  struct Monogram: GtkWidgetRepresentable {
    let letter: String

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      let label: WidgetPointer = gtk_label_new(letter)
      NativeLook.add("polyvibe-monogram", to: label)
      return Gtk.Widget(label)
    }

    func updateGtkWidget(_ label: Gtk.Widget, context _: Context) {
      gtk_label_set_text(OpaquePointer(label.widgetPointer), letter)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 32, proposal.height ?? 32)
    }
  }

  struct NativeSurface: GtkWidgetRepresentable {
    let kind: Latest<SurfaceKind>

    func makeGtkWidget(context _: Context) -> Gtk.Widget {
      let box: WidgetPointer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
      let name =
        switch kind.value {
        case .fill(.window): "polyvibe-window"
        case .fill(.sidebar): "polyvibe-sidebar"
        case .fill(.content): "polyvibe-content"
        case .fill(.card), .card: "polyvibe-card"
        case .stroke: "polyvibe-stroke"
        }
      NativeLook.add(name, to: box)
      return Gtk.Widget(box)
    }

    func updateGtkWidget(_: Gtk.Widget, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 0, proposal.height ?? 0)
    }
  }

  /// A `GtkListBox` in the `navigation-sidebar` style, as GNOME's Settings has.
  struct NativeNavigationList: GtkWidgetRepresentable {
    @MainActor
    final class Coordinator {
      var list: WidgetPointer?
      var shown: [NavigationLine] = []
      var rows: [WidgetPointer] = []
      /// The list is being changed from the model: what it says of it is not the user's.
      var applying = false
      /// When an arrow went down last: the page then follows the selection.
      var lastArrow: gint64 = 0

      /// Selects the row of the page shown.
      func select(_ page: String?) {
        guard let list,
          let index = shown.firstIndex(where: { $0.id == page && $0.symbol != nil })
        else { return }
        let row = rows[index].cast(GtkListBoxRow.self)
        guard gtk_list_box_get_selected_row(OpaquePointer(list)) != row else { return }
        applying = true
        gtk_list_box_select_row(OpaquePointer(list), row)
        applying = false
      }

      func line(of row: UnsafeMutablePointer<GtkListBoxRow>) -> NavigationLine? {
        let index = Int(gtk_list_box_row_get_index(row))
        return shown.indices.contains(index) ? shown[index] : nil
      }
    }

    /// What `row-activated` is given.
    @MainActor
    private final class Activation {
      let latest: Latest<NavigationContent>
      let coordinator: Coordinator

      init(latest: Latest<NavigationContent>, coordinator: Coordinator) {
        self.latest = latest
        self.coordinator = coordinator
      }

      func activated(_ row: UnsafeMutablePointer<GtkListBoxRow>) {
        guard let line = coordinator.line(of: row), line.symbol != nil else { return }
        latest.value.select(line.id)
      }
    }

    let latest: Latest<NavigationContent>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
      let coordinator = context.coordinator
      let list: WidgetPointer = gtk_list_box_new()
      coordinator.list = list
      NativeLook.add("navigation-sidebar", to: list)
      gtk_list_box_set_selection_mode(OpaquePointer(list), GTK_SELECTION_BROWSE)
      NativeAccessibility.setText(
        latest.value.name, GTK_ACCESSIBLE_PROPERTY_LABEL, of: list)
      GtkSignals.onVoid(UnsafeMutableRawPointer(list), "selected-rows-changed") {
        [latest, coordinator] in
        guard !coordinator.applying, let list = coordinator.list,
          let row = gtk_list_box_get_selected_row(OpaquePointer(list)),
          let line = coordinator.line(of: row), line.id != latest.value.selected
        else { return }
        if g_get_monotonic_time() - coordinator.lastArrow < 500_000 {
          latest.value.select(line.id)
        } else {
          // GTK also selects the row the focus comes to: at the window's opening, with Tab. The
          // page stays, unless this is a click, which activates the row once it has selected it.
          NativeHooks.afterDelay(seconds: 0.2) { coordinator.select(latest.value.selected) }
        }
      }
      // A click, Return or the space bar.
      gtk_list_box_set_activate_on_single_click(OpaquePointer(list), 1)
      let activated:
        @convention(c) (
          UnsafeMutableRawPointer?, UnsafeMutablePointer<GtkListBoxRow>?, UnsafeMutableRawPointer?
        ) -> Void = { _, row, data in
          guard let row, let data else { return }
          MainActor.assumeIsolated {
            Unmanaged<Activation>.fromOpaque(data).takeUnretainedValue().activated(row)
          }
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(list), "row-activated",
        unsafeBitCast(activated, to: GCallback.self),
        Unmanaged.passRetained(Activation(latest: latest, coordinator: coordinator)).toOpaque(),
        { data, _ in
          if let data { Unmanaged<AnyObject>.fromOpaque(data).release() }
        }, GConnectFlags(rawValue: 0))
      let keys: OpaquePointer = gtk_event_controller_key_new()
      gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
      GtkSignals.onKey(UnsafeMutableRawPointer(keys), "key-pressed") {
        [coordinator] key, _, _ in
        // Home, the arrows, the pages, End: 0xFF50 to 0xFF57, and the keypad's, 0xFF95 to 0xFF9C.
        if (0xFF50...0xFF57).contains(key) || (0xFF95...0xFF9C).contains(key) {
          coordinator.lastArrow = g_get_monotonic_time()
        }
        return false
      }
      gtk_widget_add_controller(list, keys)
      let scrolled: WidgetPointer = gtk_scrolled_window_new()
      gtk_scrolled_window_set_policy(
        OpaquePointer(scrolled), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
      gtk_scrolled_window_set_child(OpaquePointer(scrolled), list)
      return Gtk.Widget(scrolled)
    }

    func updateGtkWidget(_: Gtk.Widget, context: Context) {
      let coordinator = context.coordinator
      let content = latest.value
      guard let list = coordinator.list else { return }
      if coordinator.shown != content.lines {
        coordinator.applying = true
        defer { coordinator.applying = false }
        for row in coordinator.rows { gtk_list_box_remove(OpaquePointer(list), row) }
        coordinator.shown = content.lines
        coordinator.rows = content.lines.map(Self.row)
        for row in coordinator.rows { gtk_list_box_append(OpaquePointer(list), row) }
      }
      coordinator.select(content.selected)
    }

    private static func row(_ line: NavigationLine) -> WidgetPointer {
      let row: WidgetPointer = gtk_list_box_row_new()
      let box: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)
      let title: WidgetPointer = gtk_label_new(line.title)
      gtk_label_set_xalign(OpaquePointer(title), 0)
      gtk_label_set_ellipsize(OpaquePointer(title), PANGO_ELLIPSIZE_END)
      if let symbol = line.symbol {
        gtk_box_append(box.cast(GtkBox.self), NativeLook.image(symbol))
      } else {
        NativeLook.add("polyvibe-header", to: row)
        for name in ["caption", "dim-label", "heading"] { NativeLook.add(name, to: title) }
        gtk_list_box_row_set_selectable(row.cast(GtkListBoxRow.self), 0)
        gtk_list_box_row_set_activatable(row.cast(GtkListBoxRow.self), 0)
        gtk_widget_set_focusable(row, 0)
      }
      gtk_box_append(box.cast(GtkBox.self), title)
      gtk_list_box_row_set_child(row.cast(GtkListBoxRow.self), box)
      NativeAccessibility.setLabel(line.title, of: row)
      return row
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, gtkWidget _: Gtk.Widget, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? Double(Look.settingsSidebarWidth), proposal.height ?? 400)
    }
  }
#endif
