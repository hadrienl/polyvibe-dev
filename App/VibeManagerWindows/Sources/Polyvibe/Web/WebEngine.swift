#if os(Linux) || os(Windows)
  import Foundation
  import VibeBrowser
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
  #endif

  /// Makes this system's engine, wired to the application: the keyboard, and the shortcuts typed in
  /// a page.
  @MainActor
  enum WebEngine {
    /// The shell, once made: a shortcut typed in a page runs its menu item.
    static var perform: (String) -> Void = { _ in /* Wired by `connect`. */ }
    static var focusChanged: (Bool) -> Void = { _ in /* Wired by `connect`. */ }

    static func connect(menus: ShellMenus, model: AppModel) {
      perform = { [weak menus] in menus?.perform($0) }
      focusChanged = { [weak model] in model?.isWebPageFocused = $0 }
    }

    /// Made-up camera and microphone, for the interface proof.
    private static var usesMockDevices: Bool {
      ProcessInfo.processInfo.environment["POLYVIBE_WEB_MOCK_DEVICES"] == "1"
    }

    /// As on a machine without the system's web view, for the interface proof.
    private static var isMissing: Bool {
      ProcessInfo.processInfo.environment["POLYVIBE_WEB_MISSING"] == "1"
    }

    static func make(folder: URL) throws -> any BrowserEngine {
      #if os(Windows)
        guard !isMissing, WebView2Engine.isRuntimeInstalled else {
          throw DesktopWebViewMissing.webView2
        }
        let engine = WebView2Engine(
          folder: folder, shortcuts: Array(DesktopMenus.webShortcuts.keys),
          usesMockDevices: usesMockDevices)
        engine.perform = { name in
          if let id = DesktopMenus.webShortcuts[name] { perform(id) }
        }
        engine.focusChanged = { focusChanged($0) }
        return engine
      #else
        do {
          if isMissing { throw WebKitGTKEngine.Missing(reason: "") }
          let engine = try WebKitGTKEngine(
            folders: BrowserProfileFolders(root: folder), usesMockDevices: usesMockDevices)
          engine.perform = { keyval, modifiers in
            guard let id = DesktopMenus.webShortcuts[name(of: keyval, modifiers)] else {
              return false
            }
            perform(id)
            return true
          }
          engine.focusChanged = { focusChanged($0) }
          return engine
        } catch is WebKitGTKEngine.Missing {
          let release = try? String(contentsOfFile: "/etc/os-release", encoding: .utf8)
          throw DesktopWebViewMissing.webKitGTK(osRelease: release ?? "")
        }
      #endif
    }

    #if os(Linux)
      /// The key as `DesktopMenus.webShortcuts` names it. Shift+Tab is a key of its own to GDK.
      private static func name(of keyval: UInt32, _ modifiers: Int32) -> String {
        let key: String
        switch Int32(keyval) {
        case GDK_KEY_ISO_Left_Tab, GDK_KEY_Tab: key = "Tab"
        case GDK_KEY_Left: key = "ArrowLeft"
        case GDK_KEY_Right: key = "ArrowRight"
        case GDK_KEY_F5: key = "F5"
        default: return ""
        }
        var name = ""
        if modifiers & 1 != 0 { name += "Ctrl+" }
        if modifiers & 4 != 0 { name += "Alt+" }
        if modifiers & 2 != 0 { name += "Shift+" }
        return name + key
      }
    #endif
  }
#endif
