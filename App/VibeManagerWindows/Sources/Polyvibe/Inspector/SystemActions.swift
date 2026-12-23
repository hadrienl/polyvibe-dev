#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition

  #if os(Windows)
    import WinSDK
    import WinUIBackend
  #else
    import CGtk
    import Gtk
  #endif

  /// What the models, the menus, the notes and the popovers ask of the system (#493, #498): the
  /// clipboard, a file shown where it is, an address opened.
  @MainActor
  enum SystemActions {
    /// The main window, once it is there.
    static var window: NativeWindow?

    static var hooks: DesktopHooks {
      DesktopHooks(
        activate: activate, reveal: { NativeHooks.reveal(path: $0.path) },
        openURL: { _ = open($0) },
        launchAddress: { _ = launch($0) }, copy: copy, beep: beep,
        openNotificationSettings: openNotificationSettings)
    }

    /// Brings the main window forward: a request opened from the floating panel, a notification
    /// clicked. Windows and Wayland allow it while they hand over the click.
    private static func activate() {
      guard let window else { return }
      #if os(Windows)
        guard let handle = window.getHWND() else { return }
        if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
        SetForegroundWindow(handle)
        // A click on a notification does not always bring the right to come forward along (#508):
        // the taskbar's button only blinks. An input of its own, which moves nothing, gives it.
        if GetForegroundWindow() != handle {
          var input = INPUT()
          SendInput(1, &input, Int32(MemoryLayout<INPUT>.size))
          SetForegroundWindow(handle)
        }
      #else
        gtk_window_present(
          UnsafeMutableRawPointer(window.widgetPointer).assumingMemoryBound(to: GtkWindow.self))
      #endif
    }

    /// Windows' own page; the desktops of Linux have no common address for theirs.
    private static var openNotificationSettings: (@MainActor () -> Void)? {
      #if os(Windows)
        URL(string: "ms-settings:notifications").map { page in { _ = launch(page) } }
      #else
        nil
      #endif
    }

    /// Hands a page or a mail address to the system, as `ExternalOpening` allows it.
    struct Opener: ExternalOpener {
      @MainActor func open(_ opening: ExternalOpening) -> Bool {
        switch opening {
        case .inBrowser(let url), .withMailApplication(let url): SystemActions.open(url)
        }
      }
    }

    private static func open(_ url: URL) -> Bool {
      // An address of the web or of a mailbox, whoever asks.
      guard ExternalOpening.plan(for: url) != nil else { return false }
      return launch(url)
    }

    /// Hands an address to the system whatever its scheme: `open` checked it, or the user allowed
    /// it in the web view's question, which names it (#506).
    private static func launch(_ url: URL) -> Bool {
      #if os(Windows)
        return "open".withCString(encodedAs: UTF16.self) { verb in
          url.absoluteString.withCString(encodedAs: UTF16.self) { address in
            // Opens outside: an address checked by `ExternalOpening.plan` or allowed by the user.
            let result = ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
            // Above 32: started.
            return Int(bitPattern: result) > 32
          }
        }
      #else
        // The display's launch context hands the browser an activation token: under Wayland, a
        // browser already open comes forward instead of opening behind the window.
        let context = gdk_display_get_default().flatMap { gdk_display_get_app_launch_context($0) }
        defer { if let context { g_object_unref(UnsafeMutableRawPointer(context)) } }
        // Opens outside: an address checked by `ExternalOpening.plan` or allowed by the user.
        return g_app_info_launch_default_for_uri(
          url.absoluteString, context.map { UnsafeMutablePointer<GAppLaunchContext>($0) }, nil) != 0
      #endif
    }

    private static func copy(_ text: String) {
      #if os(Windows)
        WindowsTerminalView.setClipboard(text.replacingOccurrences(of: "\n", with: "\r\n"))
      #else
        guard let display = gdk_display_get_default() else { return }
        gdk_clipboard_set_text(gdk_display_get_clipboard(display), text)
      #endif
    }

    /// Whether what was just copied outlives the process. Windows keeps it. On Linux the clipboard
    /// belongs to the process that filled it: its manager takes it over, or, under GNOME and KDE,
    /// the desktop itself, given a moment to read it.
    static func keepClipboard() async -> Bool {
      #if os(Windows)
        return true
      #else
        guard let display = gdk_display_get_default() else { return false }
        let clipboard = gdk_display_get_clipboard(display)
        let stored = await withCheckedContinuation { continuation in
          let box = Unmanaged.passRetained(StoreAnswer(continuation)).toOpaque()
          gdk_clipboard_store_async(
            clipboard, G_PRIORITY_DEFAULT, nil,
            { source, result, data in
              guard let data else { return }
              let stored = gdk_clipboard_store_finish(OpaquePointer(source), result, nil) != 0
              Unmanaged<StoreAnswer>.fromOpaque(data).takeRetainedValue()
                .continuation.resume(returning: stored)
            }, box)
        }
        if stored { return true }
        let desktops = (ProcessInfo.processInfo.environment["XDG_CURRENT_DESKTOP"] ?? "")
          .uppercased().split(separator: ":")
        guard desktops.contains("GNOME") || desktops.contains("KDE") else { return false }
        try? await Task.sleep(for: .seconds(1))
        return true
      #endif
    }

    #if os(Linux)
      private final class StoreAnswer {
        let continuation: CheckedContinuation<Bool, Never>
        init(_ continuation: CheckedContinuation<Bool, Never>) {
          self.continuation = continuation
        }
      }
    #endif

    private static func beep() {
      #if os(Windows)
        MessageBeep(UINT(MB_OK))
      #else
        if let display = gdk_display_get_default() { gdk_display_beep(display) }
      #endif
    }
  }
#endif
