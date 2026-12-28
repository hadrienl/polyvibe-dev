#if os(Linux) || os(Windows)
  import SwiftCrossUI

  #if os(Windows)
    import WinAppSDK
    import WinSDK
    import WinUI
    import WinUIBackend
  #endif

  /// The settings window: opened, then on Windows hidden when it is closed and shown again at the
  /// next opening (#924). Made anew each time, it took over a second to show, and left graphic
  /// objects behind.
  ///
  /// Only the window and its list are kept. Its page goes when it is hidden, as a closed window's
  /// does: what a page holds — a theme on trial, the avatars' preview — is let go of there.
  @MainActor
  final class SettingsPresence: SwiftCrossUI.ObservableObject {
    static let shared = SettingsPresence()
    nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
    private(set) var isShown = true { didSet { didChange.send() } }

    /// `open` is SwiftCrossUI's own opening: it makes the window, or brings it to the front.
    func open(_ open: @escaping @MainActor () -> Void) {
      #if os(Windows)
        guard !isShown, let window else { return open() }
        isShown = true
        // Its page is drawn first: a window shown before it would be seen empty. Run on the window's
        // own thread, the main one.
        nonisolated(unsafe) let target = window
        let isQueued = try? window.dispatcherQueue.tryEnqueue(.low) {
          MainActor.assumeIsolated {
            // Closed again meanwhile.
            guard self.isShown else { return }
            Self.show(target)
            open()
          }
        }
        if isQueued != true {
          Self.show(window)
          open()
        }
      #else
        open()
      #endif
    }

    #if os(Windows)
      private weak var window: NativeWindow?

      /// Hides the window instead of closing it. `AppWindow.Closing` is not raised for every close
      /// (see `WindowPlacement.interceptClose`): on the others the window is closed for good, and
      /// made anew at the next opening.
      func keep(_ window: NativeWindow, onHide: @escaping @MainActor () -> Void) {
        guard self.window !== window else { return }
        self.window = window
        isShown = true
        window.appWindow?.closing.addHandler { [weak self, weak window] _, arguments in
          MainActor.assumeIsolated {
            guard let self, let window, let shown = window.appWindow else { return }
            // Not hidden: closed as it would have been.
            guard (try? shown.hide()) != nil else { return }
            arguments?.cancel = true
            self.isShown = false
            onHide()
          }
        }
        window.closed.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated {
            self?.window = nil
            self?.isShown = true
          }
        }
      }

      private static func show(_ window: NativeWindow) {
        try? window.appWindow?.show()
        // Hidden while it was minimised.
        if let hwnd = window.getHWND(), IsIconic(hwnd) { ShowWindow(hwnd, SW_RESTORE) }
      }
    #endif
  }
#endif
