#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition

  #if os(Windows)
    import WinSDK
  #elseif os(Linux)
    import CGtk
  #endif

  /// What the window gives the models (`DesktopHooks`), as far as the shell can give it yet: a link
  /// opens in the default browser. The rest comes with the parts that need it.
  enum ShellHooks {
    static func make() -> DesktopHooks {
      var hooks = DesktopHooks()
      hooks.openURL = { url in open(url) }
      hooks.copy = { WebClipboard.copy($0) }
      return hooks
    }

    private static func open(_ url: URL) {
      #if os(Windows)
        url.absoluteString.withCString(encodedAs: UTF16.self) { address in
          "open".withCString(encodedAs: UTF16.self) { verb in
            _ = ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
          }
        }
      #elseif os(Linux)
        // The display's launch context hands the browser an activation token: under Wayland, a
        // browser already open comes forward instead of opening behind the window.
        let context = gdk_display_get_default().flatMap { gdk_display_get_app_launch_context($0) }
        g_app_info_launch_default_for_uri(
          url.absoluteString, context.map { UnsafeMutablePointer<GAppLaunchContext>($0) }, nil)
        if let context { g_object_unref(UnsafeMutableRawPointer(context)) }
      #endif
    }
  }
#endif
