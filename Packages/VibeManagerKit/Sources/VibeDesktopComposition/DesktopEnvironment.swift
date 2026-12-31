import Foundation
import VibeAgents
import VibeApplication
import VibeBrowser
import VibeConversationDocument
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
/// from the application's own executable (ADR 0017, #502). What is not composed yet — the
/// extra accounts and the endpoints, the archive's reports, the onboarding's preferences, the
/// import of the agents' conversations, the companion, and more — is listed in ADR 0047,
/// "Application shell (#493)", each with its ticket of #481.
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
    /// The program an agent starts to reach its tools and, on Windows, to report its activity
    /// (#505): this executable. `nil` gives it no tools.
    public var agentHelperExecutable: String?
    /// What hears and speaks, given the folder of its models. `nil` is the system's (#511).
    public var speech: (@MainActor (URL) -> DesktopSpeech)?
    /// What plays the alert sounds. `nil` is the system's output (#508).
    public var alertSoundPlayer: (any AlertSoundPlaying)?

    public init(
      environment: [String: String] = ProcessInfo.processInfo.environment,
      hostLaunch: HostLaunch = .bundled,
      providers: ((any DiagnosticLog) -> [any AgentProvider])? = nil,
      defaultsSuite: String? = nil,
      agentHelperExecutable: String? = TerminalHost.applicationExecutablePath(),
      speech: (@MainActor (URL) -> DesktopSpeech)? = nil,
      alertSoundPlayer: (any AlertSoundPlaying)? = nil
    ) {
      self.environment = environment
      self.hostLaunch = hostLaunch
      self.providers = providers
      self.defaultsSuite = defaultsSuite
      self.agentHelperExecutable = agentHelperExecutable
      self.speech = speech
      self.alertSoundPlayer = alertSoundPlayer
    }
  }

  public let appModel: AppModel
  /// The dictation's microphone, which may go while it is heard (#511).
  public internal(set) var microphone: (any InterruptibleRecording)?
  public let diagnostics: Diagnostics
  private let detailedLog: DetailedLog
  /// Where this copy keeps what it writes.
  public let dataDirectory: URL
  /// The user defaults suite of an isolated copy, `nil` for the application's own defaults.
  public let defaultsSuite: String?
  public let terminalSupervisor: HostedTerminalSupervisor
  public let launcher: SessionLauncher
  /// Each session's drawer of side terminals (#43).
  public let terminals: SessionTerminals
  /// The settings' page of the automatic archive.
  public let archiveRules: ArchiveRulesForm
  /// The web view's panel (#506); `nil` where the window gives no engine: a test.
  public let webPanel: DesktopWebPanel?
  /// The settings' page of the alert sounds (#508).
  public let alertSounds: AlertSoundsForm
  /// The system's notifications; `nil` where the window gives none: a test.
  private var notifier: DesktopRequestNotifier?
  private let activityTracker: TrackAgentActivity
  private let prepareForQuit: PrepareForQuit
  private let detachForQuit: DetachForQuit
  /// Where the agents' bridges reach the coordination tools (#505).
  private var toolChannel: BrowserChannelListener?

  public init(
    configuration: Configuration = Configuration(), hooks: DesktopHooks = DesktopHooks(),
    imageCodec: (any ImageCodec)? = nil, registerFont: (@Sendable (URL) -> Bool)? = nil,
    hasFont: @escaping @Sendable (String) -> Bool = { _ in false },
    projectIcons: any ProjectIconFinding = NoProjectIcons(),
    makeWebEngine: (@MainActor (URL) throws -> any BrowserEngine)? = nil,
    notifications: (any DesktopNotificationCenter)? = nil,
    crashKeeper: (any CrashFileKeeper)? = nil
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
    let logDefaults = data.defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    let isDetailed = DiagnosticsVerbosity.minimumLevel(defaults: logDefaults) == .debug
    let (diagnostics, diagnosticsFile) = Diagnostics.standard(
      location: diagnosticsLocation, origin: .app)
    diagnosticsFile.setDetailed(isDetailed)
    self.diagnostics = diagnostics
    diagnostics.log.record(
      DiagnosticEvent(
        .lifecycle, .notice, "app.launched",
        fields: ApplicationFacts.current().launchFields + [
          ("isolatedData", .flag(data.defaultsSuite != nil))
        ]))
    // Before anything else: the crash of a launch leaves its file too (#905).
    let crashFiles = crashKeeper.map {
      CrashFiles(dataFolder: dataFolder, keeper: $0, diagnostics: diagnostics)
    }
    crashFiles?.set(isDetailed)
    if !repaired.isEmpty {
      diagnostics.record(
        .store, .notice, "store.permissionsRepaired", ["count": .count(repaired.count)])
    }
    let repository = FileSessionRepository(storeURL: data.store, diagnostics: diagnostics.log)
    let notes = FileSessionNotesStore(directory: data.notes, diagnostics: diagnostics)
    let agentHomes = AgentHomes()
    // Where the agents this environment starts write theirs.
    let agentTranscripts = AgentTranscriptLocator(
      claudeProjects: ClaudeCodeHome.projectsDirectory(environment: configuration.environment),
      codexSessions: CodexHome.sessionsDirectory(environment: configuration.environment),
      homes: agentHomes)
    let transcriptLocations = TranscriptLocationCache(locator: agentTranscripts)
    let loginShell = LoginShellEnvironment(
      inherited: configuration.environment, probe: SystemProcessProbe())
    let approvals = UserDefaultsAgentApprovalPreferences(suiteName: data.defaultsSuite)
    let executablePaths = UserDefaultsAgentExecutablePaths(suiteName: data.defaultsSuite)
    let providers =
      configuration.providers?(diagnostics.log)
      ?? Self.providers(
        environment: configuration.environment, diagnostics: diagnostics.log,
        transcriptLocations: transcriptLocations, shell: loginShell, approvals: approvals,
        executablePaths: executablePaths, accountFolders: { agentHomes.accountFolders })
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
    let exported = DesktopDiagnostics(
      data: data, location: diagnosticsLocation, diagnostics: diagnostics, runtime: runtimeStore,
      supervisor: supervisor,
      hostEnabled: Self.hostLauncher(
        configuration.hostLaunch, logDirectory: data.logs,
        environment: configuration.environment) != nil,
      environment: configuration.environment)
    let usageLedger = FileUsageLedger(directory: data.usage)
    let usageTracking = FileUsageTrackingStore(directory: data.usage)
    let usageRecorder = UsageRecorder(ledger: usageLedger, tracking: usageTracking)
    let usageReader = AgentUsageReader(locator: agentTranscripts)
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
    // The web view (#506): the Mac's tabs, over the engine the window makes for this system.
    let web = makeWebEngine.map { make in
      Self.webView(
        dataFolder: dataFolder, defaultsSuite: data.defaultsSuite,
        launchAddress: hooks.launchAddress, log: diagnostics.log, make: make)
    }
    // The web view's tools (#507) and the coordination's (#505), through this executable's bridge.
    let toolBridge = configuration.agentHelperExecutable
    // For the whole process: this executable already is its default, and another copy composed in it
    // must not take back the one a test gave.
    if let toolBridge, toolBridge != TerminalHost.applicationExecutablePath() {
      AgentActivityHookProgram.executablePath = toolBridge
    }
    let toolAddress = hostLocation.toolChannelAddress()
    let webTools: @MainActor () -> AgentToolServer? = {
      [preferences = web?.workspace.preferences] in
      guard preferences?.givesAgentsWebView == true, let toolBridge, let toolAddress else {
        return nil
      }
      return AgentToolServer(
        name: BrowserToolCatalog.serverName, executablePath: toolBridge,
        arguments: BrowserBridge.arguments(socketPath: toolAddress, server: .browser))
    }
    let commands =
      web == nil
      ? nil
      : toolBridge.flatMap { [diagnostics] in
        AgentCommands.install(at: hostLocation, executable: $0, diagnostics: diagnostics)
      }
    let coordinationPreferences = UserDefaultsCoordinationPreferences(
      suiteName: data.defaultsSuite)
    // Coordinators' traces, wake-ups and commitments (#352, #796), beside the store.
    let coordinationStore = FileCoordinationStore(
      directory: dataFolder.appendingPathComponent("Coordination", isDirectory: true))
    let provideTools = ProvideAgentTools(
      agents: registry,
      setup: {
        guard let server = webTools(), let toolAddress else { return nil }
        return ProvideAgentTools.Setup(
          servers: [server], pathPrefix: commands?.path,
          environment: [BrowserBridge.socketEnvironmentKey: toolAddress].merging(
            commands?.environment ?? [:]
          ) { $1 })
      },
      coordination: {
        guard let toolBridge, let toolAddress else { return nil }
        return AgentToolServer(
          name: CoordinationToolCatalog.serverName, executablePath: toolBridge,
          arguments: BrowserBridge.arguments(socketPath: toolAddress, server: .coordination))
      },
      worktrees: { worktreeLocations.worktreeLocations },
      everyChildPublishesArtifacts: { coordinationPreferences.childrenPublishArtifacts },
      obligations: { try await coordinationStore.obligations(for: $0) })
    let launchFiles = dataFolder.appendingPathComponent("AgentLaunches", isDirectory: true)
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
      prepareLaunch: PrepareAgentLaunch(
        agents: registry,
        files: launchFiles),
      diagnostics: diagnostics,
      screenReading: .swiftTerm,
      refuseLink: hooks.beep)
    self.launcher = launcher
    launcher.firstMessageStore = FirstMessageStore(directory: launchFiles)
    launcher.launchFiles = AgentLaunchFiles(directory: launchFiles)
    let agentProcesses = AgentProcessRegistry()
    launcher.processDidStart = { id, pid in agentProcesses.record(id, pid) }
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
        let model = ConversationModel(
          sessionID: id, measureUnits: { ConversationPassages.units(in: $0) })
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
    launcher.messageNotTyped = { [weak conversations, repository] id, message in
      Task { @MainActor in
        guard let session = (try? await repository.session(id: id)) ?? nil else { return }
        conversations?.messageNotTyped(message, in: session)
      }
    }
    let requestPreferences = UserDefaultsRequestPreferences(suiteName: data.defaultsSuite)
    if ExternalOpening.opener == nil {
      ExternalOpening.opener = HookOpener(openURL: hooks.openURL)
    }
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
        enlarge: { [weak launcher] id, rows in
          await launcher?.enlargeTerminal(of: id, toRows: rows) ?? false
        },
        restore: { [weak launcher] id in await launcher?.restoreTerminal(of: id) },
        diagnostics: diagnostics, confirmsDelivery: true),
      requestPreferences: requestPreferences,
      agentUpdatePreferences: UserDefaultsAgentUpdatePreferences(suiteName: data.defaultsSuite),
      approvalPreferences: approvals,
      browser: web?.workspace,
      terminals: terminals,
      ticketContext: ReadTicketContext(
        git: ProcessGitCommandRunner(timeout: .seconds(10), diagnostics: diagnostics.log)),
      ticketResolvers: FileTicketResolverRepository(storeURL: data.ticketResolvers),
      ticketTitlePreferences: UserDefaultsTicketTitlePreferences(suiteName: data.defaultsSuite),
      diagnostics: diagnostics,
      collectDiagnostics: { model in await exported.snapshot(of: model) },
      conversations: conversations,
      archiveDiagnostics: { files, date in ZipArchiveWriter.archive(files, at: date) },
      journal: journal,
      folderLabels: FileFolderLabelStore(url: data.folders),
      projectIcons: projectIcons,
      iconStore: FileSessionIconStore(directory: data.icons),
      dropStore: FileSessionDropStore(directory: data.drops),
      appearancePalette: UserDefaultsSessionAppearancePaletteStore(suiteName: data.defaultsSuite),
      coordination: CoordinationModel(
        store: coordinationStore, preferences: coordinationPreferences),
      worktrees: WorktreesModel(preferences: worktreeLocations),
      conversationHandover: ConversationHandoverExporter(
        directory: dataFolder.appendingPathComponent("Handovers"),
        locations: transcriptLocations),
      askAside: AskAside(
        agents: registry,
        directory: dataFolder.appendingPathComponent("Asides", isDirectory: true),
        preferences: asidePreferences,
        prices: { await modelPrices.current() },
        toolServers: { webTools().map { [$0] } ?? [] }),
      asidePreferences: asidePreferences,
      beep: hooks.beep,
      platform: .desktop(hooks))
    appModel.applicationName = "Polyvibe"
    // The detailed log (#905): at once, and again at the next launch.
    let detailedLog = DetailedLog(model: appModel, diagnostics: diagnostics)
    self.detailedLog = detailedLog
    let shown = crashFiles.map { files in
      DetailedLogSetting.CrashFiles(
        count: { files.files.count }, isRefused: { files.isRefused },
        show: { hooks.reveal(files.folder) })
    }
    appModel.detailedLog = DetailedLogSetting(isOn: isDetailed, crashFiles: shown) { isOn in
      logDefaults.set(isOn, forKey: DiagnosticsVerbosity.defaultsKey)
      // In the file now: the crash it is turned on for would lose it (`synchronizeDefaults`).
      logDefaults.synchronize()
      diagnosticsFile.setDetailed(isOn)
      detailedLog.set(isOn)
      crashFiles?.set(isOn)
    }
    detailedLog.set(isDetailed)
    appModel.agentExecutables = AgentExecutablesModel(paths: executablePaths)
    // The automatic archive (#405), as on the Mac: its rules in the data folder, translated by the
    // agents that answer to a schema. Its reports (#408) have no window here: none is kept. The
    // system does not say when it wakes: a rule due meanwhile runs at the next tick.
    let archiveRules = ArchiveRulesModel(
      store: FileArchiveRuleStore(url: FileArchiveRuleStore.defaultURL(dataFolder: dataFolder)),
      generators: AgentArchiveRuleGenerators(agents: registry),
      gitReader: GitStatusReader(
        git: ProcessGitCommandRunner(timeout: .seconds(30), diagnostics: diagnostics.log)),
      diagnostics: diagnostics)
    appModel.archiveRules = archiveRules
    self.archiveRules = ArchiveRulesForm(model: appModel, rules: archiveRules)
    appModel.floatingPanel = FloatingRequestPanelModel(
      preferences: UserDefaultsFloatingPanelPreferences(suiteName: data.defaultsSuite))
    // The alert sound (#508), and the user's own beside this copy's data.
    let alertSounds = Self.alertSounds(
      in: dataFolder, defaultsSuite: data.defaultsSuite, agents: registry,
      player: configuration.alertSoundPlayer ?? DesktopAlertSoundPlayer(beep: hooks.beep),
      diagnostics: diagnostics.log)
    appModel.alertSounds = alertSounds
    self.alertSounds = AlertSoundsForm(sounds: alertSounds)
    Task { await alertSounds.load() }
    // A dialog no hook reports is said all the same (#886).
    appModel.watchDialogs()
    // An agent whose turn ends with work of its own still running has not finished (#393).
    let backgroundWork = BackgroundWorkProbe(
      agents: registry, hint: { [activityTracker] id in await activityTracker.sourceEvent(for: id) }
    )
    appModel.isWaitingOnBackgroundWork = { [weak appModel] session in
      guard let start = await appModel?.agentProcessStart(session.id) else { return false }
      return await backgroundWork.isWaiting(session, processStart: start)
    }
    // The avatar that presents them (#510), and the library it is chosen from.
    let avatars = Self.avatars(in: dataFolder, agents: registry, diagnostics: diagnostics)
    appModel.avatarLibrary = avatars
    Task { await avatars.load() }
    if let toolAddress, toolBridge != nil {
      toolChannel = Self.toolChannel(
        at: toolAddress, in: hostLocation, model: appModel, browser: web?.workspace,
        launcher: launcher, processes: agentProcesses, diagnostics: diagnostics)
    }
    // An aside's process speaks for its session on the web view's channel while it answers (#677).
    appModel.asides.processChanged = { [weak browser = web?.workspace] id, pid in
      agentProcesses.recordAside(id, pid)
      if pid == nil { browser?.cancelAsideRequests(of: id) }
    }
    // Without a web view, a link of an agent's terminal opens in the browser.
    if launcher.openLink == nil {
      launcher.openLink = { _, url, _ in
        TerminalPaneModel.openOutside(url, refused: hooks.beep)
      }
    }
    if let web {
      web.workspace.project = { [weak appModel] id in
        BrowserProject(session: appModel?.sessions.first { $0.id == id })
      }
    }
    webPanel = web.map { [appModel] in
      DesktopWebPanel(model: appModel, workspace: $0.workspace, engine: $0.engine, hooks: hooks)
    }
    let speechModels = dataFolder.appendingPathComponent("SpeechModels", isDirectory: true)
    compose(
      configuration.speech?(speechModels)
        ?? .ofThisSystem(models: speechModels, environment: configuration.environment))
    if let notifications {
      appModel.openNotificationSettings = hooks.openNotificationSettings
      let notifier = DesktopRequestNotifier(
        model: appModel, center: notifications, activate: hooks.activate,
        diagnostics: diagnostics)
      self.notifier = notifier
      appModel.requestNotifier = notifier
    }
  }

  /// Answers the web view's tools (#507) for the processes of every session and of their asides, and
  /// the coordination tools (#352, #505) for those of every session but a child, as the Mac's
  /// composition does; the second refuse until the user turns coordination on.
  private static func toolChannel(
    at address: String, in location: TerminalHostLocation, model: AppModel,
    browser: BrowserWorkspace?, launcher: SessionLauncher, processes: AgentProcessRegistry,
    diagnostics: Diagnostics
  ) -> BrowserChannelListener {
    let tools = CoordinationToolRunner(model: model)
    var servers = [
      BrowserChannelListener.Server(
        definition: .coordination, runner: tools,
        sessions: { [weak launcher] in
          guard let launcher else { return [] }
          let admitted = tools.admittedSessions()
          return await launcher.runningProcessIdentifiers().compactMap { id, pid in
            admitted.contains(id) ? processes.process(id, pid) : nil
          }
        })
    ]
    if let browser {
      servers.append(
        BrowserChannelListener.Server(
          definition: .browser, runner: browser,
          sessions: { [weak launcher] in
            // Agents not given the web view are not let in by another door either.
            guard browser.preferences.givesAgentsWebView, let launcher else { return [] }
            return await launcher.runningProcessIdentifiers().compactMap { id, pid in
              processes.process(id, pid)
            } + processes.asides
          }))
    }
    let channel = BrowserChannelListener(
      socketPath: address, prepare: { try location.prepare() }, servers: servers)
    do {
      try channel.start()
    } catch {
      diagnostics.record(.lifecycle, .error, "tools.channelUnavailable")
    }
    return channel
  }

  private static func webView(
    dataFolder: URL, defaultsSuite: String?,
    launchAddress: @escaping @MainActor (URL) -> Void, log: any DiagnosticLog,
    make: @escaping @MainActor (URL) throws -> any BrowserEngine
  ) -> (workspace: BrowserWorkspace, engine: DesktopBrowserEngine) {
    let store = FileBrowserStore(
      directory: dataFolder.appendingPathComponent("Browser", isDirectory: true))
    let profiles = dataFolder.appendingPathComponent("BrowserProfiles", isDirectory: true)
    let engine = DesktopBrowserEngine { try make(profiles) }
    // The sites always allowed, in the system's vault for the user's secrets (#239, #488).
    let service = "com.hadrienl.VibeManager.browser-grants"
    let account = defaultsSuite ?? "standard"
    #if os(Windows)
      let vault = CredentialManagerBrowserGrantVault(service: service, account: account)
    #elseif os(Linux)
      let vault = DeferredBrowserGrantVault {
        LibsecretBrowserGrantVault(service: service, account: account)
      }
    #else
      let vault = InMemoryBrowserGrantVault()
    #endif
    let workspace = BrowserWorkspace(
      stateStore: store, logStore: store,
      permissions: VaultBrowserPermissionStore(vault: vault, log: log),
      preferences: DesktopBrowserPreferences(UserDefaultsBrowserSettings(suiteName: defaultsSuite)),
      engine: engine)
    // Opens outside: an application's address the user allowed in the question just answered.
    workspace.openApplicationAddress = { launchAddress($0) }
    return (workspace, engine)
  }

  /// What the mock agent is started with, as `VIBE_MOCK_BEHAVIOUR=--hold` names it: the interface
  /// proof has it stay and ask (#497).
  private static func mockBehaviour(_ environment: [String: String]) -> [String] {
    (environment["VIBE_MOCK_BEHAVIOUR"] ?? "").split(separator: " ").map(String.init)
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
    notifier?.close()
    await appModel.layout.flush()
    await appModel.stopWatching()
    appModel.stopWatchingDialogs()
    appModel.answerHookConsent(.undecided)
    await appModel.stopRestoring()
    toolChannel?.stop()
    await activityTracker.flush()
    await terminals.flush()
    await webPanel?.workspace.flush()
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
  /// mock alone, with the options `VIBE_MOCK_BEHAVIOUR` gives its script: `--hold`, for the
  /// interface proofs that write to it (#511).
  private static func providers(
    environment: [String: String], diagnostics: any DiagnosticLog,
    transcriptLocations: TranscriptLocationCache, shell: LoginShellEnvironment,
    approvals: any AgentApprovalPreferences, executablePaths: any AgentExecutablePaths,
    accountFolders: @escaping @Sendable () -> Set<String>
  ) -> [any AgentProvider] {
    if environment["VIBE_ENABLE_MOCK_AGENT"] == "only" {
      return [
        MockAgentProvider(environment: environment, behaviour: mockBehaviour(environment)),
        MockAgentProvider(
          environment: environment, secondary: true, behaviour: mockBehaviour(environment)),
      ]
    }
    shell.warmUp()
    var providers: [any AgentProvider] = [
      ClaudeCodeAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        transcriptLocations: transcriptLocations, accountFolders: accountFolders,
        executablePaths: executablePaths),
      CodexAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        transcriptLocations: transcriptLocations, accountFolders: accountFolders,
        approvalPreferences: approvals, executablePaths: executablePaths),
      AntigravityAgentProvider.make(
        environment: environment, diagnostics: diagnostics, shellEnvironment: shell,
        approvalPreferences: approvals, executablePaths: executablePaths),
    ]
    if MockAgentProvider.isEnabled(environment: environment) {
      providers.append(
        MockAgentProvider(environment: environment, behaviour: mockBehaviour(environment)))
    }
    return providers
  }
}
