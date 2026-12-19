import Foundation
import VibeTerminal

/// One application per data folder (#436, #493), as on the Mac: the lock of
/// `ApplicationInstanceLock` in the folder's runtime directory, taken before anything is composed, and the identifier the
/// desktop knows the application by. Read before anything runs on the main actor, hence
/// `nonisolated`: `SingleInstance.claim()` starts the process.
extension DesktopEnvironment {
  /// The application's own identifier: its GTK application, its D-Bus name, its `.desktop` file
  /// and the class of its windows on Linux.
  nonisolated public static let applicationIdentifier = "com.hadrienl.VibeManager"

  /// The identifier of the copy this process is: the application's, or for a copy on a folder of
  /// its own (`VIBE_DATA_DIRECTORY`), one of that folder's. Linux's desktop lets one process own an
  /// identifier on the session bus and hands it a second launch: copies on different data run side
  /// by side, as the lock lets them, and a second launch on the same data reaches the first.
  nonisolated public static func applicationIdentifier(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String {
    let location = dataLocation(environment: environment, defaultsSuite: nil)
    guard location.defaultsSuite != nil else { return applicationIdentifier }
    // The folder as the lock sees it (`canonicalFolder`), so that two launches the lock takes for
    // one have one identifier; and the application's own folder, named, is the application's.
    var usual = environment
    usual["VIBE_DATA_DIRECTORY"] = nil
    let folder = canonicalFolder(location.folder).path
    let usualFolder = canonicalFolder(dataLocation(environment: usual, defaultsSuite: nil).folder)
    guard folder != usualFolder.path else { return applicationIdentifier }
    return applicationIdentifier + ".Isolated.d" + stableHash(folder)
  }

  /// One data folder, however it is named: a link followed and, on Windows, whose file systems
  /// ignore it, the case — `C:\Data` and `c:\data` are one folder. The lock, the terminal host
  /// and the identifier are all keyed on it: they never disagree on which launches share data.
  nonisolated static func canonicalFolder(_ folder: URL) -> URL {
    let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
    #if os(Windows)
      return URL(fileURLWithPath: resolved.path.lowercased(), isDirectory: true)
    #else
      return resolved
    #endif
  }

  /// Takes the lock of this process's data folder, or says which process holds it; `nil` when it
  /// could not be checked, and the launch goes on.
  nonisolated public static func claimInstance(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> ApplicationInstanceLock.Outcome? {
    ApplicationInstanceLock.acquire(at: hostLocation(environment: environment))
  }

  /// FNV-1a, in hexadecimal: the same from one launch to the next, which `Hasher` is not.
  nonisolated static func stableHash(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100_0000_01b3
    }
    let digits = String(hash, radix: 16)
    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}
