import AppKit
import Foundation
import VibeApplication
import VibeDomain
import VibePresentation
import VibeTerminalReading
import VibeTerminalUI

// What the models of VibePresentation are given on the Mac (#492): AppKit's answer to each port
// they take, as the initialisers the views, the composition and the tests have always called.

extension PermissionsModel {
  public convenience init(
    gate: FullDiskAccessGate,
    control: (any AgentRunnerControl)? = nil,
    restartHost: RestartAgentHost? = nil,
    now: @escaping @MainActor () -> Date = Date.init
  ) {
    self.init(
      gate: gate, control: control, restartHost: restartHost,
      // Opens outside: the constant address of System Settings' Full Disk Access.
      openURL: { NSWorkspace.shared.open($0) }, now: now)
  }
}

extension QuotaModel {
  public convenience init(
    service: AccountQuotaService = AccountQuotaService(), defaults: UserDefaults? = nil,
    watchInterval: Duration = .seconds(60), backgroundInterval: Duration = .seconds(600)
  ) {
    self.init(
      service: service, defaults: defaults, watchInterval: watchInterval,
      backgroundInterval: backgroundInterval, isApplicationActive: { NSApplication.shared.isActive }
    )
  }
}

extension UsageModel {
  public convenience init(
    service: UsageService, refreshInterval: Duration = .seconds(30),
    quotas: QuotaModel = QuotaModel(), defaults: UserDefaults? = nil
  ) {
    self.init(
      service: service, refreshInterval: refreshInterval, quotas: quotas, defaults: defaults,
      observingSleep: { SleepObserver(recorder: $0) })
  }
}

extension SessionAppearancePaletteModel {
  public convenience init(
    store: any SessionAppearancePaletteStore = InMemorySessionAppearancePaletteStore()
  ) {
    self.init(store: store, isDrawable: SymbolCatalog.isDrawable)
  }
}

extension AlertSoundLibraryModel {
  public convenience init(
    library: any AlertSoundLibrary, preferences: any AlertSoundPreferences,
    decoder: (any AlertSoundDecoding)? = nil,
    generators: (any AlertSoundGeneratorResolving)? = nil,
    installer: (any NotificationSoundInstalling)? = nil, player: (any AlertSoundPlaying)? = nil,
    rhythmPlayer: (any AlertRhythmPlaying)? = nil,
    systemAlertFile: @escaping @Sendable () -> URL? = AlertSoundLibraryModel.systemAlertFile,
    systemSoundsDirectory: URL? = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true),
    cacheDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "VibeManager-sounds", isDirectory: true),
    language: String = Locale.preferredLanguages.first ?? "en",
    now: @escaping @Sendable () -> Date = Date.init,
    diagnostics: any DiagnosticLog = NullDiagnosticLog()
  ) {
    self.init(
      library: library, preferences: preferences, decoder: decoder, generators: generators,
      installer: installer, player: player, rhythmPlayer: rhythmPlayer,
      systemAlertFile: systemAlertFile, systemSoundsDirectory: systemSoundsDirectory,
      cacheDirectory: cacheDirectory, language: language, now: now,
      diagnostics: diagnostics,
      announce: { Announcer.announce($0) })
  }
}

/// The avatars of the Mac: images of AppKit, decoded on the main thread as they always were.
public typealias AvatarLibraryModel = VibePresentation.AvatarLibraryModel<NSImage>

extension VibePresentation.AvatarLibraryModel where Image == NSImage {
  public convenience init(
    workshop: AvatarWorkshop, library: any AvatarLibrary,
    generators: (any AvatarGeneratorResolving)?,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.init(
      workshop: workshop, library: library, generators: generators, now: now,
      decode: NSImage.init(data:), announce: { Announcer.announce($0) })
  }
}

/// The project icons of the Mac, as images of AppKit.
public typealias SessionIconLibrary = VibePresentation.SessionIconLibrary<NSImage>

extension VibePresentation.SessionIconLibrary where Image == NSImage {
  public convenience init(store: (any SessionIconStore)? = nil) {
    self.init(store: store, decode: NSImage.init(data:))
  }
}

extension AvatarAnimator {
  public convenience init() {
    self.init(reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
}

extension NotesModel {
  convenience init(
    store: any SessionNotesStore = NoSessionNotes(),
    fileLocation: (@Sendable (SessionID) -> URL)? = nil,
    timing: NotesSaveTiming = NotesSaveTiming(),
    sleep: @escaping NotesSleep = { try await Task.sleep(for: $0) },
    now: @escaping @MainActor () -> Date = { Date() },
    opener: (any FileOpening)? = nil
  ) {
    self.init(
      store: store, fileLocation: fileLocation, timing: timing, sleep: sleep, now: now,
      opener: opener, makeContent: { AppKitNotesText() },
      isOptionKeyDown: { NSEvent.modifierFlags.contains(.option) },
      showInFileManager: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
      copy: { string in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
      })
  }
}

/// Tells the recorder when the Mac sleeps and wakes: the time between is not running time.
private final class SleepObserver: @unchecked Sendable {
  private var tokens: [NSObjectProtocol] = []

  init(recorder: UsageRecorder) {
    let center = NSWorkspace.shared.notificationCenter
    tokens.append(
      center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemWillSleep() }
      })
    tokens.append(
      center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) {
        _ in Task { await recorder.systemDidWake() }
      })
  }

  deinit {
    for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
  }
}

extension SessionLauncher {
  /// The launcher as the Mac runs it (#492): screens read back by SwiftTerm, and a refused link
  /// that beeps.
  public convenience init(
    supervisor: any TerminalSupervisor,
    repository: any SessionRepository,
    agents: any AgentProviderResolving,
    recorder: SessionRuntimeRecorder? = nil,
    usage: UsageRecorder? = nil,
    activity: TrackAgentActivity? = nil,
    reportActivity: ReportAgentActivity? = nil,
    provideTools: ProvideAgentTools? = nil,
    prepareLaunch: PrepareAgentLaunch? = nil,
    clock: any SessionClock = SystemSessionClock(),
    viewportTimeout: Duration = .milliseconds(500),
    diagnostics: Diagnostics = .disabled
  ) {
    self.init(
      supervisor: supervisor, repository: repository, agents: agents, recorder: recorder,
      usage: usage, activity: activity, reportActivity: reportActivity,
      provideTools: provideTools, prepareLaunch: prepareLaunch, clock: clock,
      viewportTimeout: viewportTimeout, diagnostics: diagnostics, screenReading: .swiftTerm,
      refuseLink: { NSSound.beep() })
  }
}

extension SessionTerminals {
  /// The side terminals as the Mac runs them (#492): a refused link beeps.
  public convenience init(
    supervisor: any TerminalSupervisor,
    store: any SessionTerminalsStore = InMemorySessionTerminalsStore(),
    inspector: any ShellProcessInspector = NoShellInspection(),
    probe: any WorkingDirectoryProbe = FileManagerWorkingDirectoryProbe(),
    recorder: SessionRuntimeRecorder? = nil,
    preferences: any TerminalPreferences = InMemoryTerminalPreferences(),
    clock: any SessionClock = SystemSessionClock(),
    diagnostics: Diagnostics = .disabled,
    viewportTimeout: Duration = .milliseconds(500),
    timing: Timing = Timing(),
    sessionFolder: @escaping @MainActor (SessionID) async -> String?
  ) {
    self.init(
      supervisor: supervisor, store: store, inspector: inspector, probe: probe,
      recorder: recorder, preferences: preferences, clock: clock, diagnostics: diagnostics,
      viewportTimeout: viewportTimeout, timing: timing, sessionFolder: sessionFolder,
      refuseLink: { NSSound.beep() })
  }
}
