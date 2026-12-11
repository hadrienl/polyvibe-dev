import Foundation
import VibeApplication
import VibeDomain
import VibePersistence

/// Where this copy of the application keeps what it writes: the Mac's names, in the folder
/// Foundation gives each platform (#488) — `%LOCALAPPDATA%` on Windows, `$XDG_DATA_HOME` on Linux.
///
/// `VIBE_DATA_DIRECTORY`, an absolute path of the platform, points a second copy at a folder of its
/// own, as on the Mac.
struct DesktopDataLocation {
  let store: URL
  let runtime: URL
  let notes: URL
  let journal: URL
  let templates: URL
  let ticketResolvers: URL
  let usage: URL
  let logs: URL
  let folders: URL
  let icons: URL
  let drops: URL
  let defaultsSuite: String?

  /// The folder of the store: the runtime directory, the terminal host and the other files.
  var folder: URL { store.deletingLastPathComponent() }
  var terminals: URL { folder.appendingPathComponent("Terminals", isDirectory: true) }
  var bookmarks: URL { folder.appendingPathComponent("Bookmarks", isDirectory: true) }
}

extension DesktopEnvironment {
  nonisolated static func dataLocation(
    environment: [String: String], defaultsSuite: String?
  ) -> DesktopDataLocation {
    guard let directory = environment["VIBE_DATA_DIRECTORY"], LocalPath.isAbsolute(directory)
    else {
      return DesktopDataLocation(
        store: FileSessionRepository.defaultStoreURL(),
        runtime: FileSessionRuntimeStateStore.defaultURL(),
        notes: FileSessionNotesStore.defaultDirectory(),
        journal: FileSessionJournalStore.defaultDirectory(),
        templates: FilePromptTemplateRepository.defaultStoreURL(),
        ticketResolvers: FileTicketResolverRepository.defaultStoreURL(),
        usage: UsageStorage.defaultDirectory(),
        logs: DiagnosticsLocation.standard().directory,
        folders: FileFolderLabelStore.defaultURL(),
        icons: FileSessionIconStore.defaultDirectory(),
        drops: FileSessionDropStore.defaultDirectory(),
        defaultsSuite: defaultsSuite)
    }
    let folder = URL(fileURLWithPath: directory, isDirectory: true)
    return DesktopDataLocation(
      store: folder.appendingPathComponent("sessions.json"),
      runtime: folder.appendingPathComponent("runtime.json"),
      notes: folder.appendingPathComponent("Notes", isDirectory: true),
      journal: folder.appendingPathComponent("Journal", isDirectory: true),
      templates: folder.appendingPathComponent("templates.json"),
      ticketResolvers: folder.appendingPathComponent("ticket-resolvers.json"),
      usage: folder.appendingPathComponent("Usage", isDirectory: true),
      logs: folder.appendingPathComponent("Logs", isDirectory: true),
      folders: folder.appendingPathComponent("folders.json"),
      icons: folder.appendingPathComponent("Icons", isDirectory: true),
      drops: folder.appendingPathComponent("Drops", isDirectory: true),
      defaultsSuite: defaultsSuite ?? "com.hadrienl.VibeManager.isolated")
  }
}
