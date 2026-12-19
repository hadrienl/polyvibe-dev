#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Linux)
    import CGtk
    import Gtk

    /// The pinned backend opens the Location portal for Settings. Use the actual Settings
    /// interface here, without changing the dependency or inferring appearance from a GTK theme.
    @MainActor
    final class DesktopAppearance: SwiftCrossUI.ObservableObject {
      static let shared = DesktopAppearance()
      @SwiftCrossUI.Published private(set) var scheme: ColorScheme = .light
      private var proxy: UnsafeMutablePointer<GDBusProxy>?

      private init() {
        proxy = g_dbus_proxy_new_for_bus_sync(
          G_BUS_TYPE_SESSION, GDBusProxyFlags(rawValue: 0), nil,
          "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
          "org.freedesktop.portal.Settings", nil, nil)
        guard let proxy else { return }
        if let arguments = GVariant.parse("('org.freedesktop.appearance', 'color-scheme')"),
          let result = g_dbus_proxy_call_sync(
            proxy, "Read", arguments.pointer, GDBusCallFlags(rawValue: 0), 1000, nil, nil)
        {
          if let child = g_variant_get_child_value(result, 0) {
            if let value = Self.number(child) { apply(value) }
            g_variant_unref(child)
          }
          g_variant_unref(result)
        }
        let callback:
          @convention(c) (
            OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, OpaquePointer?,
            UnsafeMutableRawPointer?
          ) -> Void = { _, _, signal, parameters, _ in
            guard let signal, String(cString: signal) == "SettingChanged",
              let parameters, let values = GVariant(parameters),
              values.child(0)?.string() == "org.freedesktop.appearance",
              values.child(1)?.string() == "color-scheme",
              let raw = values.child(2), let value = DesktopAppearance.number(raw.pointer)
            else { return }
            Task { @MainActor in DesktopAppearance.shared.apply(value) }
          }
        g_signal_connect_data(
          proxy, "g-signal", unsafeBitCast(callback, to: GCallback.self), nil, nil,
          GConnectFlags(rawValue: 0))
      }

      /// Portals have returned both a variant of uint32 and a variant of variant of uint32.
      nonisolated private static func number(_ value: OpaquePointer) -> UInt32? {
        let type = String(cString: g_variant_get_type_string(value))
        if type == "u" { return g_variant_get_uint32(value) }
        guard type == "v", let inner = g_variant_get_variant(value) else { return nil }
        defer { g_variant_unref(inner) }
        return number(inner)
      }

      private func apply(_ value: UInt32) {
        scheme = value == 1 ? .dark : .light
        // Native controls must agree with the environment used for text and adaptive colours.
        guard let settings = gtk_settings_get_default() else { return }
        var dark = GValue()
        g_value_init(&dark, Bool.type)
        g_value_set_boolean(&dark, value == 1 ? 1 : 0)
        g_object_set_property(
          UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self),
          "gtk-application-prefer-dark-theme", &dark)
        g_value_unset(&dark)
      }
    }
  #endif

  /// Apply the portal value to both windows; Windows keeps WinUIBackend's UISettings observer.
  struct DesktopAppearanceRoot<Content: View>: View {
    let content: Content
    #if os(Linux)
      @State private var appearance = DesktopAppearance.shared
    #endif

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
      #if os(Linux)
        content.environment(\.colorScheme, appearance.scheme)
      #else
        content
      #endif
    }
  }
#endif
