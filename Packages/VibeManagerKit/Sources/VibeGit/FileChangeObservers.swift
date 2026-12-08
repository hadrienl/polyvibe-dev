import VibeApplication

/// The file system's own observer, for the composition: FSEvents on the Mac,
/// `ReadDirectoryChangesW` on Windows, inotify on Linux (#486).
public enum FileChangeObservers {
  /// `diagnostics` hears when inotify's watches run out and Linux looks instead.
  public static func native(diagnostics: any DiagnosticLog = NullDiagnosticLog())
    -> any FileChangeObserving
  {
    #if os(macOS)
      return FSEventsFileChangeObserver()
    #elseif os(Windows)
      return WindowsFileChangeObserver()
    #else
      return InotifyFileChangeObserver(diagnostics: diagnostics)
    #endif
  }
}
