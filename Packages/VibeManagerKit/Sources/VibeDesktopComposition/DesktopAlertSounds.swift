import Foundation
import VibeApplication
import VibeDesktopSpeech
import VibePersistence
import VibePresentation

extension DesktopEnvironment {
  /// The alert sounds (#508), composed as the Mac composes them (#393). No trackpad plays their
  /// rhythm, and no notification finds a file of them: the application plays them itself.
  static func alertSounds(
    in dataFolder: URL, defaultsSuite: String?, agents: any AgentProviderResolving,
    player: any AlertSoundPlaying, diagnostics: any DiagnosticLog
  ) -> AlertSoundLibraryModel {
    let directory = dataFolder.appendingPathComponent("Sounds", isDirectory: true)
    return AlertSoundLibraryModel(
      library: FileAlertSoundLibrary(directory: directory),
      preferences: UserDefaultsAlertSoundPreferences(suiteName: defaultsSuite),
      decoder: DesktopAlertSoundDecoder(),
      generators: AgentAlertSoundGenerators(agents: agents),
      installer: nil, player: player, rhythmPlayer: nil, systemAlertFile: { nil },
      systemSoundsDirectory: systemSoundsDirectory,
      cacheDirectory: directory.appendingPathComponent("Shipped", isDirectory: true),
      language: Locale.preferredLanguages.first ?? "en", now: { Date() },
      diagnostics: diagnostics,
      announce: { Announcer.announce($0) })
  }

  /// Windows' own sounds. Linux's are files named after events, not for a person to choose from.
  private static var systemSoundsDirectory: URL? {
    #if os(Windows)
      let windows = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
      return URL(fileURLWithPath: windows, isDirectory: true)
        .appendingPathComponent("Media", isDirectory: true)
    #else
      return nil
    #endif
  }
}

/// Plays the alert sounds on the default output (#508), one at a time as the Mac does: another one
/// takes the place of the one still heard.
@MainActor
public final class DesktopAlertSoundPlayer: AlertSoundPlaying {
  private let beep: @MainActor () -> Void
  private var playing: Task<Void, Never>?

  public init(beep: @escaping @MainActor () -> Void) { self.beep = beep }

  public func play(_ url: URL) {
    playing?.cancel()
    playing = Task { try? await AlertSoundOutput.play(url) }
  }

  public func playSystemAlert() {
    playing?.cancel()
    playing = Task { [beep] in
      do {
        try await AlertSoundOutput.playSystemAlert()
      } catch {
        if !Task.isCancelled { beep() }
      }
    }
  }
}
