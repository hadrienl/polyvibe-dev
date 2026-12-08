#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend

  typealias NativeWindow = WinUI.Window
  typealias NativeScrollView = WinUI.ScrollViewer

  /// What the proof window asks of WinUI 3 directly, where SwiftCrossUI has no API for it.
  @MainActor
  enum NativeHooks {
    /// The window's dispatcher queue, kept for the driver's thread, which hands it its steps.
    nonisolated(unsafe) private static var queue: WinAppSDK.DispatcherQueue?

    /// Whether WinUI's accent button style was found for the main actions.
    private static var accentStyle = "not looked for"

    static func decorate(window: NativeWindow) {
      queue = window.dispatcherQueue
    }

    /// Calls `handler` each time WinUI has rendered a frame.
    static func observeFrames(of window: NativeWindow, _ handler: @escaping @MainActor () -> Void) {
      CompositionTarget.rendered.addHandler { _, _ in
        MainActor.assumeIsolated { handler() }
      }
    }

    /// Runs `work` on the window's thread, after what is more urgent, rendering included.
    nonisolated static func postToMain(_ work: @escaping @MainActor @Sendable () -> Void) {
      guard let queue else { return }
      _ = try? queue.tryEnqueue(.low) {
        MainActor.assumeIsolated { work() }
      }
    }

    static func scroll(_ scrollView: NativeScrollView, to fraction: Double) {
      _ = try? scrollView.changeView(nil, scrollView.scrollableHeight * fraction, nil, true)
    }

    static func contentHeight(of scrollView: NativeScrollView) -> Double {
      scrollView.extentHeight
    }

    /// The window's client area, in pixels, which are points at 100 %.
    static func resize(_ window: NativeWindow, width: Int, height: Int) {
      try? window.appWindow.resizeClient(UWP.SizeInt32(width: Int32(width), height: Int32(height)))
    }

    static func size(of window: NativeWindow) -> WindowSize {
      let size = window.appWindow.clientSize
      return WindowSize(width: Int(size.width), height: Int(size.height))
    }

    /// The process's age, from its creation time as Windows recorded it.
    nonisolated static func processAgeSeconds() -> Double? {
      var creation = FILETIME()
      var exit = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard GetProcessTimes(GetCurrentProcess(), &creation, &exit, &kernel, &user) else {
        return nil
      }
      var now = FILETIME()
      GetSystemTimePreciseAsFileTime(&now)
      return Double(ticks(now) - ticks(creation)) / 10_000_000
    }

    static func systemDescription(window: NativeWindow?) -> [String: Any] {
      var description: [String: Any] = [
        "backend": "WinUIBackend",
        "swiftCrossUI": ProofBuild.swiftCrossUICommit,
        "os": ProcessInfo.processInfo.operatingSystemVersionString,
        "accentButtonStyle": accentStyle,
      ]
      if let scale = window?.content?.xamlRoot?.rasterizationScale {
        description["scaleFactor"] = scale
      }
      return description
    }

    /// WinUI's `AccentButtonStyle`, the accent-coloured button of the main action, when the
    /// application's resources hold it.
    static func applyAccentStyle(to button: WinUI.Button) {
      guard let resources = Application.current?.resources,
        resources.hasKey("AccentButtonStyle"),
        let style = resources.lookup("AccentButtonStyle") as? WinUI.Style
      else {
        accentStyle = "missing from the application's resources"
        return
      }
      button.style = style
      accentStyle = "applied"
    }

    nonisolated private static func ticks(_ time: FILETIME) -> Int64 {
      Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime)
    }
  }

  extension View {
    /// A message's box, as Windows 11 draws a card: a faint fill with rounded corners.
    func proofCard() -> some View {
      background(Color(white: 0.5, opacity: 0.12)).cornerRadius(8)
    }
  }

  extension SwiftCrossUI.Button {
    func proofSuggestedAction() -> some View {
      inspect { button in NativeHooks.applyAccentStyle(to: button) }
    }
  }
#endif
