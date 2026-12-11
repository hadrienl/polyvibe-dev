#if os(Windows)
  import Foundation
  import VibePersistence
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

    /// Calls `save` with the window's placement as it closes, before WinUI takes it down.
    static func observeClose(
      of window: NativeWindow, _ save: @escaping @MainActor (WindowFrame) -> Void
    ) {
      window.closed.addHandler { _, _ in
        MainActor.assumeIsolated {
          if let frame = current(of: window) { save(frame) }
        }
      }
    }

    /// WinUI's window takes the size the scene asks for; the place comes after, from `restore`.
    static func defaultSize(restoring _: WindowFrame?) -> (width: Int, height: Int)? {
      nil
    }
  }
#endif
