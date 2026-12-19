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
      case .held(let holder):
        activateRunning(holder: holder)
        exit(0)
      case nil:
        break
      }
      #if os(Windows)
        // WinUIBackend keeps one instance per key, the process's name, and hands a second
        // launch's activation to the first (`AppInstance.redirectActivation`): a copy on a folder
        // of its own would be sent to the first copy and quit, and in the single-threaded
        // apartment of #756 that hand-over never ends. The lock is the rule: the key is this data
        // folder's identifier, so WinUI never redirects a launch the lock let through — the lock
        // held, or, when it could not be checked, a launch that goes on as the Mac's does.
        // Foundation reads the name too: the URL cache's folder and the default User-Agent take
        // it, which nothing of Polyvibe relies on.
        ProcessInfo.processInfo.processName = DesktopEnvironment.applicationIdentifier()
      #endif
    }

    #if os(Windows)
      /// The holder's window, found by its process — never by its title, which a test copy shares
      /// —, restored if minimized and brought forward. Windows lets this process do so: it was just
      /// started by the one in the foreground, as a double-click or the Start menu starts it.
      ///
      /// The first one may still be starting — its identifier not yet written, or its window not
      /// yet open, as a quick double-click finds it —: it is looked for during two seconds.
      private static func activateRunning(holder: Int32?) {
        var holder = holder
        for attempt in 0..<20 {
          if attempt > 0 {
            Thread.sleep(forTimeInterval: 0.1)
            if holder == nil, case .held(let written) = DesktopEnvironment.claimInstance() {
              holder = written
            }
          }
          guard let holder, let window = topLevelWindow(of: DWORD(holder)) else { continue }
          if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
          SetForegroundWindow(window)
          return
        }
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
      /// forward, and its window presents itself (`Shell.attach`). GTK reads the token from its
      /// display, which this launch opens without a window (`gtk_init_check`); without a display,
      /// the activation goes without a token. A launcher only (`G_APPLICATION_IS_LAUNCHER`): it
      /// never takes the identifier, even in the instant the first one has the lock but not yet
      /// its name on the bus — taking it then would leave the first one without a window.
      private static func activateRunning(holder _: Int32?) {
        let identifier = DesktopEnvironment.applicationIdentifier()
        _ = gtk_init_check()
        guard let application = gtk_application_new(identifier, G_APPLICATION_IS_LAUNCHER)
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
