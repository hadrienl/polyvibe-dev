#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition
  import VibeTerminal

  #if os(Windows)
    import WinSDK
  #elseif os(Linux)
    import CGtk
  #endif

  /// One application per data folder (#436, #493), as on the Mac's `SingleInstance`: a second one
  /// launched on the same data leaves before it has composed anything — before it could reach the
  /// first one's terminal host —, and brings the first one's window forward.
  ///
  /// Unlike the Mac it says nothing: launching an application that is already open shows its
  /// window, on Windows as on GNOME and KDE, and the window coming forward is the answer.
  enum SingleInstance {
    /// Held for the whole life of the process.
    nonisolated(unsafe) private static var lock: ApplicationInstanceLock?

    static func claim() {
      switch DesktopEnvironment.claimInstance() {
      case .acquired(let held):
        lock = held
        #if os(Windows)
          // WinUIBackend keeps one instance per key, the process's name, and hands a second
          // launch's activation to the first (`AppInstance.redirectActivation`): a copy on a folder
          // of its own would be sent to the first copy and quit, and in the single-threaded
          // apartment of #756 that hand-over never ends. The lock is the rule: the key is this data
          // folder's identifier, which no other process can hold, so WinUI never redirects, and a
          // process that reaches WinUI is always the first on its data.
          ProcessInfo.processInfo.processName = DesktopEnvironment.applicationIdentifier()
        #endif
      case .held(let holder):
        activateRunning(holder: holder)
        exit(0)
      case nil:
        break
      }
    }

    #if os(Windows)
      /// The holder's window, found by its process — never by its title, which a test copy shares
      /// —, restored if minimized and brought forward. Windows lets this process do so: it was just
      /// started by the one in the foreground, as a double-click or the Start menu starts it.
      private static func activateRunning(holder: Int32?) {
        guard let holder, let window = topLevelWindow(of: DWORD(holder)) else { return }
        if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
        SetForegroundWindow(window)
      }

      private final class WindowSearch {
        let process: DWORD
        var window: HWND?

        init(process: DWORD) {
          self.process = process
        }
      }

      private static func topLevelWindow(of process: DWORD) -> HWND? {
        let search = WindowSearch(process: process)
        let parameter = LPARAM(Int(bitPattern: Unmanaged.passUnretained(search).toOpaque()))
        withExtendedLifetime(search) {
          _ = EnumWindows(
            { window, parameter in
              guard let window, let pointer = UnsafeRawPointer(bitPattern: Int(parameter)) else {
                return true
              }
              let search = Unmanaged<WindowSearch>.fromOpaque(pointer).takeUnretainedValue()
              var owner: DWORD = 0
              GetWindowThreadProcessId(window, &owner)
              guard owner == search.process, IsWindowVisible(window),
                GetWindow(window, UINT(GW_OWNER)) == nil
              else { return true }
              search.window = window
              return false
            }, parameter)
        }
        return search.window
      }
    #elseif os(Linux)
      /// The first one, reached by its identifier on the session bus as GNOME and KDE reach an
      /// application they launch again: GTK hands it this launch's activation token
      /// (`XDG_ACTIVATION_TOKEN`, `DESKTOP_STARTUP_ID`), with which Wayland lets its window come
      /// forward, and its window presents itself (`Shell.attach`). Nothing is opened here: the
      /// application is only registered, which on a bus where the first one is does not start GTK.
      private static func activateRunning(holder _: Int32?) {
        let identifier = DesktopEnvironment.applicationIdentifier()
        guard let application = gtk_application_new(identifier, GApplicationFlags(rawValue: 0))
        else { return }
        let gApplication = UnsafeMutableRawPointer(application)
          .assumingMemoryBound(to: GApplication.self)
        defer { g_object_unref(UnsafeMutableRawPointer(application)) }
        guard g_application_register(gApplication, nil, nil) != 0,
          g_application_get_is_remote(gApplication) != 0
        else { return }
        g_application_activate(gApplication)
        if let connection = g_application_get_dbus_connection(gApplication) {
          g_dbus_connection_flush_sync(connection, nil, nil)
        }
      }
    #endif
  }
#endif
