#if os(Linux)
  import CGtk
  import Foundation
  import Gtk

  /// The window comes forward when the application is launched again (#493): the second launch
  /// hands its activation to this one over the session bus (`SingleInstance`), and GTK emits
  /// `activate` again, having taken the launch's activation token. SwiftCrossUI opens its window on
  /// the first `activate` only; this presents it on each.
  @MainActor
  enum WindowActivation {
    static func presentOnActivation(
      of window: NativeWindow, _ activated: @escaping @MainActor () -> Void
    ) {
      let pointer = UnsafeMutableRawPointer(window.widgetPointer)
        .assumingMemoryBound(to: GtkWindow.self)
      guard let application = gtk_window_get_application(pointer) else { return }
      let action = GtkSignalAction {
        gtk_window_present(pointer)
        activated()
      }
      let box = Unmanaged.passRetained(action).toOpaque()
      let activate: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = {
        _, data in
        guard let data else { return }
        let action = Unmanaged<GtkSignalAction>.fromOpaque(data).takeUnretainedValue()
        MainActor.assumeIsolated { action.call() }
      }
      g_signal_connect_data(
        UnsafeMutableRawPointer(application), "activate",
        unsafeBitCast(activate, to: GCallback.self), box,
        { data, _ in
          if let data { Unmanaged<GtkSignalAction>.fromOpaque(data).release() }
        },
        GConnectFlags(0))
    }
  }
#endif
