#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition

  #if os(Windows)
    import WinSDK
  #else
    import CGtk
  #endif

  /// What the models, the menus, the notes and the popovers ask of the system (#493, #498): the
  /// clipboard, a file shown where it is, an address opened.
  @MainActor
  enum SystemActions {
    static var hooks: DesktopHooks {
      DesktopHooks(
        reveal: { NativeHooks.reveal(path: $0.path) }, openURL: { _ = open($0) },
        launchAddress: { _ = launch($0) }, copy: copy, beep: beep,
        notify: { SystemNotification.post(title: $0, text: $1) })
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
