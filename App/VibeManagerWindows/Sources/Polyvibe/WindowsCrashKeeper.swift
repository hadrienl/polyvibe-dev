#if os(Windows)
  import CCrashFiles
  import Foundation
  import VibeDesktopComposition

  /// Has `PolyvibeCrash.exe` wait for Polyvibe to stop dead, and Windows Error Reporting call
  /// `PolyvibeCrash.dll` when that one was not told (#905).
  @MainActor
  final class WindowsCrashKeeper: CrashFileKeeper {
    private let module: String

    /// `nil` where the helper is not beside the executable: a build that was not packaged.
    init?() {
      let folder = Bundle.main.executableURL?.deletingLastPathComponent()
      guard let file = folder?.appendingPathComponent("PolyvibeCrash.dll"),
        FileManager.default.fileExists(atPath: file.path), let path = Self.native(file)
      else { return nil }
      module = path
    }

    func start(in folder: URL) -> CrashFileKeeping {
      guard let folder = Self.native(folder) else { return .refused }
      let keeper = module.withCString(encodedAs: UTF16.self) { module in
        folder.withCString(encodedAs: UTF16.self) { polyvibe_crash_files_start(module, $0) }
      }
      switch keeper {
      case POLYVIBE_CRASH_HELPER: return .helper
      case POLYVIBE_CRASH_WINDOWS_ALONE: return .systemAlone
      default: return .refused
      }
    }

    func stop() { module.withCString(encodedAs: UTF16.self) { polyvibe_crash_files_stop($0) } }

    /// With Windows' separators, and none at the end.
    private static func native(_ url: URL) -> String? {
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }.map {
        var path = $0.replacingOccurrences(of: "/", with: "\\")
        while path.hasSuffix("\\") { path.removeLast() }
        return path
      }
    }
  }
#endif
