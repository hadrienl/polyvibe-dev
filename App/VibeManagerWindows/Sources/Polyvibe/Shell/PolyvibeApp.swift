#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #elseif os(Linux)
    import GtkBackend
  #endif

  /// Polyvibe on Windows and Linux (#493): the Mac's `VibeManagerApp`, on SwiftCrossUI.
  struct PolyvibeApp: App {
    init() {
      // Before WinUI starts, which needs it; nothing on Linux.
      _ = NativeHooks.ensureWindowsAppRuntime()
    }

    var body: some Scene {
      WindowGroup("Polyvibe") {
        DesktopAppearanceRoot { ShellWindow(shell: Shell.shared) }
      }
      .defaultSize(width: Shell.shared.initialSize.width, height: Shell.shared.initialSize.height)
      Window(SettingsForm.windowTitle.string, id: "settings") {
        DesktopAppearanceRoot { SettingsWindow(shell: Shell.shared) }
      }
      .defaultSize(width: 960, height: 760)
      .defaultLaunchBehavior(SettingsReport.requested ? .presented : .suppressed)
    }
  }
#endif
