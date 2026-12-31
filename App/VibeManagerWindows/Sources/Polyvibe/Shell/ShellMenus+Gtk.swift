#if os(Linux)
  import CGtk
  import CTerminalAccessible
  import Foundation
  import Gtk
  import VibeDesktopComposition
  import VibePresentation

  /// The menus of the window on Linux (#493), as GNOME's applications have them: a main menu
  /// button at the end of the header bar (F10 opens it), the menus of `DesktopMenus` as its
  /// submenus. Each item is an action of the application (`app.<id>`), whose shortcut GTK runs from
  /// anywhere in the window and writes beside the item.
  @MainActor
  enum ShellMenusGtk {
    static func install(on window: NativeWindow, menus: ShellMenus) {
      let gtkWindow = UnsafeMutableRawPointer(window.widgetPointer)
        .assumingMemoryBound(to: GtkWindow.self)
      guard let application = gtk_window_get_application(gtkWindow),
        let header = gtk_window_get_titlebar(gtkWindow),
        let button = gtk_menu_button_new()
      else { return }
      gtk_menu_button_set_icon_name(OpaquePointer(button), "open-menu-symbolic")
      gtk_menu_button_set_primary(OpaquePointer(button), 1)
      gtk_widget_set_tooltip_text(button, DesktopMenus.mainMenuTitle)
      // A button with an icon only: its name, for Orca, is the menu's.
      polyvibe_widget_set_accessible_label(
        UnsafeMutableRawPointer(button), DesktopMenus.mainMenuTitle)
      gtk_header_bar_pack_end(OpaquePointer(header), button)
      let state = MenuState(application: application, button: button, menus: menus)
      menus.render("gtk") { items in state.build(items) }
    }

    /// Names the sidebar's button for what it does now.
    private static var sidebarTitle: ModelWatch<Bool>?
    private static var webView: WebViewButton?
    private static var aside: AsideButton?
    private static var quotas: QuotasButton?
    private static var requests: RequestsButton?

    /// The window's own buttons, in its header bar as GNOME's applications have them (#881): the
    /// sidebar, the requests it hides while it is folded (#922) and what opens a session at the
    /// start, every account's quotas (#920), the aside (#921), the web view's (#918) and the settings
    /// beside the main menu.
    static func installTools(on window: NativeWindow, shell: Shell) {
      let gtkWindow = UnsafeMutableRawPointer(window.widgetPointer)
        .assumingMemoryBound(to: GtkWindow.self)
      guard let header = gtk_window_get_titlebar(gtkWindow) else { return }
      let model = shell.environment.appModel
      let column = shell.sidebarColumn
      let toggle = NativeLook.toolButton(
        .sidebar, title: DesktopMenus.sidebarTitle(isShown: column.isShown)
      ) { column.toggle() }
      gtk_header_bar_pack_start(OpaquePointer(header), toggle)
      sidebarTitle = ModelWatch({ column.isShown }) { isShown in
        let title = DesktopMenus.sidebarTitle(isShown: isShown)
        gtk_widget_set_tooltip_text(toggle, title)
        NativeAccessibility.setLabel(title, of: toggle)
      }
      let waiting = RequestsButton(model: model)
      requests = waiting
      gtk_header_bar_pack_start(OpaquePointer(header), waiting.button.widgetPointer)
      gtk_header_bar_pack_start(
        OpaquePointer(header),
        NativeLook.toolButton(.add, title: CreationWording.newSession) {
          model.beginNewSession()
        })
      // In the title's place, which only repeated the application's name: the window keeps its own.
      gtk_header_bar_set_title_widget(OpaquePointer(header), quickOpen { model.presentQuickOpen() })
      gtk_header_bar_pack_end(
        OpaquePointer(header),
        NativeLook.toolButton(.settings, title: SettingsForm.windowTitle.string) {
          [weak shell] in shell?.openSettings?()
        })
      if shell.web != nil {
        let button = WebViewButton.make(shell: shell)
        webView = button
        gtk_header_bar_pack_end(OpaquePointer(header), button.button.widgetPointer)
      }
      let asideButton = AsideButton(screen: shell.aside)
      aside = asideButton
      gtk_header_bar_pack_end(OpaquePointer(header), asideButton.button.widgetPointer)
      if let button = QuotasButton.make(model: model) {
        quotas = button
        gtk_header_bar_pack_end(OpaquePointer(header), button.button.widgetPointer)
      }
    }
  }

  extension ShellMenusGtk {
    /// Open Quickly, in words with its keys, as on Windows: a magnifier alone read as the one of
    /// the sidebar's search.
    fileprivate static func quickOpen(_ open: @escaping @MainActor () -> Void) -> WidgetPointer {
      let button: WidgetPointer = gtk_button_new()
      let row: WidgetPointer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)
      let words: WidgetPointer = gtk_label_new(QuickOpenForm.title)
      gtk_label_set_xalign(OpaquePointer(words), 0)
      gtk_label_set_ellipsize(OpaquePointer(words), PANGO_ELLIPSIZE_END)
      gtk_widget_set_hexpand(words, 1)
      let keys: WidgetPointer = gtk_label_new(DesktopShortcut.command("p").description)
      for label in [words, keys] { NativeLook.add("dim-label", to: label) }
      NativeLook.add("caption", to: keys)
      gtk_box_append(row.cast(GtkBox.self), words)
      gtk_box_append(row.cast(GtkBox.self), keys)
      gtk_button_set_child(button.cast(GtkButton.self), row)
      gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
      // Its words fill it: the header bar would stretch it over its whole width with them.
      gtk_widget_set_hexpand(button, 0)
      NativeLook.add("polyvibe-quick-open", to: button)
      NativeAccessibility.setLabel(QuickOpenForm.title, of: button)
      GtkSignals.onVoid(UnsafeMutableRawPointer(button), "clicked", open)
      return button
    }
  }

  /// The actions added for the menus last built, taken away when they are built again.
  @MainActor
  private final class MenuState {
    let application: UnsafeMutablePointer<GtkApplication>
    let button: UnsafeMutablePointer<GtkWidget>
    let menus: ShellMenus
    private var actionNames: [String] = []
    private var outline: [DesktopMenuItem]?

    init(
      application: UnsafeMutablePointer<GtkApplication>, button: UnsafeMutablePointer<GtkWidget>,
      menus: ShellMenus
    ) {
      self.application = application
      self.button = button
      self.menus = menus
    }

    func build(_ items: [DesktopMenuItem]) {
      // The same menus, enabled or checked otherwise: their actions are updated, and a menu open
      // stays open.
      let outline = items.map(\.outline)
      if outline == self.outline {
        update(items)
        return
      }
      self.outline = outline
      for name in actionNames {
        g_action_map_remove_action(OpaquePointer(application), name)
        setAccelerators([], for: name)
      }
      actionNames = []
      let menu = g_menu_new()
      for item in items {
        let content = section(item.children)
        g_menu_append_submenu(menu, label(item.title), UnsafeMutablePointer(content))
        g_object_unref(UnsafeMutableRawPointer(content))
      }
      gtk_menu_button_set_menu_model(OpaquePointer(button), UnsafeMutablePointer(menu))
      g_object_unref(UnsafeMutableRawPointer(menu))
    }

    private func update(_ items: [DesktopMenuItem]) {
      for item in items {
        switch item.kind {
        case .submenu(let children):
          update(children)
        case .action, .toggle:
          guard let action = g_action_map_lookup_action(OpaquePointer(application), item.id)
          else { continue }
          g_simple_action_set_enabled(action, item.isEnabled ? 1 : 0)
          if case .toggle(let isOn) = item.kind {
            g_simple_action_set_state(action, g_variant_new_boolean(isOn ? 1 : 0))
          }
        case .separator:
          break
        }
      }
    }

    /// A menu's items, its separators as GTK draws them: sections.
    private func section(_ items: [DesktopMenuItem]) -> OpaquePointer? {
      let menu = g_menu_new()
      var current = g_menu_new()
      var sections: [OpaquePointer?] = []
      for item in items {
        switch item.kind {
        case .separator:
          sections.append(current)
          current = g_menu_new()
        case .submenu(let children):
          let content = section(children)
          g_menu_append_submenu(current, label(item.title), UnsafeMutablePointer(content))
          g_object_unref(UnsafeMutableRawPointer(content))
        case .action, .toggle:
          addAction(item)
          g_menu_append(current, label(item.title), "app.\(item.id)")
        }
      }
      sections.append(current)
      for section in sections {
        g_menu_append_section(menu, nil, UnsafeMutablePointer(section))
        g_object_unref(UnsafeMutableRawPointer(section))
      }
      return menu
    }

    private func addAction(_ item: DesktopMenuItem) {
      let action: OpaquePointer?
      if case .toggle(let isOn) = item.kind {
        action = g_simple_action_new_stateful(item.id, nil, g_variant_new_boolean(isOn ? 1 : 0))
      } else {
        action = g_simple_action_new(item.id, nil)
      }
      guard let action else { return }
      g_simple_action_set_enabled(action, item.isEnabled ? 1 : 0)
      let id = item.id
      let handler = GtkSignalAction { [menus] in menus.perform(id) }
      let activate:
        @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeMutableRawPointer?) -> Void = {
          _, _, data in
          guard let data else { return }
          let handler = Unmanaged<GtkSignalAction>.fromOpaque(data).takeUnretainedValue()
          MainActor.assumeIsolated { handler.call() }
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(action), "activate", unsafeBitCast(activate, to: GCallback.self),
        Unmanaged.passRetained(handler).toOpaque(),
        { data, _ in
          if let data { Unmanaged<GtkSignalAction>.fromOpaque(data).release() }
        },
        GConnectFlags(0))
      g_action_map_add_action(OpaquePointer(application), action)
      g_object_unref(UnsafeMutableRawPointer(action))
      actionNames.append(id)
      // A web view's shortcut is the web view's, registered with it (#506): written, not taken here.
      if let shortcut = item.shortcut, shortcut.scope == .window {
        var accelerators = [shortcut.gtkAccelerator]
        // `Ctrl+=` also as `Ctrl++`, as GNOME's applications zoom.
        if shortcut.key == .character("="), shortcut.modifiers == .control {
          accelerators.append(DesktopShortcut(.character("+"), shortcut.modifiers).gtkAccelerator)
        }
        if let shifted = Self.shifted(shortcut) { accelerators.append(shifted) }
        setAccelerators(accelerators, for: id)
      }
    }

    /// With Shift, a digit's or a sign's key is another character, which is the one GTK compares:
    /// `Alt+Shift+0` comes as `Alt+)` from an American keyboard, and only that name is recognised.
    private static func shifted(_ shortcut: DesktopShortcut) -> String? {
      guard shortcut.modifiers.contains(.shift), case .character(let character) = shortcut.key,
        !character.isLetter, let scalar = character.unicodeScalars.first,
        let display = gdk_display_get_default()
      else { return nil }
      var keys: UnsafeMutablePointer<GdkKeymapKey>?
      var count: gint = 0
      guard
        gdk_display_map_keyval(display, gdk_unicode_to_keyval(scalar.value), &keys, &count) != 0,
        let keys
      else { return nil }
      defer { g_free(keys) }
      var keyval: guint = 0
      guard count > 0,
        gdk_display_translate_key(
          display, keys[0].keycode, GDK_SHIFT_MASK, keys[0].group, &keyval, nil, nil, nil) != 0,
        let name = gdk_keyval_name(keyval)
      else { return nil }
      var accelerator = ""
      if shortcut.modifiers.contains(.control) { accelerator += "<Control>" }
      if shortcut.modifiers.contains(.alt) { accelerator += "<Alt>" }
      return accelerator + "<Shift>" + String(cString: name)
    }

    private func setAccelerators(_ accelerators: [String], for id: String) {
      let strings = accelerators.map { strdup($0) }
      defer { strings.forEach { free($0) } }
      var pointers = strings.map { UnsafePointer($0) } + [nil]
      pointers.withUnsafeMutableBufferPointer { buffer in
        gtk_application_set_accels_for_action(application, "app.\(id)", buffer.baseAddress)
      }
    }

    /// A label as GMenu reads it: `_` marks a mnemonic, `__` writes one.
    private func label(_ title: String) -> String {
      title.replacingOccurrences(of: "_", with: "__")
    }
  }
#endif
