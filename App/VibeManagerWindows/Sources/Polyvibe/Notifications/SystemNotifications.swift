#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    import CSystemNotification
    import WinUIBackend
  #else
    import CNotificationsGtk
    import Gtk
  #endif

  /// The notifications of the system, and the number on the application's icon (#508): Windows'
  /// toasts and the taskbar, GNotification and the desktop's dock. Started with the window, whose
  /// thread and messages both need.
  @MainActor
  final class SystemNotifications: DesktopNotificationCenter {
    /// The one the system's callbacks, which are C functions, answer to.
    private static weak var current: SystemNotifications?

    var answered: (@MainActor (String, DesktopNotification.Action) -> Void)?
    private var isStarted = false
    private var badge = 0
    #if os(Windows)
      private var window: NativeWindow?
    #else
      /// Until the desktop says otherwise: an entity shown is better than a command hidden.
      private var readsMarkup = true
    #endif

    func start(in window: NativeWindow) {
      guard !isStarted else { return }
      Self.current = self
      #if os(Windows)
        self.window = window
        let identifier = DesktopEnvironment.applicationIdentifier()
        let icon = Self.icon
        isStarted = Wide.with([
          identifier, "Polyvibe", icon ?? "", DesktopNotification.activator(for: identifier),
        ]) { texts in
          polyvibe_toasts_start(texts[0], texts[1], icon == nil ? nil : texts[2], texts[3]) {
            guard let arguments = $0 else { return }
            let text = String(decodingCString: arguments, as: UTF16.self)
            MainActor.assumeIsolated {
              guard let answer = DesktopNotification.answer(from: text) else { return }
              SystemNotifications.current?.answered?(answer.token, answer.action)
            }
          }
        }
        if !isStarted {
          Shell.shared.environment.diagnostics.record(
            .lifecycle, .error, "notifications.unavailable")
        }
      #else
        isStarted = true
        polyvibe_notifications_start(UnsafeMutableRawPointer(window.widgetPointer)) {
          token, action in
          guard let token, let action = action.flatMap({ String(validatingCString: $0) }) else {
            return
          }
          let name = String(cString: token)
          MainActor.assumeIsolated {
            guard let action = DesktopNotification.Action(rawValue: action) else { return }
            SystemNotifications.current?.answered?(name, action)
          }
        }
      #endif
      if badge > 0 { showBadge() }
    }

    func setBadge(_ count: Int?) {
      let count = count ?? 0
      guard count != badge else { return }
      badge = count
      showBadge()
    }

    #if os(Windows)
      /// Beside the executable, where the package puts it.
      private static var icon: String? {
        let file = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
          .appendingPathComponent("Polyvibe.png")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
      }

      let playsSystemSound = true

      func show(_ notification: DesktopNotification) {
        guard isStarted else { return }
        Wide.with([notification.token, notification.toast]) { texts in
          if notification.onlyReplaces, !polyvibe_toast_is_shown(texts[0]) { return }
          if !polyvibe_toast_show(texts[0], texts[1], notification.onlyReplaces) {
            Shell.shared.environment.diagnostics.record(
              .lifecycle, .error, "notifications.refused")
          }
        }
      }

      func withdraw(_ tokens: [String]) {
        guard isStarted else { return }
        for token in tokens { Wide.with([token]) { polyvibe_toast_withdraw($0[0]) } }
      }

      func isAllowed() async -> Bool? {
        let answer = polyvibe_toasts_allowed()
        return answer < 0 ? nil : answer == 1
      }

      func quiet() async -> DesktopQuiet {
        switch polyvibe_toasts_quiet() {
        case 0: .audible
        case 1: .quiet
        default: .unknown
        }
      }

      func isLocked() async -> Bool { polyvibe_session_locked() }

      func close() {
        guard isStarted else { return }
        // A copy on a folder of its own leaves nothing of itself in the user's registry.
        polyvibe_toasts_close(
          DesktopEnvironment.applicationIdentifier() != DesktopEnvironment.applicationIdentifier)
      }

      private func showBadge() {
        guard let handle = window?.getHWND() else { return }
        Wide.with([badge > 0 ? RequestWording.waiting(badge) : ""]) {
          polyvibe_badge_set(UnsafeMutableRawPointer(handle), Int32(badge), $0[0])
        }
      }
    #else
      /// The desktop plays none with a GNotification: the application does.
      let playsSystemSound = false

      func show(_ notification: DesktopNotification) {
        // Whether one is still there is not known, and one dismissed must not come back: a session
        // renamed keeps its former name in the notification it has.
        guard isStarted, !notification.onlyReplaces else { return }
        let actions = notification.buttons.map { strdup($0.action.rawValue) }
        let labels = notification.buttons.map { strdup($0.title) }
        defer { for text in actions + labels { free(text) } }
        polyvibe_notification_show(
          notification.token, notification.title,
          readsMarkup ? notification.markupBody : notification.body,
          actions.map { UnsafePointer($0) }, labels.map { UnsafePointer($0) }, Int32(actions.count))
      }

      func withdraw(_ tokens: [String]) {
        guard isStarted else { return }
        for token in tokens { polyvibe_notification_withdraw(token) }
      }

      func isAllowed() async -> Bool? {
        // Asked before each notification, as the service may have changed.
        readsMarkup = await Task.detached { polyvibe_notifications_read_markup() != 0 }.value
        let answer = polyvibe_notifications_allowed()
        return answer < 0 ? nil : answer == 1
      }

      func quiet() async -> DesktopQuiet {
        await Task.detached { polyvibe_notifications_quiet() != 0 }.value ? .quiet : .audible
      }

      func isLocked() async -> Bool {
        await Task.detached { polyvibe_session_locked() != 0 }.value
      }

      func close() { polyvibe_notifications_flush() }

      private func showBadge() {
        guard isStarted else { return }
        polyvibe_badge_set(Int32(badge))
      }
    #endif
  }

  #if os(Windows)
    /// Texts as Windows reads them, for the time of a call.
    enum Wide {
      static func with<Result>(
        _ texts: [String], _ body: ([UnsafePointer<UInt16>]) -> Result
      ) -> Result {
        let buffers = texts.map { text in
          let units = Array(text.utf16) + [0]
          let buffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: units.count)
          _ = buffer.initialize(from: units)
          return buffer
        }
        defer { for buffer in buffers { buffer.deallocate() } }
        return body(buffers.compactMap { $0.baseAddress.map { UnsafePointer($0) } })
      }
    }
  #endif
#endif
