#if os(Linux) || os(Windows)
  import VibeDesktopComposition

  #if os(Linux)
    import CGtk
    import Gtk
    import SwiftCrossUI

    /// The pinned backend opens the Location portal for Settings. Use the actual Settings
    /// interface here, without changing the dependency or inferring appearance from a GTK theme.
    @MainActor
    final class DesktopAppearance: SwiftCrossUI.ObservableObject {
      nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
      static let shared = DesktopAppearance()
      private(set) var scheme: ColorScheme = .light { didSet { didChange.send() } }
      private var proxy: UnsafeMutablePointer<GDBusProxy>?
      /// The portal's `color-scheme`; `nil` without a portal that tells it.
      private var portalScheme: UInt32?
      /// The portal's `contrast`; `nil` for one that does not know it.
      private var contrast: UInt32?
      /// The look of the windows (`GnomeStyle`) and of the labels the application makes itself.
      private var provider: UnsafeMutablePointer<GtkCssProvider>?

      private init() {
        proxy = g_dbus_proxy_new_for_bus_sync(
          G_BUS_TYPE_SESSION, GDBusProxyFlags(rawValue: 0), nil,
          "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
          "org.freedesktop.portal.Settings", nil, nil)
        contrast = read("contrast")
        portalScheme = read("color-scheme")
        apply()
        followSettings()
        guard let proxy else { return }
        let callback:
          @convention(c) (
            OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, OpaquePointer?,
            UnsafeMutableRawPointer?
          ) -> Void = { _, _, signal, parameters, _ in
            guard let signal, String(cString: signal) == "SettingChanged",
              let parameters, let values = GVariant(parameters),
              values.child(0)?.string() == "org.freedesktop.appearance",
              let key = values.child(1)?.string(),
              let raw = values.child(2), let value = DesktopAppearance.number(raw.pointer)
            else { return }
            Task { @MainActor in DesktopAppearance.shared.changed(key, to: value) }
          }
        g_signal_connect_data(
          proxy, "g-signal", unsafeBitCast(callback, to: GCallback.self), nil, nil,
          GConnectFlags(rawValue: 0))
      }

      private func read(_ key: String) -> UInt32? {
        guard let proxy,
          let arguments = GVariant.parse("('org.freedesktop.appearance', '\(key)')"),
          let result = g_dbus_proxy_call_sync(
            proxy, "Read", arguments.pointer, GDBusCallFlags(rawValue: 0), 1000, nil, nil)
        else { return nil }
        defer { g_variant_unref(result) }
        guard let child = g_variant_get_child_value(result, 0) else { return nil }
        defer { g_variant_unref(child) }
        return Self.number(child)
      }

      /// Portals have returned both a variant of uint32 and a variant of variant of uint32.
      nonisolated private static func number(_ value: OpaquePointer) -> UInt32? {
        let type = String(cString: g_variant_get_type_string(value))
        if type == "u" { return g_variant_get_uint32(value) }
        guard type == "v", let inner = g_variant_get_variant(value) else { return nil }
        defer { g_variant_unref(inner) }
        return number(inner)
      }

      private func changed(_ key: String, to value: UInt32) {
        switch key {
        case "color-scheme":
          portalScheme = value
          apply()
        case "contrast":
          contrast = value
          settingsChanged()
        default: break
        }
      }

      private func apply() {
        // Native controls must agree with the environment used for text and adaptive colours. A
        // desktop without a portal keeps the preference it gave GTK.
        if let value = portalScheme, let settings = gtk_settings_get_default() {
          var dark = GValue()
          g_value_init(&dark, Bool.type)
          g_value_set_boolean(&dark, value == 1 ? 1 : 0)
          g_object_set_property(
            UnsafeMutableRawPointer(settings).assumingMemoryBound(to: CGtk.GObject.self),
            "gtk-application-prefer-dark-theme", &dark)
          g_value_unset(&dark)
        }
        settingsChanged()
      }

      // MARK: - Contrast and text size (#500)

      /// GTK's own settings: its theme, `HighContrast` when GNOME's high contrast is on, and the
      /// dots per inch of the text, which GNOME's larger text raises.
      private func followSettings() {
        guard let settings = gtk_settings_get_default() else { return }
        for property in ["gtk-theme-name", "gtk-xft-dpi"] {
          Signal.onNotify(UnsafeMutableRawPointer(settings), property) {
            DesktopAppearance.shared.settingsChanged()
          }
        }
      }

      private func settingsChanged() {
        let settings = gtk_settings_get_default().map {
          UnsafeMutableRawPointer($0).assumingMemoryBound(to: CGtk.GObject.self)
        }
        var theme: String?
        var prefersDark = false
        var dpi = -1
        if let settings {
          var name = GValue()
          g_value_init(&name, GType(16 << 2))  // G_TYPE_STRING
          g_object_get_property(settings, "gtk-theme-name", &name)
          theme = g_value_get_string(&name).map { String(cString: $0) }
          g_value_unset(&name)
          var dark = GValue()
          g_value_init(&dark, Bool.type)
          g_object_get_property(settings, "gtk-application-prefer-dark-theme", &dark)
          prefersDark = g_value_get_boolean(&dark) != 0
          g_value_unset(&dark)
          var number = GValue()
          g_value_init(&number, GType(6 << 2))  // G_TYPE_INT
          g_object_get_property(settings, "gtk-xft-dpi", &number)
          dpi = Int(g_value_get_int(&number))
          g_value_unset(&number)
        }
        let isDark = DesktopDisplay.isDark(
          portal: portalScheme, prefersDark: prefersDark, themeName: theme)
        let shown: ColorScheme = isDark ? .dark : .light
        if scheme != shown { scheme = shown }
        let display = DesktopDisplay.shared
        display.update(
          increasedContrast: DesktopDisplay.asksForContrast(portal: contrast, themeName: theme),
          textScale: DesktopDisplay.textScale(xftDPI: dpi))
        style(isDark: isDark, increasedContrast: display.increasedContrast)
        followers.removeAll { !$0(isDark) }
      }

      /// What the style sheet does not reach, painted again with it; until `follow` says that what it
      /// paints is gone.
      func onStyle(_ follow: @escaping @MainActor (_ isDark: Bool) -> Bool) {
        followers.append(follow)
      }
      private var followers: [@MainActor (Bool) -> Bool] = []

      private func style(isDark: Bool, increasedContrast: Bool) {
        guard let screen = gdk_display_get_default() else { return }
        if provider == nil, let made = gtk_css_provider_new() {
          provider = made
          gtk_style_context_add_provider_for_display(
            screen, OpaquePointer(made),
            // Over SwiftCrossUI's own rules, one provider per widget at the application's level:
            // they paint every button a flat grey (#881).
            guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)
        }
        guard let provider else { return }
        gtk_css_provider_load_from_data(
          provider,
          DesktopPalette.styleSheet(isDark: isDark, increasedContrast: increasedContrast), -1)
      }
    }
  #else
    import UWP
    import WinSDK

    /// Windows' contrast themes and text size, read when it says its colours changed (#500).
    @MainActor
    final class DesktopAppearance {
      static let shared = DesktopAppearance()
      private let settings = UWP.UISettings()

      private init() {
        refresh()
        settings.colorValuesChanged.addHandler { _, _ in
          Task { @MainActor in DesktopAppearance.shared.refresh() }
        }
        settings.textScaleFactorChanged.addHandler { _, _ in
          Task { @MainActor in DesktopAppearance.shared.refresh() }
        }
      }

      private func refresh() {
        var contrast = HIGHCONTRASTW()
        let size = UINT(MemoryLayout<HIGHCONTRASTW>.size)
        contrast.cbSize = size
        let isRead = SystemParametersInfoW(UINT(SPI_GETHIGHCONTRAST), size, &contrast, 0)
        DesktopDisplay.shared.update(
          increasedContrast: isRead && contrast.dwFlags & DWORD(HCF_HIGHCONTRASTON) != 0,
          textScale: settings.textScaleFactor)
      }
    }
  #endif
#endif
