#if os(Windows)
  import Foundation
  import VibePersistence
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend

  /// The main window's place, kept between launches (#493): Windows' own placement, its normal
  /// rectangle in pixels of the work area and whether it is maximized, as `GetWindowPlacement`
  /// gives it and `SetWindowPlacement` takes it back. Windows brings a rectangle left on a screen
  /// that is gone back onto one that is there.
  @MainActor
  enum WindowPlacement {
    /// Applied at once, then again once the window's queue is idle: SwiftCrossUI sizes the window
    /// to its scene's default size after it is created (`resizeClient`), which would keep the
    /// place but not the size (measured in the CI).
    static func restore(_ frame: WindowFrame?, on window: NativeWindow) {
      guard let frame, frame.x != nil, frame.y != nil else { return centre(window) }
      apply(frame, on: window)
      // Run on the window's own thread, the main one.
      nonisolated(unsafe) let target = window
      _ = try? window.dispatcherQueue.tryEnqueue(.low) {
        MainActor.assumeIsolated { apply(frame, on: target) }
      }
    }

    /// A first window: Windows opens each one a little further from the corner than the last, and one
    /// nearly as large as the screen ended past its edges (#896). In the middle of the work area of
    /// its screen, once it has its size.
    private static func centre(_ window: NativeWindow) {
      nonisolated(unsafe) let target = window
      let place = { @MainActor in
        guard let hwnd = target.getHWND() else { return }
        var frame = RECT()
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetWindowRect(hwnd, &frame),
          GetMonitorInfoW(MonitorFromWindow(hwnd, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor)
        else { return }
        let area = monitor.rcWork
        let width = min(frame.right - frame.left, area.right - area.left)
        let height = min(frame.bottom - frame.top, area.bottom - area.top)
        SetWindowPos(
          hwnd, nil, area.left + (area.right - area.left - width) / 2,
          area.top + (area.bottom - area.top - height) / 2, width, height,
          UINT(SWP_NOZORDER | SWP_NOACTIVATE))
      }
      place()
      _ = try? window.dispatcherQueue.tryEnqueue(.low) { MainActor.assumeIsolated { place() } }
    }

    private static func apply(_ frame: WindowFrame, on window: NativeWindow) {
      guard let x = frame.x, let y = frame.y, let hwnd = window.getHWND() else { return }
      var placement = WINDOWPLACEMENT()
      placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
      placement.showCmd = UINT(frame.isMaximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL)
      placement.rcNormalPosition = RECT(
        left: LONG(x), top: LONG(y), right: LONG(x + frame.width), bottom: LONG(y + frame.height))
      SetWindowPlacement(hwnd, &placement)
    }

    /// The executable's icon (#513), in the title bar, the taskbar and Alt+Tab: WinUI gives its
    /// windows none. The first one of the file, put there by `Scripts/windows/package.ps1`; without
    /// it — a build not packaged — the window keeps Windows' own.
    /// Asked at each update of a window: the icons are taken from the file once, and kept as long as
    /// the process.
    static func showIcon(on window: NativeWindow) {
      guard let hwnd = window.getHWND() else { return }
      for (kind, icon) in icons {
        SendMessageW(hwnd, UINT(WM_SETICON), WPARAM(kind), LPARAM(Int(bitPattern: icon)))
      }
    }

    private static let icons: [(kind: Int32, icon: HICON)] = {
      // The length `PrivateExtractIconsW` reads.
      var path = [WCHAR](repeating: 0, count: Int(MAX_PATH))
      let length = GetModuleFileNameW(nil, &path, DWORD(path.count))
      guard length > 0, length < DWORD(path.count) else { return [] }
      var icons: [(kind: Int32, icon: HICON)] = []
      for (kind, width, height) in [
        (ICON_SMALL, SM_CXSMICON, SM_CYSMICON), (ICON_BIG, SM_CXICON, SM_CYICON),
      ] {
        var icon: HICON?
        _ = PrivateExtractIconsW(
          path, 0, GetSystemMetrics(width), GetSystemMetrics(height), &icon, nil, 1, 0)
        if let icon { icons.append((Int32(kind), icon)) }
      }
      return icons
    }()

    static func current(of window: NativeWindow) -> WindowFrame? {
      guard let hwnd = window.getHWND() else { return nil }
      var placement = WINDOWPLACEMENT()
      placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
      guard GetWindowPlacement(hwnd, &placement) else { return nil }
      let rectangle = placement.rcNormalPosition
      return WindowFrame(
        x: Int(rectangle.left), y: Int(rectangle.top),
        width: Int(rectangle.right - rectangle.left),
        height: Int(rectangle.bottom - rectangle.top),
        isMaximized: placement.showCmd == UINT(SW_SHOWMAXIMIZED))
    }

    /// Holds the window's closing back and calls `closing` with its placement while it is still
    /// there: the application quits once its models have stopped, and ends the process itself —
    /// WinUI's own close would end it first. `WM_CLOSE` is held in the window's procedure, which
    /// every close goes through — its button, Alt+F4, the taskbar, another program asking —:
    /// WinUI raises `AppWindow.Closing` for some of them only, and closes the window on the others
    /// (measured in the CI: a `WM_CLOSE` sent to the window ended the process without it).
    /// `AppWindow.Closing` is cancelled too, for a close that would not go through `WM_CLOSE`.
    static func interceptClose(
      of window: NativeWindow, _ closing: @escaping @MainActor (WindowFrame?) -> Void
    ) {
      closeRequested = { closing(current(of: window)) }
      if previousProcedure == nil, let hwnd = window.getHWND() {
        let procedure: WNDPROC = { hwnd, message, wParam, lParam in
          if message == UINT(WM_CLOSE), let requested = WindowPlacement.closeRequested {
            MainActor.assumeIsolated { requested() }
            return 0
          }
          return CallWindowProcW(WindowPlacement.previousProcedure, hwnd, message, wParam, lParam)
        }
        let previous = SetWindowLongPtrW(
          hwnd, GWLP_WNDPROC, unsafeBitCast(procedure, to: LONG_PTR.self))
        previousProcedure = unsafeBitCast(previous, to: WNDPROC.self)
      }
      window.appWindow.closing.addHandler { _, arguments in
        arguments?.cancel = true
        MainActor.assumeIsolated { closing(current(of: window)) }
      }
    }

    nonisolated(unsafe) private static var previousProcedure: WNDPROC?
    nonisolated(unsafe) private static var closeRequested: (@MainActor () -> Void)?

    /// The size the scene opens the window at when only a size was kept — a place on a screen
    /// that is gone is dropped, its size is not; a kept place brings its size with it, from
    /// `restore`.
    static func defaultSize(restoring frame: WindowFrame?) -> (width: Int, height: Int)? {
      guard let frame, frame.x == nil || frame.y == nil else { return nil }
      return (frame.width, frame.height)
    }
  }
#endif
