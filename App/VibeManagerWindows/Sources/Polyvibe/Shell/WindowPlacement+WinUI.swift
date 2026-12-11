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
    static func restore(_ frame: WindowFrame?, on window: NativeWindow) {
      guard let frame, let x = frame.x, let y = frame.y, let hwnd = window.getHWND() else { return }
      var placement = WINDOWPLACEMENT()
      placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
      placement.showCmd = UINT(frame.isMaximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL)
      placement.rcNormalPosition = RECT(
        left: LONG(x), top: LONG(y), right: LONG(x + frame.width), bottom: LONG(y + frame.height))
      SetWindowPlacement(hwnd, &placement)
    }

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

    /// Holds the window's closing back (`AppWindow.Closing`, cancelled) and calls `closing` with
    /// its placement while it is still there: the application quits once its models have
    /// stopped, and ends the process itself — WinUI's own close would end it first.
    static func interceptClose(
      of window: NativeWindow, _ closing: @escaping @MainActor (WindowFrame?) -> Void
    ) {
      window.appWindow.closing.addHandler { _, arguments in
        arguments?.cancel = true
        MainActor.assumeIsolated { closing(current(of: window)) }
      }
    }

    /// The size the scene opens the window at when only a size was kept — a place on a screen
    /// that is gone is dropped, its size is not; a kept place brings its size with it, from
    /// `restore`.
    static func defaultSize(restoring frame: WindowFrame?) -> (width: Int, height: Int)? {
      guard let frame, frame.x == nil || frame.y == nil else { return nil }
      return (frame.width, frame.height)
    }
  }
#endif
