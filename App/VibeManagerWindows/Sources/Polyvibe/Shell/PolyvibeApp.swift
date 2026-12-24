#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition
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

    #if os(Linux)
      /// GTK's application under Polyvibe's identifier, which SwiftCrossUI would otherwise take
      /// from Swift Bundler's metadata: the name the session bus knows it by (`SingleInstance`),
      /// and the class of its windows the dock matches with its `.desktop` file.
      var backend: GtkBackend {
        GtkBackend(appIdentifier: DesktopEnvironment.applicationIdentifier())
      }
    #endif

    private var settingsSize: (width: Int, height: Int) {
      Shell.sizeOnScreen(width: 960, height: 760)
    }

    var body: some Scene {
      WindowGroup("Polyvibe") {
        DesktopAppearanceRoot { ShellWindow(shell: Shell.shared) }
      }
      .defaultSize(width: Shell.shared.initialSize.width, height: Shell.shared.initialSize.height)
      Window(SettingsForm.windowTitle.string, id: "settings") {
        DesktopAppearanceRoot { SettingsWindow(shell: Shell.shared) }
      }
      .defaultSize(width: settingsSize.width, height: settingsSize.height)
      .defaultLaunchBehavior(SettingsReport.requested ? .presented : .suppressed)
    }
  }
#endif
