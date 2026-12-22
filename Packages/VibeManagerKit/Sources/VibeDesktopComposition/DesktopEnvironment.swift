import Foundation
import VibeAgents
import VibeApplication
import VibeDesktopSpeech
import VibeDomain
import VibeGit
import VibeMarkdown
import VibePersistence
import VibePresentation
import VibeTerminal
import VibeTerminalReading

/// The application of Windows and Linux, composed (#493): what `AppEnvironment` does on the Mac,
/// every port wired to what answers it on these systems.
///
/// The same stores, in the same files, as the Mac: the sessions, their notes, the layout and its
/// selection, the runtime document that tells a quit from a crash, and a terminal host started
/// from the application's own executable (ADR 0017, #502). What is not composed yet — the web
/// view, the extra accounts and the endpoints, the archive rules, the onboarding's preferences,
/// the import of the agents' conversations, avatars, the companion, and more — is
/// listed in ADR 0047, "Application shell (#493)", each with its ticket of #481.
@MainActor
public final class DesktopEnvironment {
  /// What differs between the application and a test that composes it.
  public struct Configuration {
    public enum HostLaunch {
      /// The application's own executable, unless `VIBE_TERMINAL_HOST=off`.
      case bundled
      /// No host is ever started: every terminal runs in the application.
      case none
    }

    /// Read for `VIBE_DATA_DIRECTORY`, `VIBE_TERMINAL_HOST` and the agents' own variables.
    public var environment: [String: String]
    public var hostLaunch: HostLaunch
    /// The agents offered. `nil` is Claude Code, Codex and Antigravity, and the mock when enabled.
    public var providers: ((any DiagnosticLog) -> [any AgentProvider])?
    /// The user defaults suite of an isolated copy. `nil` derives it from the environment.
    public var defaultsSuite: String?
    /// What hears and speaks, given the folder of its models. `nil` is the system's (#511).
    public var speech: (@MainActor (URL) -> DesktopSpeech)?

    public init(
      environment: [String: String] = ProcessInfo.processInfo.environment,
      hostLaunch: HostLaunch = .bundled,
      providers: ((any DiagnosticLog) -> [any AgentProvider])? = nil,
      defaultsSuite: String? = nil,
      speech: (@MainActor (URL) -> DesktopSpeech)? = nil
    ) {
      self.environment = environment
      self.hostLaunch = hostLaunch
      self.providers = providers
      self.defaultsSuite = defaultsSuite
      self.speech = speech
    }
  }

  public let appModel: AppModel
  /// The dictation's microphone, which may go while it is heard (#511).
  public internal(set) var microphone: (any InterruptibleRecording)?
  public let diagnostics: Diagnostics
  /// Where this copy keeps what it writes.
  public let dataDirectory: URL
  /// The user defaults suite of an isolated copy, `nil` for the application's own defaults.
  public let defaultsSuite: String?
  public let terminalSupervisor: HostedTerminalSupervisor
  public let launcher: SessionLauncher
  /// Each session's drawer of side terminals (#43).
  public let terminals: SessionTerminals
  private let activityTracker: TrackAgentActivity
  private let prepareForQuit: PrepareForQuit
  private let detachForQuit: DetachForQuit

  public init(
    configuration: Configuration = Configuration(), hooks: DesktopHooks = DesktopHooks(),
    imageCodec: (any ImageCodec)? = nil, registerFont: (@Sendable (URL) -> Bool)? = nil,
    hasFont: @escaping @Sendable (String) -> Bool = { _ in false },
    projectIcons: any ProjectIconFinding = NoProjectIcons()
  ) {
    let data = Self.dataLocation(
      environment: configuration.environment,
      defaultsSuite: configuration.defaultsSuite
        ?? configuration.environment["VIBE_DEFAULTS_SUITE"].flatMap { $0.isEmpty ? nil : $0 })
    let dataFolder = data.folder
    dataDirectory = dataFolder
    defaultsSuite = data.defaultsSuite
    // Owner only, before anything is read from them (#488): `0700` on Linux, an access list of
    // the user alone on Windows.
    let repaired = DataDirectoryPermissions.repair([
      dataFolder, data.notes, data.journal, data.usage, data.logs, data.icons, data.drops,
      data.terminals, data.bookmarks,
    ])
    let diagnosticsLocation = DiagnosticsLocation(directory: data.logs)
    let (diagnostics, _) = Diagnostics.standard(
      location: diagnosticsLocation, origin: .app)
    self.diagnostics = diagnostics
    diagnostics.log.record(
      DiagnosticEvent(
        .lifecycle, .notice, "app.launched",
        fields: ApplicationFacts.current().launchFields + [
          ("isolatedData", .flag(data.defaultsSuite != nil))
        ]))
    if !repaired.isEmpty {
      diagnostics.record(
        .store, .notice, "store.permissionsRepaired", ["count": .count(repaired.count)])
    }
    let repository = FileSessionRepository(storeURL: data.store, diagnostics: diagnostics.log)
    let notes = FileSessionNotesStore(directory: data.notes, diagnostics: diagnostics)
    let agentHomes = AgentHomes()
    let transcriptLocations = TranscriptLocationCache(
      locator: AgentTranscriptLocator(homes: agentHomes))
    let loginShell = LoginShellEnvironment(
      inherited: configuration.environment, probe: SystemProcessProbe())
    let approvals = UserDefaultsAgentApprovalPreferences(suiteName: data.defaultsSuite)
    let providers =
      configuration.providers?(diagnostics.log)
      ?? Self.providers(
        environment: configuration.environment, diagnostics: diagnostics.log,
        transcriptLocations: transcriptLocations, shell: loginShell, approvals: approvals,
        accountFolders: { agentHomes.accountFolders })
    let registry = AgentProviderRegistry(providers: providers)
    // One host per data directory, started from this executable (#502).
    let hostLocation = TerminalHostLocation(dataDirectory: Self.canonicalFolder(dataFolder))
    let supervisor = HostedTerminalSupervisor(
      configuration: HostedTerminalSupervisor.Configuration(
        location: hostLocation,
        launcher: Self.hostLauncher(
          configuration.hostLaunch, logDirectory: data.logs,
          environment: configuration.environment),
        verifier: TerminalHost.defaultVerifier(),
        diagnostics: diagnostics))
    terminalSupervisor = supervisor
    // Claimed first, so that no other instance sweeps it; the sweep leaves live ones alone (#437).
    hostLocation.claim()
    let runtimeRoot = hostLocation.directory.deletingLastPathComponent()
    let ownRuntime = hostLocation.directory
    Task.detached(priority: .background) {
      TerminalHostCleanup.removeAbandoned(in: runtimeRoot, keeping: ownRuntime)
    }
    let runtimeStore = FileSessionRuntimeStateStore(url: data.runtime)
    let recorder = SessionRuntimeRecorder(store: runtimeStore)
    let usageLedger = FileUsageLedger(directory: data.usage)
    let usageTracking = FileUsageTrackingStore(directory: data.usage)
    let usageRecorder = UsageRecorder(ledger: usageLedger, tracking: usageTracking)
    let usageReader = AgentUsageReader(locator: AgentTranscriptLocator(homes: agentHomes))
    let prices = dataFolder.appendingPathComponent("Prices", isDirectory: true)
    let modelPrices = ModelPriceUpdater(
      fetcher: URLSessionModelPriceFetcher(),
      store: FileModelPriceStore(directory: prices),
      bundled: FileModelPriceStore.bundled())
    let asidePreferences = UserDefaultsAsidePreferences(suiteName: data.defaultsSuite)
    let usage = UsageService(
      recorder: usageRecorder,
      ledger: usageLedger,
      tracking: usageTracking,
      tokenStore: FileTokenUsageStore(directory: data.usage),
      reader: usageReader,
      contextReader: usageReader,
      prices: modelPrices,
      rates: ExchangeRateUpdater(
        fetcher: URLSessionExchangeRateFetcher(),
        store: FileExchangeRateStore(directory: prices),
        bundled: FileExchangeRateStore.bundled()))
    let activityTracker = TrackAgentActivity(
      logs: FileAgentActivityLog(
        directory: dataFolder.appendingPathComponent("AgentActivity", isDirectory: true)),
      store: FileAgentActivityStateStore(
        url: dataFolder.appendingPathComponent("agent-activity.json", isDirectory: false)))
    self.activityTracker = activityTracker
    let hookConsents = UserDefaultsAgentHookConsentStore(suiteName: data.defaultsSuite)
    let worktreeLocations = UserDefaultsWorktreeLocationPreferences(suiteName: data.defaultsSuite)
    // No web view yet (#506): the agents are given no browser tools, and no coordination tools,
    // which go through the same bridge.
    let provideTools = ProvideAgentTools(
      agents: registry, setup: { nil }, worktrees: { worktreeLocations.worktreeLocations })
    let launcher = SessionLauncher(
      supervisor: supervisor,
      repository: repository,
      agents: registry,
      recorder: recorder,
      usage: usageRecorder,
      activity: activityTracker,
      reportActivity: ReportAgentActivity(
        agents: registry, tracker: activityTracker, consents: hookConsents,
        diagnostics: diagnostics),
      provideTools: provideTools,
      prepareLaunch: PrepareAgentLaunch(agents: registry),
      diagnostics: diagnostics,
      screenReading: .swiftTerm,
      refuseLink: hooks.beep)
    self.launcher = launcher
    prepareForQuit = PrepareForQuit(repository: repository, runtime: launcher, recorder: recorder)
    detachForQuit = DetachForQuit(
      repository: repository, runtime: launcher, handOff: launcher, host: supervisor,
      recorder: recorder)
    // Full Disk Access is granted outside the Mac (#488): the gate answers so at once.
    let permissions = PermissionsModel(
      gate: FullDiskAccessGate(
        probe: TCCFullDiskAccessProbe(),
        preferences: UserDefaultsPermissionPreferences(suiteName: data.defaultsSuite),
        current: nil,
        identity: SecCodeIdentityReader(),
        runner: supervisor),
      control: supervisor,
      restartHost: RestartAgentHost(
        repository: repository, runtime: launcher, recorder: recorder, control: supervisor),
      openURL: hooks.openURL)
    let terminals = SessionTerminals(
      supervisor: supervisor,
      store: FileSessionTerminalsStore(directory: data.terminals),
      inspector: Self.shellInspector(),
      recorder: recorder,
      preferences: UserDefaultsTerminalPreferences(suiteName: data.defaultsSuite),
      diagnostics: diagnostics,
      sessionFolder: { [repository] id in
        guard let session = try? await repository.session(id: id) else { return nil }
        return RestartSession.workingDirectoryPath(of: session)
      },
      refuseLink: hooks.beep)
    self.terminals = terminals
    let transcripts = AgentTranscriptReader(locations: transcriptLocations)
    let journal = SessionJournalModel(
      monitor: SessionJournalMonitor(
        store: FileSessionJournalStore(directory: data.journal),
        reader: SessionJournalReader(homes: agentHomes),
        repositories: GitRepositoryIdentityResolver(
          git: ProcessGitCommandRunner(timeout: .seconds(10), diagnostics: diagnostics.log)),
        events: Self.fileChangeObserver(diagnostics: diagnostics.log),
        repository: repository))
    // The transcripts, read to be shown and never kept (#38). Their themes and the bookmarks'
    // measure come with the conversation's view (#495).
    let themeDirectory = dataFolder.appendingPathComponent("Themes", isDirectory: true)
    let fonts = registerFont.map {
      GoogleThemeFonts(
        directory: themeDirectory.appendingPathComponent("Fonts"),
        diagnostics: diagnostics, hasFont: hasFont, register: $0)
    }
    let images = imageCodec.map {
      FileThemeImageStore(
        directory: themeDirectory.appendingPathComponent("Images"),
        diagnostics: diagnostics, codec: $0)
    }
    let conversations = ConversationWorkspace(
      follow: FollowConversation(
        agents: registry, tail: FileTranscriptTail(diagnostics: diagnostics.log),
        hint: { [activityTracker] id in await activityTracker.sourceEvent(for: id) },
        current: { [repository] id in try? await repository.session(id: id) }),
      store: UserDefaultsConversationAppearanceStore(suiteName: data.defaultsSuite),
      agents: registry,
      themes: ConversationThemesModel(
        library: FileConversationThemeLibrary(
          directory: themeDirectory, diagnostics: diagnostics, fonts: fonts, images: images),
        generators: AgentThemeGenerators(agents: registry), fonts: fonts, images: images,
        pictureAgents: AgentAvatarGenerators(agents: registry),
        diagnostics: diagnostics, isFontInstalled: { hasFont($0) }, fontsDidChange: {},
        announce: { Announcer.announce($0) }),
      commands: AgentCommandCatalog(diagnostics: diagnostics.log),
      bookmarks: FileConversationBookmarkStore(directory: data.bookmarks),
      makeModel: { id in
        let model = ConversationModel(sessionID: id, measureUnits: { _ in [] })
        let defaults = UserDefaults(suiteName: data.defaultsSuite) ?? .standard
        let key = "composer.draft.\(id)"
        model.draft = defaults.string(forKey: key) ?? ""
        model.draftChanged = { text in
          if text.isEmpty {
            defaults.removeObject(forKey: key)
          } else {
            defaults.set(text, forKey: key)
          }
        }
        return model
      },
      releaseSaid: { MarkdownCache.shared.removeAll() })
    launcher.commandTyped = { [weak conversations] id, command in
      conversations?.commandTyped(command, in: id)
    }
    let requestPreferences = UserDefaultsRequestPreferences(suiteName: data.defaultsSuite)
    let defaults = UserDefaults(suiteName: data.defaultsSuite)
    appModel = AppModel(
      repository: repository,
      recovery: repository,
      agents: registry,
      launcher: launcher,
      recentFolderStore: UserDefaultsRecentFolderStore(suiteName: data.defaultsSuite),
      layout: WorkspaceLayoutController(
        store: UserDefaultsWorkspaceLayoutStore(suiteName: data.defaultsSuite)),
      permissions: permissions,
      runtimeRecorder: recorder,
      terminalHost: supervisor,
      gitReader: ReadSessionGit(
        branches: ReadSessionBranchReport(
          reader: GitActivityReader(git: ProcessGitCommandRunner(diagnostics: diagnostics.log)),
          transcripts: transcripts),
        statuses: GitStatusReader(
          git: ProcessGitCommandRunner(timeout: .seconds(30), diagnostics: diagnostics.log))),
      closePreferences: UserDefaultsSessionClosePreferences(suiteName: data.defaultsSuite),
      notesStore: notes,
      notesFileLocation: { notes.fileURL(for: $0) },
      quitPreferences: UserDefaultsQuitPreferences(suiteName: data.defaultsSuite),
      templateRepository: FilePromptTemplateRepository(storeURL: data.templates),
      templateExchange: PromptTemplateExchangeCodec(),
      usage: UsageModel(
        service: usage,
        quotas: QuotaModel(defaults: defaults, isApplicationActive: hooks.isApplicationActive),
        defaults: defaults, observingSleep: { _ in nil }),
      activityTracker: activityTracker,
      hookConsents: hookConsents,
      answerRequest: AnswerAgentRequest(
        tracker: activityTracker,
        write: { [weak launcher] id, bytes in await launcher?.writeAnswer(bytes, to: id) ?? false },
        lastOutput: { [weak launcher] id in await launcher?.lastOutput(of: id) },
        screen: { [weak launcher] id in await launcher?.screen(of: id) },
        redraw: { [weak launcher] id in await launcher?.redrawScreenIfTrimmed(of: id) ?? false },
        diagnostics: diagnostics, confirmsDelivery: true),
      requestPreferences: requestPreferences,
      agentUpdatePreferences: UserDefaultsAgentUpdatePreferences(suiteName: data.defaultsSuite),
      approvalPreferences: approvals,
      terminals: terminals,
      ticketContext: ReadTicketContext(
        git: ProcessGitCommandRunner(timeout: .seconds(10), diagnostics: diagnostics.log)),
      ticketResolvers: FileTicketResolverRepository(storeURL: data.ticketResolvers),
      ticketTitlePreferences: UserDefaultsTicketTitlePreferences(suiteName: data.defaultsSuite),
      diagnostics: diagnostics,
      conversations: conversations,
      archiveDiagnostics: { files, date in ZipArchiveWriter.archive(files, at: date) },
      journal: journal,
      folderLabels: FileFolderLabelStore(url: data.folders),
      projectIcons: projectIcons,
      iconStore: FileSessionIconStore(directory: data.icons),
      dropStore: FileSessionDropStore(directory: data.drops),
      appearancePalette: UserDefaultsSessionAppearancePaletteStore(suiteName: data.defaultsSuite),
      coordination: CoordinationModel(
        store: FileCoordinationStore(
          directory: dataFolder.appendingPathComponent("Coordination", isDirectory: true)),
        preferences: UserDefaultsCoordinationPreferences(suiteName: data.defaultsSuite)),
      worktrees: WorktreesModel(preferences: worktreeLocations),
      conversationHandover: ConversationHandoverExporter(
        directory: dataFolder.appendingPathComponent("Handovers"),
        locations: transcriptLocations),
      askAside: AskAside(
        agents: registry,
        directory: dataFolder.appendingPathComponent("Asides", isDirectory: true),
        preferences: asidePreferences,
        prices: { await modelPrices.current() },
        toolServers: { [] }),
      asidePreferences: asidePreferences,
      beep: hooks.beep,
      platform: .desktop(hooks))
    appModel.applicationName = "Polyvibe"
    let speechModels = dataFolder.appendingPathComponent("SpeechModels", isDirectory: true)
    compose(
      configuration.speech?(speechModels)
        ?? .ofThisSystem(models: speechModels, environment: configuration.environment),
      hooks: hooks)
  }

  /// The session the layout kept as selected, read from its store as the model will read it at
  /// load: what the last launch left, for a check that it is still there (#493).
  public func storedSelection() async -> SessionID? {
    await UserDefaultsWorkspaceLayoutStore(suiteName: defaultsSuite).load().selectedSessionID
  }

  /// Sessions whose agent could be left running when the application quits.
  public var hostedRunningCount: Int {
    launcher.hostedRunningCount
  }

  /// Everything quitting owes the next launch, in the order the Mac's composition pays it
  /// (`AppEnvironment.shutdown`), without what is not composed here.
  public func shutdown(keepingAgentsRunning: Bool) async {
    diagnostics.record(
      .lifecycle, .notice, "app.quit",
      [
        "route": .token(keepingAgentsRunning ? "keepRunning" : "stopAll"),
        "hosted": .count(hostedRunningCount), "inProcess": .count(launcher.inProcessRunningCount),
      ])
    // What was typed in the notes first: the window asks about what could not be written (#498).
    _ = await appModel.notes.flushAll(deadline: .seconds(2))
    appModel.archiveRules?.stop()
    await appModel.layout.flush()
    await appModel.stopWatching()
    appModel.answerHookConsent(.undecided)
    await appModel.stopRestoring()
    await activityTracker.flush()
    await terminals.flush()
    if keepingAgentsRunning {
      await detachForQuit()
      synchronizeDefaults()
      diagnostics.flush()
      return
    }
    await prepareForQuit()
    await launcher.stopAll()
    await terminalSupervisor.stopAll(gracePeriod: .seconds(3))
    await terminalSupervisor.relinquish(keepRunning: false)
    synchronizeDefaults()
    diagnostics.flush()
  }

  /// The user defaults written to their file before the process ends. On the Mac, `cfprefsd`
  /// keeps what an application set whatever happens to it; swift-corelibs-foundation writes the
  /// file only when asked, and a process that ends right after the layout's last save would leave
  /// it — the selection with it — unwritten.
  private func synchronizeDefaults() {
    UserDefaults.standard.synchronize()
    if let defaultsSuite { UserDefaults(suiteName: defaultsSuite)?.synchronize() }
  }

  /// The runtime directory of the data this process would open: where its instance lock is (#436).
  nonisolated public static func hostLocation(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> TerminalHostLocation {
    TerminalHostLocation(dataDirectory: canonicalFolder(dataDirectory(environment: environment)))
  }

  /// The data folder this process would open.
  nonisolated public static func dataDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    dataLocation(environment: environment, defaultsSuite: nil).folder
  }

  /// The application's own executable, started with `--terminal-host`; none with
  /// `VIBE_TERMINAL_HOST=off`, every terminal then running in the application.
  private static func hostLauncher(
    _ launch: Configuration.HostLaunch, logDirectory: URL, environment: [String: String]
  ) -> (any TerminalHostLaunching)? {
    switch launch {
    case .none:
      return nil
    case .bundled:
      guard environment["VIBE_TERMINAL_HOST"] != "off" else { return nil }
      return ExecutableTerminalHostLauncher.bundled(logDirectory: logDirectory)
    }
  }

  private static func shellInspector() -> any ShellProcessInspector {
    #if os(Windows)
      WindowsShellProcessInspector()
    #elseif os(Linux)
      LinuxShellProcessInspector()
    #else
      NoShellInspection()
    #endif
  }

  private static func fileChangeObserver(
    diagnostics: any DiagnosticLog
  ) -> (any FileChangeObserving)? {
    #if os(Windows)
      WindowsFileChangeObserver()
    #elseif os(Linux)
      InotifyFileChangeObserver(diagnostics: diagnostics)
    #else
      nil
    #endif
  }

  /// Claude Code, Codex and Antigravity, as on the Mac; `VIBE_ENABLE_MOCK_AGENT=only` offers the
  /// mock alone, with the options `VIBE_MOCK_AGENT_OPTIONS` gives its script: `--hold`, for the
  /// interface proofs that write to it (#511).
  private static func providers(
    environment: [String: String], diagnostics: any DiagnosticLog,
    transcriptLocations: TranscriptLocationCache, shell: LoginShellEnvironment,
    approvals: any AgentApprovalPreferences,
    accountFolders: @escaping @Sendable () -> Set<String>
  ) -> [any AgentProvider] {
    if environment["VIBE_ENABLE_MOCK_AGENT"] == "only" {
      let options = environment["VIBE_MOCK_AGENT_OPTIONS"]?.split(separator: " ").map(String.init)
      return [MockAgentProvider(environment: environment, behaviour: options ?? [])]
    }
    shell.warmUp()
    var providers: [any AgentProvider] = [
      ClaudeCodeAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        transcriptLocations: transcriptLocations, accountFolders: accountFolders),
      CodexAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        transcriptLocations: transcriptLocations, accountFolders: accountFolders,
        approvalPreferences: approvals),
      AntigravityAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        approvalPreferences: approvals),
    ]
    if MockAgentProvider.isEnabled(environment: environment) {
      providers.append(MockAgentProvider(environment: environment))
    }
    return providers
  }
}
