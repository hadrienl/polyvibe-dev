#if os(Linux)
  import CGtk
  import Foundation
  import Gtk
  import VibePersistence

  /// The main window's size, kept between launches (#493). GTK 4 gives an application no way to
  /// place its window, under Wayland as under X11: the compositor or the window manager places it.
  /// What is kept is GTK's default size — the window's size when it is not maximized, which GTK
  /// keeps up to date as the window is resized — and whether it is maximized, as GNOME's own
  /// applications keep them.
  @MainActor
  enum WindowPlacement {
    static func restore(_ frame: WindowFrame?, on window: NativeWindow) {
      guard let frame else { return }
      let pointer = gtkWindow(window)
      gtk_window_set_default_size(pointer, gint(frame.width), gint(frame.height))
      if frame.isMaximized { gtk_window_maximize(pointer) }
    }

    static func current(of window: NativeWindow) -> WindowFrame? {
      let pointer = gtkWindow(window)
      var width: gint = 0
      var height: gint = 0
      gtk_window_get_default_size(pointer, &width, &height)
      if width <= 0 || height <= 0 {
        width = gtk_widget_get_width(window.widgetPointer)
        height = gtk_widget_get_height(window.widgetPointer)
      }
      return WindowFrame(
        width: Int(width), height: Int(height),
        isMaximized: gtk_window_is_maximized(pointer) != 0)
    }

    /// Holds the window's closing back (`close-request` answers `TRUE`) and calls `closing` with
    /// its size while it is still there: the application quits once its models have stopped, and
    /// ends the process itself.
    static func interceptClose(
      of window: NativeWindow, _ closing: @escaping @MainActor (WindowFrame?) -> Void
    ) {
      let handler = GtkSignalAction {
        closing(current(of: window))
      }
      let box = Unmanaged.passRetained(handler).toOpaque()
      let closing: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> gboolean =
        { _, data in
          guard let data else { return 0 }
          let handler = Unmanaged<GtkSignalAction>.fromOpaque(data).takeUnretainedValue()
          MainActor.assumeIsolated { handler.call() }
          return 1
        }
      g_signal_connect_data(
        UnsafeMutableRawPointer(window.widgetPointer), "close-request",
        unsafeBitCast(closing, to: GCallback.self), box,
        { data, _ in
          if let data { Unmanaged<GtkSignalAction>.fromOpaque(data).release() }
        },
        GConnectFlags(0))
    }

    /// The size the scene opens the window at: the one kept, which GTK takes before the window is
    /// shown.
    static func defaultSize(restoring frame: WindowFrame?) -> (width: Int, height: Int)? {
      frame.map { ($0.width, $0.height) }
    }

    private static func gtkWindow(_ window: NativeWindow) -> UnsafeMutablePointer<GtkWindow> {
      UnsafeMutableRawPointer(window.widgetPointer).assumingMemoryBound(to: GtkWindow.self)
    }
  }

  /// What a signal's C callback calls back into, on the main thread where GTK emits it.
  final class GtkSignalAction {
    private let action: @MainActor () -> Void

    init(_ action: @escaping @MainActor () -> Void) {
      self.action = action
    }

    @MainActor func call() {
      action()
    }
  }
#endif
