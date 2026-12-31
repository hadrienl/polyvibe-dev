#if os(Linux) || os(Windows)
  import Foundation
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
      _ = NativeHooks.requireWindowsAppRuntime()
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
      Shell.sizeOnScreen(width: Look.settingsSize.width, height: Look.settingsSize.height)
    }

    /// "Polyvibe #159" in a local build (`local-build.sh`, `local-build.ps1`), so that copies side by
    /// side can be told apart (#516).
    private static let name =
      Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "Polyvibe"

    var body: some Scene {
      WindowGroup(Self.name) {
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
