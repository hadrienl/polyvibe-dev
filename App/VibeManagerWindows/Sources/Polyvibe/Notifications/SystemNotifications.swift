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
      /// Waits for Windows' notification service, while it does not answer (#839).
      private var waiting: Task<Void, Never>?
      /// What it could not take away: a request answered must not keep its buttons.
      private var unwithdrawn: Set<String> = []
      /// The requests that could not be shown meanwhile and still wait, in order: shown once it
      /// answers.
      private var missed: [DesktopNotification] = []
      /// The requests Windows refused though its service answers, by token: each is tried once more.
      private var refused: [String: DesktopNotification] = [:]
      /// What Windows last said of this copy's toasts: it does not while its service is away.
      private var wasAllowed: Bool?
      private var isClosed = false
      private static let retryInterval = Duration.seconds(5)
    #else
      /// Until the desktop says otherwise: an entity shown is better than a command hidden.
      private var readsMarkup = true
    #endif

    func start(in window: NativeWindow) {
      guard !isStarted else { return }
      Self.current = self
      #if os(Windows)
        self.window = window
        register()
        if !isStarted { waitForService() }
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

      private func register() {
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
      }

      private nonisolated static func isServiceReachable() -> Bool {
        Wide.with([DesktopEnvironment.applicationIdentifier()]) { polyvibe_toasts_reachable($0[0]) }
      }

      /// Asks again every few seconds, off the window's thread, until the service answers.
      private func waitForService() {
        guard waiting == nil, !isClosed else { return }
        let log = Shell.shared.environment.diagnostics
        log.record(.lifecycle, .error, "notifications.unavailable")
        waiting = Task { [weak self] in
          while !Task.isCancelled {
            try? await Task.sleep(for: Self.retryInterval)
            let isReachable = await Task.detached { Self.isServiceReachable() }.value
            guard isReachable else { continue }
            guard let self, !self.isClosed else { return }
            self.register()
            guard self.isStarted else { continue }
            self.waiting = nil
            log.record(.lifecycle, .notice, "notifications.available")
            let missed = self.missed
            self.missed = []
            self.withdraw(Array(self.unwithdrawn))
            // Kept again should the service leave meanwhile.
            for notification in missed { _ = self.show(notification) }
            return
          }
        }
      }

      let playsSystemSound = true

      func show(_ notification: DesktopNotification) -> Bool { show(notification, again: false) }

      /// `again` for a request Windows refused once already, though its service answered.
      private func show(_ notification: DesktopNotification, again: Bool) -> Bool {
        unwithdrawn.remove(notification.token)
        // Late, it is silent: the application played its sound on time.
        var kept = notification
        kept.onlyReplaces = false
        kept.playsSystemSound = false
        if notification.onlyReplaces {
          if refused[notification.token] != nil {
            refused[notification.token] = kept
            return true
          }
        } else {
          refused[notification.token] = nil
        }
        if isStarted {
          if display(notification) { return true }
          // The service may be another since, started again: asked once more by a new notifier.
          register()
          if isStarted, display(notification) { return true }
          Shell.shared.environment.diagnostics.record(
            .lifecycle, .error, "notifications.refused")
          if isStarted, Self.isServiceReachable() {
            if notification.isRequest, !notification.onlyReplaces, !again { showAgain(kept) }
            return false
          }
          isStarted = false
          waitForService()
        }
        guard notification.isRequest else { return false }
        let place = missed.firstIndex { $0.token == notification.token }
        // Shown for the first time once the service answers, whatever it was renamed to.
        if notification.onlyReplaces, place == nil { return false }
        if let place { missed[place] = kept } else { missed.append(kept) }
        return false
      }

      /// Once more a little later: the service may refuse the first ones as it comes back. Not
      /// further, as one may be refused for what it holds.
      private func showAgain(_ notification: DesktopNotification) {
        refused[notification.token] = notification
        Task { [weak self] in
          try? await Task.sleep(for: Self.retryInterval)
          guard let self, !self.isClosed,
            let kept = self.refused.removeValue(forKey: notification.token)
          else { return }
          _ = self.show(kept, again: true)
        }
      }

      private func display(_ notification: DesktopNotification) -> Bool {
        Wide.with([notification.token, notification.toast]) { texts in
          if notification.onlyReplaces, !polyvibe_toast_is_shown(texts[0]) { return true }
          return polyvibe_toast_show(texts[0], texts[1], notification.onlyReplaces)
        }
      }

      func withdraw(_ tokens: [String]) {
        missed.removeAll { tokens.contains($0.token) }
        for token in tokens { refused[token] = nil }
        guard isStarted else {
          unwithdrawn.formUnion(tokens)
          return
        }
        for token in tokens {
          if Wide.with([token], { polyvibe_toast_withdraw($0[0]) }) {
            unwithdrawn.remove(token)
          } else {
            unwithdrawn.insert(token)
          }
        }
        if !unwithdrawn.isEmpty, !Self.isServiceReachable() {
          isStarted = false
          waitForService()
        }
      }

      func isAllowed() async -> Bool? {
        // Not asked on the window's thread while it is known not to answer.
        var answer = isStarted ? polyvibe_toasts_allowed() : -1
        if isStarted, !isClosed, answer < 0, wasAllowed != nil {
          // It said so before: the service may be another since. Without a new notifier, a former
          // "no" would last as long as the application.
          register()
          answer = isStarted ? polyvibe_toasts_allowed() : -1
          if answer < 0, !isStarted || !Self.isServiceReachable() {
            isStarted = false
            waitForService()
          }
        }
        if answer >= 0 { wasAllowed = answer == 1 }
        return wasAllowed
      }

      func quiet() async -> DesktopQuiet {
        switch polyvibe_toasts_quiet(isStarted && Self.isServiceReachable()) {
        case 0: .audible
        case 1: .quiet
        default: .unknown
        }
      }

      func isLocked() async -> Bool { polyvibe_session_locked() }

      func close() {
        isClosed = true
        waiting?.cancel()
        missed = []
        refused = [:]
        // A copy on a folder of its own leaves nothing of itself in the user's registry.
        polyvibe_toasts_close(
          isStarted,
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

      func show(_ notification: DesktopNotification) -> Bool {
        // Whether one is still there is not known, and one dismissed must not come back: a session
        // renamed keeps its former name in the notification it has.
        guard isStarted, !notification.onlyReplaces else { return false }
        let actions = notification.buttons.map { strdup($0.action.rawValue) }
        let labels = notification.buttons.map { strdup($0.title) }
        defer { for text in actions + labels { free(text) } }
        polyvibe_notification_show(
          notification.token, notification.title,
          readsMarkup ? notification.markupBody : notification.body,
          actions.map { UnsafePointer($0) }, labels.map { UnsafePointer($0) }, Int32(actions.count))
        return true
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
