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
    private(set) var isShown = true

    /// `open` is SwiftCrossUI's own opening: it makes the window, or brings it to the front.
    func open(_ open: @escaping @MainActor () -> Void) {
      #if os(Windows)
        // Shown once its page is drawn (`drawn`): before, it would be seen empty.
        guard window != nil, !isShown || opening != nil else {
          isShown = true
          return open()
        }
        opening = open
        tell(isShown: true)
      #else
        open()
      #endif
    }

    #if os(Windows)
      private func tell(isShown: Bool) {
        guard isShown != self.isShown else { return }
        self.isShown = isShown
        didChange.send()
      }

      private weak var window: NativeWindow?
      private weak var closed: NativeWindow?
      /// The opening that waits for the page to be drawn.
      private var opening: (@MainActor () -> Void)?

      /// Closed for good: its views may be drawn once more, and nothing of it can be read.
      func isClosed(_ window: NativeWindow) -> Bool { closed === window }

      /// The window's content is being drawn, its page with it when `isShown`: it is whole once
      /// this returns to the main thread's queue.
      func drawn() {
        guard isShown, opening != nil, let window else { return }
        // Not from within the drawing: a window shown has all of them laid out again. Run on the
        // window's own thread, the main one.
        nonisolated(unsafe) let target = window
        let isQueued = try? window.dispatcherQueue.tryEnqueue(.low) {
          MainActor.assumeIsolated { self.finishOpening(target) }
        }
        if isQueued != true { Task { @MainActor in self.finishOpening(target) } }
      }

      private func finishOpening(_ window: NativeWindow) {
        guard isShown, let open = opening else { return }
        opening = nil
        Self.show(window)
        open()
      }

      /// Hides the window instead of closing it, whichever way it is asked to close
      /// (see `WindowPlacement.interceptClose`). One closed for good all the same is made anew at
      /// the next opening.
      func keep(_ window: NativeWindow, onHide: @escaping @MainActor () -> Void) {
        guard self.window !== window else { return }
        self.window = window
        tell(isShown: true)
        let hide: @MainActor () -> Bool = { [weak self, weak window] in
          guard let self, let shown = window?.appWindow else { return false }
          // First: a question over the window goes while it is still on screen.
          if self.isShown { onHide() }
          // Not hidden: closed as it would have been.
          guard (try? shown.hide()) != nil else { return false }
          self.tell(isShown: false)
          return true
        }
        WindowPlacement.holdClose(of: window, hide)
        window.appWindow?.closing.addHandler { _, arguments in
          MainActor.assumeIsolated {
            if hide() { arguments?.cancel = true }
          }
        }
        window.closed.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated {
            self?.closed = self?.window
            self?.window = nil
            self?.opening = nil
            // Told to nobody: a view drawn again in a window that is closed ends the application.
            self?.isShown = true
          }
        }
      }

      private static func show(_ window: NativeWindow) {
        guard let hwnd = window.getHWND() else { return }
        // Hidden by its close button, it was never told that the pointer had left it: the button
        // stayed red, whatever was done in the window next.
        SendMessageW(hwnd, UINT(WM_NCMOUSELEAVE), 0, 0)
        try? window.appWindow?.show()
        // Hidden while it was minimised.
        if IsIconic(hwnd) { ShowWindow(hwnd, SW_RESTORE) }
        // Its screen is gone.
        if MonitorFromWindow(hwnd, DWORD(MONITOR_DEFAULTTONULL)) == nil {
          WindowPlacement.centre(window)
        }
      }
    #endif
  }
#endif
