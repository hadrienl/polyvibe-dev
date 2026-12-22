#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition

  #if os(Windows)
    import WinSDK
  #else
    import CGtk
  #endif

  /// What the notes and the popovers ask of the system (#498): the clipboard, a file shown where it
  /// is, an address opened.
  @MainActor
  enum SystemActions {
    static var hooks: DesktopHooks {
      DesktopHooks(
        reveal: { NativeHooks.reveal(path: $0.path) }, openURL: { _ = open($0) }, copy: copy,
        beep: beep)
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
      #if os(Windows)
        return "open".withCString(encodedAs: UTF16.self) { verb in
          url.absoluteString.withCString(encodedAs: UTF16.self) { address in
            // Opens outside: a web or mail address, checked by `ExternalOpening.plan`.
            let result = ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
            // Above 32: started.
            return Int(bitPattern: result) > 32
          }
        }
      #else
        // Opens outside: a web or mail address, checked by `ExternalOpening.plan`.
        return g_app_info_launch_default_for_uri(url.absoluteString, nil, nil) != 0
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

    private static func beep() {
      #if os(Windows)
        MessageBeep(UINT(MB_OK))
      #else
        if let display = gdk_display_get_default() { gdk_display_beep(display) }
      #endif
    }
  }
#endif
