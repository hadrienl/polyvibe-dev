import Foundation
import VibeApplication
import VibePersistence
import VibePresentation

/// What has another process keep a small file when the application stops dead (#905): a helper of
/// its own, or Windows Error Reporting. There is none on Linux.
@MainActor
public protocol CrashFileKeeper {
  /// From now on, in `folder`, which exists.
  func start(in folder: URL) -> CrashFileKeeping
  func stop()
}

public enum CrashFileKeeping: Sendable {
  case refused
  /// The helper did not start: Windows alone is left, which misses many crashes.
  case systemAlone
  case helper
}

/// The crash files of Windows (#905), kept while the detailed log is on and deleted when it is
/// turned off. They may hold fragments of the sessions, where the log never does: they are not
/// logs, and the export of diagnostics leaves them out.
@MainActor
final class CrashFiles {
  /// The helper writes in a folder of this name only (`crash_helper.c`).
  static let folderName = "CrashDumps"

  let folder: URL
  /// The system refused: the setting does not speak of files then.
  private(set) var isRefused = false
  private let keeper: any CrashFileKeeper
  private let diagnostics: Diagnostics

  init(dataFolder: URL, keeper: any CrashFileKeeper, diagnostics: Diagnostics) {
    folder = dataFolder.appendingPathComponent(Self.folderName, isDirectory: true)
    self.keeper = keeper
    self.diagnostics = diagnostics
  }

  var files: [URL] {
    let found =
      (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
      ?? []
    return found.filter { $0.pathExtension.lowercased() == "dmp" }
  }

  func set(_ isOn: Bool) {
    guard isOn else {
      keeper.stop()
      // The whole folder, a file cut short included.
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        // One is open in another program: deleted at the next launch.
        if !files.isEmpty { diagnostics.record(.lifecycle, .error, "crashFiles.notDeleted") }
      }
      return
    }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // The user alone reads it, as the rest of the data (#488).
    DataDirectoryPermissions.repair([folder])
    let keeping = keeper.start(in: folder)
    isRefused = keeping == .refused
    guard !isRefused else {
      diagnostics.record(.lifecycle, .error, "crashFiles.refused")
      return
    }
    if keeping == .systemAlone { diagnostics.record(.lifecycle, .error, "crashFiles.noHelper") }
    diagnostics.record(.lifecycle, .notice, "crashFiles.on", ["kept": .count(files.count)])
  }
}
