#if os(Linux) || os(Windows)
  import Foundation

  #if os(Windows)
    import CSystemNotification
    import WinSDK
  #else
    import CGtk
  #endif

  /// A notification of the system, for what ends while the user is elsewhere (#511): a speech model
  /// downloaded. Not shown while Polyvibe is in front, whose window says it. The agents' requests
  /// have theirs with #510.
  @MainActor
  enum SystemNotification {
    static func post(title: String, text: String) {
      guard !isInFront else { return }
      #if os(Windows)
        title.withCString(encodedAs: UTF16.self) { title in
          text.withCString(encodedAs: UTF16.self) { text in polyvibe_notify(title, text) }
        }
      #else
        guard let application = g_application_get_default(),
          let notification = g_notification_new(title)
        else { return }
        g_notification_set_body(notification, text)
        g_application_send_notification(application, "speech-model", notification)
        g_object_unref(UnsafeMutableRawPointer(notification))
      #endif
    }

    private static var isInFront: Bool {
      #if os(Windows)
        var process: DWORD = 0
        GetWindowThreadProcessId(GetForegroundWindow(), &process)
        return process == GetCurrentProcessId()
      #else
        guard let application = g_application_get_default() else { return false }
        let window = gtk_application_get_active_window(
          UnsafeMutableRawPointer(application).assumingMemoryBound(to: GtkApplication.self))
        return window.map { gtk_window_is_active($0) != 0 } ?? false
      #endif
    }
  }
#endif
