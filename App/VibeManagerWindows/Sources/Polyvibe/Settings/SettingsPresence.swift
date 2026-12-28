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
        // Shown once its page is drawn (`drawn`): before, it would be seen empty.
        if isShown, opening == nil || window == nil { return open() }
        opening = open
        if !isShown { isShown = true }
      #else
        open()
      #endif
    }

    #if os(Windows)
      private weak var window: NativeWindow?
      /// The opening that waits for the page to be drawn.
      private var opening: (@MainActor () -> Void)?

      /// The window's content is drawn, its page with it when `isShown`.
      func drawn() {
        guard isShown, opening != nil, let window else { return }
        // Not from within the drawing: a window shown has all of them laid out again. Run on the
        // window's own thread, the main one.
        nonisolated(unsafe) let target = window
        let isQueued = try? window.dispatcherQueue.tryEnqueue(.low) {
          MainActor.assumeIsolated { self.finishOpening(target) }
        }
        if isQueued != true { finishOpening(window) }
      }

      private func finishOpening(_ window: NativeWindow) {
        guard isShown, let open = opening else { return }
        opening = nil
        Self.show(window)
        open()
      }

      /// Hides the window instead of closing it. `AppWindow.Closing` is not raised for every close
      /// (see `WindowPlacement.interceptClose`): on the others the window is closed for good, and
      /// made anew at the next opening.
      func keep(_ window: NativeWindow, onHide: @escaping @MainActor () -> Void) {
        guard self.window !== window else { return }
        self.window = window
        if !isShown { isShown = true }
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
            self?.opening = nil
            self?.isShown = true
          }
        }
      }

      private static func show(_ window: NativeWindow) {
        try? window.appWindow?.show()
        // Hidden while it was minimised.
        guard let hwnd = window.getHWND() else { return }
        if IsIconic(hwnd) { ShowWindow(hwnd, SW_RESTORE) }
        // Its screen is gone.
        if MonitorFromWindow(hwnd, DWORD(MONITOR_DEFAULTTONULL)) == nil {
          WindowPlacement.centre(window)
        }
      }
    #endif
  }
#endif
