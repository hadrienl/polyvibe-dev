#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePersistence
  import VibePresentation

  /// A session as the sidebar lists it: its name, and the folder it works in.
  struct ShellSessionRow: Identifiable, Equatable {
    let id: SessionID
    let name: String
    /// Its badge, its state and its agent, as its line in the sidebar has them.
    let line: SidebarSessionRow
    let icon: URL?
    let folder: String

    init(_ session: WorkSession, line: SidebarSessionRow, icons: FileSessionIconStore) {
      self.line = line
      icon = line.iconID.map { icons.fileURL(for: $0) }
      id = session.id
      name = session.name
      // The last part of its first folder's path, whichever system wrote it.
      folder =
        session.repositories.first.flatMap {
          $0.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        } ?? ""
    }
  }

  /// Polyvibe's application on Windows and Linux (#493): its models composed once, what its views
  /// observe of them, and its window's place.
  ///
  /// Made once, outside the views: SwiftCrossUI computes a scene's body again at each update, and
  /// what was made there would be made again.
  @MainActor
  final class Shell {
    static let shared = Shell()

    let environment: DesktopEnvironment
    /// The sidebar (#494): its lines and commands, read from the model; what its views show around
    /// the list; and the driver that gives the native list its lines.
    let sidebar: SidebarPresentation
    let sidebarChrome: ModelMirror<SidebarChrome>
    let sidebarDriver: SidebarListDriver
    private var sidebarList: NativeSidebarList?
    /// Its width, and whether it is folded (#881).
    let sidebarColumn: SidebarColumn
    let settings: ModelMirror<SettingsSnapshot>
    /// The page of the avatars, in the settings (#510).
    let avatars: AvatarsScreen?
    /// The session selected, as the detail shows it.
    let themePair: ModelMirror<DesktopConversationThemes>
    let selectedSession: ModelMirror<ShellSessionRow?>
    /// Why there is none to show. Made here, as each mirror: one made in a view reads the model while
    /// the window is laid out, which has the whole window laid out again at each change (#924).
    let welcome: ModelMirror<WelcomeState?>
    /// What its composer shows around the text, apart: it changes with what is typed (#890).
    let composer: ModelMirror<ComposerSnapshot?>
    /// The conversation of the session selected, written into its native text view (#495).
    let conversation: ConversationScreen
    /// The bar under the session, its usage and its notes (#498).
    let inspector: InspectorScreen
    /// The session's aside (#921), and its button in the title bar.
    let aside: AsideScreen
    /// What the window asks over everything else (#493, #494), and the dialogs that ask it.
    let questions: WindowQuestions
    private(set) var dialogs: QuestionDialogs?
    /// What is edited over the session: a restart's summary, its icon, its theme (#494).
    let stages: ModelMirror<[SettingsFormSection]>
    private let sessionStages: SessionStages
    private var selection: InspectorWatch<SessionID?>?
    /// Opens the settings' window, given by the main one.
    var openSettings: (@MainActor () -> Void)?
    /// Opens the sidebar's list of archived sessions, and leaves it, for the interface proof.
    var showArchivedForProof: (@MainActor (Bool) -> Void)?
    /// The new session, Open Quickly, the requests and the switch of agent (#497).
    let creation: CreationShell
    /// The drawer of side terminals, and the agent's terminal (#504).
    let terminals: TerminalsScreen
    /// The web view beside it (#506).
    let web: WebPanel?
    /// Where the window was left at the last launch, read before it opens.
    let restoredFrame: WindowFrame?
    /// The menus, and their shortcuts: the commands of the parts ported so far (#493).
    let menus: ShellMenus
    /// The system's notifications (#508).
    private let notifications: SystemNotifications
    private let frames: FileWindowFrameStore
    private let report: ShellReport?
    private let proof: ConversationProof?
    private var selectionReport: ModelWatch<[String]>?
    private var window: NativeWindow?
    private var started = false
    private var isClosing = false
    /// The updates (#515), once the window can ask.
    private(set) var updates: UpdateRelauncher?

    private init() {
      ExternalOpening.opener = SystemActions.Opener()
      let hooks = SystemActions.hooks
      let codec = DesktopImageCodec()
      let notifications = SystemNotifications()
      self.notifications = notifications
      var configuration = DesktopEnvironment.Configuration()
      configuration.alertSoundPlayer = CreationProof.soundPlayer(beep: hooks.beep)
      let environment = DesktopEnvironment(
        configuration: configuration, hooks: hooks, imageCodec: codec,
        registerFont: registerDesktopFont,
        hasFont: desktopHasFont,
        projectIcons: FileSystemProjectIconFinder(encodePNG: codec.projectIcon),
        makeWebEngine: WebEngine.make, notifications: notifications, crashKeeper: Self.crashKeeper)
      self.environment = environment
      let conversation = ConversationScreen(dataDirectory: environment.dataDirectory)
      self.conversation = conversation
      conversation.reader.aroundApply = { [diagnostics = environment.diagnostics] write in
        diagnostics.step("ui.conversationDrawn", write)
      }
      let proof = ConversationProof(environment: ProcessInfo.processInfo.environment)
      self.proof = proof
      let model = environment.appModel
      themePair = ModelMirror {
        let session = model.sessions.first { $0.id == model.selectedSessionID }
        return DesktopConversationThemes(
          workspace: model.conversations,
          session: session.flatMap { model.displayedConversationTheme(of: $0) })
      }
      let sidebar = SidebarPresentation(model: model, shortcut: { "Ctrl+\($0)" })
      sidebar.revealFolder = { NativeHooks.reveal(path: $0) }
      sidebar.openSettings = { Shell.shared.openSettings?() }
      self.sidebar = sidebar
      sidebarColumn = SidebarColumn(model: model)
      questions = WindowQuestions(model: model, sidebar: sidebar)
      let sessionStages = SessionStages(model: model)
      self.sessionStages = sessionStages
      stages = ModelMirror { sessionStages.sections }
      welcome = ModelMirror { WelcomeState(model) }
      sidebarChrome = ModelMirror { SidebarChrome(sidebar) }
      let icons = FileSessionIconStore(
        directory: environment.dataDirectory.appendingPathComponent("Icons"))
      sidebarDriver = SidebarListDriver(presentation: sidebar, icons: icons)
      let archiveRules = environment.archiveRules
      let alertSounds = environment.alertSounds
      settings = ModelMirror {
        SettingsSnapshot(model: model, archiveRules: archiveRules, alertSounds: alertSounds)
      }
      avatars = model.desktopAvatars.map { AvatarsScreen(library: $0) }
      // Whichever of the two below reads first shows its conversation: both then speak of it.
      let shownSession = { @MainActor () -> WorkSession? in
        let session = model.selectedSessionID.flatMap { id in
          model.sessions.first { $0.id == id }
        }
        if proof == nil { conversation.show(session, in: model.conversations) }
        return session
      }
      selectedSession = ModelMirror {
        shownSession().map {
          ShellSessionRow($0, line: sidebar.row(of: $0), icons: icons)
        }
      }
      composer = ModelMirror {
        guard let session = shownSession(), let shown = conversation.reader.model,
          shown.sessionID == session.id
        else { return nil }
        return ComposerSnapshot(shown, app: model)
      }
      inspector = InspectorScreen(model: model)
      let aside = AsideScreen(model: model)
      self.aside = aside
      conversation.offersAside = { [pane = aside.pane] in pane.offersAside($0) }
      creation = CreationShell(model: model)
      terminals = TerminalsScreen(model: model, conversation: conversation)
      frames = FileWindowFrameStore(directory: environment.dataDirectory)
      restoredFrame = frames.read()
      report = ShellReport(environment: ProcessInfo.processInfo.environment)
      web = WebPanel(environment: environment)
      menus = ShellMenus(
        menus: DesktopMenus(
          model: model,
          surfaces: CreationShell.surfaces.union([
            .sessionList, .notes, .sideTerminals, .agentTerminal, .webView, .sessionCommands,
            .sidebarFold, .diagnostics, .moments,
          ]),
          openURL: hooks.openURL, quit: { Shell.shared.quit() },
          openSettings: { Shell.shared.openSettings?() }, diagnostics: environment.diagnostics))
      WebEngine.connect(menus: menus, model: model)
      inspector.folderAnchor = { [weak self] in
        self?.nativeSidebarList().anchor(of: SidebarLineID.group($0).token)
      }
    }

    /// The files kept of a crash while the detailed log is on (#905).
    private static var crashKeeper: (any CrashFileKeeper)? {
      #if os(Windows)
        WindowsCrashKeeper()
      #else
        nil
      #endif
    }

    /// The size the window opens at: the one kept where the system lets an application choose it;
    /// at first, the Mac's height, and wide enough for the session and its web view side by side
    /// beside a sidebar that does not fold (#506), as far as the screen has room for the window and
    /// its frame.
    var initialSize: (width: Int, height: Int) {
      if let kept = WindowPlacement.defaultSize(restoring: restoredFrame) {
        return Self.sizeOnScreen(width: kept.width, height: kept.height)
      }
      return Self.sizeOnScreen(width: 1_300, height: 760)
    }

    /// A window's first size, as far as the screen has room for it, its title bar and its frame.
    /// Windows makes a window that does not fit smaller without SwiftCrossUI hearing of it: its
    /// content was laid out as asked, its bottom out of the window (#857).
    static func sizeOnScreen(width: Int, height: Int) -> (width: Int, height: Int) {
      guard let area = NativeHooks.workAreaInPoints() else { return (width, height) }
      return (min(width, area.width - 32), min(height, area.height - 64))
    }

    /// The sidebar's native list, made the first time the window shows it: WinUI and GTK make
    /// their widgets once the application runs, not when `Shell` is.
    func nativeSidebarList() -> NativeSidebarList {
      if let sidebarList { return sidebarList }
      let list = NativeSidebarList(driver: sidebarDriver, name: sidebar.listName)
      sidebarList = list
      sidebarDriver.attach(list)
      return list
    }

    /// Loads the sessions, once the window is there.
    func start() {
      guard !started else { return }
      started = true
      Task {
        let stored = await environment.storedSelection()
        environment.appModel.observeApplicationActivation()
        await environment.appModel.load()
        sidebarColumn.restore()
        // The session shown takes the keyboard, if it can be written to.
        environment.appModel.focusSession()
        report?.loaded(
          sessions: environment.appModel.sessions,
          shown: sidebar.lines.compactMap(\.id.sessionID),
          selected: environment.appModel.selectedSessionID, stored: stored,
          restoredFrame: restoredFrame)
        if let web {
          let variables = ProcessInfo.processInfo.environment
          if let agent = WebAgentProof(environment: variables) {
            agent.run(panel: web)
          } else {
            WebProof(environment: variables)?.run(panel: web)
          }
        }
        if let report {
          let model = environment.appModel
          selectionReport = ModelWatch({
            model.selectedSession.map { [$0.name, String(describing: $0.taskStatus)] } ?? []
          }) { report.selected($0.first, status: $0.last) }
        }
        startUpdates()
        creation.runProof(environment)
        if let avatars { AvatarsProof.run(on: avatars, model: environment.appModel) }
        // With its place, as a person quits: the second launch finds the window as it was (#857).
        TerminalsProof.run(on: terminals) { [weak self] in self?.quit() }
        SpeechProof.run(on: environment.appModel)
        InspectorProof.run(on: inspector, sidebar: sidebar) { [weak self] in
          self?.quit(keeping: nil)
        }
        ParityProof.run(on: self)
        QuestionsProof.run(on: self)
      }
    }

    private func startUpdates() {
      #if os(Windows)
        let winSparkle: (any WinSparkleEngine)? = WinSparkleLibrary()
      #else
        let winSparkle: (any WinSparkleEngine)? = nil
      #endif
      updates = environment.startUpdates(
        questions: questions, winSparkle: winSparkle, openURL: SystemActions.hooks.openURL,
        isBusy: { [weak self] in self?.isClosing ?? true }, quit: { [weak self] in self?.quit() })
      UpdateProof.run(on: self)
    }

    /// The window, once SwiftCrossUI made it: its title bar, its place put back, and closing it
    /// quits the application the way the Mac quits.
    func attach(window: NativeWindow) {
      guard self.window == nil else { return }
      self.window = window
      SystemActions.window = window
      #if os(Windows)
        // The apartment WinUI runs in, for the interface proof (#756).
        WinUIApartment.started()
        report?.started(apartment: WinUIApartment.report["atWindow"] as? String)
      #endif
      // The window's queue, which the conversation's view posts its idle work to (#495).
      NativeHooks.prepare(window: window)
      NativeHooks.decorate(window: window)
      #if os(Linux)
        NativeHooks.leaveSearchAtLaunch(in: window)
      #endif
      #if os(Windows)
        WindowPlacement.showIcon(on: window)
      #endif
      WindowPlacement.restore(restoredFrame, on: window)
      WindowPlacement.interceptClose(of: window) { [weak self] frame in self?.quit(keeping: frame) }
      WindowActivation.presentOnActivation(of: window) { [report] in report?.activated() }
      notifications.start(in: window)
      SystemAnnouncer.install(on: window)
      inspector.start(in: window)
      aside.start(in: window)
      questions.chooseDestination = { [weak window] name, chosen in
        ArchiveDestination.choose(over: window, named: name, chosen)
      }
      dialogs = QuestionDialogs(
        questions: questions, window: window, diagnostics: environment.diagnostics)
      let model = environment.appModel
      selection = InspectorWatch({
        // A draft in the session's place leaves it, as another session does.
        model.isPresentingNewSession ? nil : model.selectedSessionID
      }) { [sessionStages] in
        sessionStages.keepChoices(selecting: $0)
      }
      creation.start(in: window)
      terminals.start()
      proof?.run(on: conversation)
      #if os(Linux)
        ShellMenusGtk.install(on: window, menus: menus)
        ShellMenusGtk.installTools(on: window, shell: self)
      #endif
    }

    /// The application's one window closing is the application quitting, as on Windows and GNOME:
    /// its place is kept, then the models stop the way `AppEnvironment.shutdown` stops them on the
    /// Mac — the pending layout written, the runtime document told the quit was clean, the host
    /// told whether its agents go on — and only then does the process end. Bounded as on the Mac:
    /// past six seconds it stops waiting.
    private func quit(keeping frame: WindowFrame?) {
      guard !isClosing else { return }
      isClosing = true
      Task {
        // Agents left at work first, as on the Mac: nothing is stopped before the answer.
        // Asked already when an update quits (#515): that answer stands for this quit.
        let ready = updates?.quitBegins()
        let answered: Bool?
        if let decision = updates?.takeDecision() {
          answered = decision && environment.hostedRunningCount > 0
        } else {
          answered = await questions.leavesAgentsRunning(in: environment, installing: ready)
        }
        guard let keepingAgentsRunning = answered else { return stay() }
        sessionStages.keepChoices()
        // Notes that cannot be written are lost with the process: asked first, as on the Mac (#498).
        inspector.commitNotes()
        if let unsaved = await inspector.notes.flushBeforeQuitting() {
          switch await questions.ask(about: unsaved) {
          case .cancel:
            return stay()
          case .copy:
            inspector.notes.copy(unsaved)
            // Where nothing keeps the clipboard, quitting would lose them all the same: the window
            // stays, with the notes copied, until they are pasted.
            guard await SystemActions.keepClipboard() else { return stay() }
          case .quit: break
          }
        }
        shutDown(keeping: frame, keepingAgentsRunning: keepingAgentsRunning)
      }
    }

    /// Quitting given up.
    private func stay() {
      isClosing = false
      updates?.quitCancelled()
    }

    /// The File menu's Quit, Ctrl+Shift+Q: the window's close, with its place.
    func quit() {
      quit(keeping: window.flatMap { WindowPlacement.current(of: $0) })
    }

    private func shutDown(keeping frame: WindowFrame?, keepingAgentsRunning: Bool) {
      // Well within the deadline below, whatever another program holds (#855).
      FileReplacement.limitWaits(to: .seconds(1))
      if let frame { frames.write(frame) }
      report?.closed(savedFrame: frame)
      let environment = environment
      Task {
        try? await Task.sleep(for: Self.shutdownDeadline)
        environment.diagnostics.record(.lifecycle, .error, "app.quitDeadlineReached")
        end()
      }
      Task { [report] in
        await environment.shutdown(keepingAgentsRunning: keepingAgentsRunning)
        report?.shutDown(keepingAgentsRunning: keepingAgentsRunning)
        end()
      }
    }

    /// The process's end, whichever of the two gets here first: nothing suspends between them. What
    /// is ready to install is, once everything is written and the host knows what to do.
    private func end() -> Never {
      updates?.applicationWillExit()
      environment.diagnostics.flush()
      exit(0)
    }

    /// The Mac's `shutdownDeadline`: three seconds of grace per terminal, and the writes around it.
    private static let shutdownDeadline: Duration = .seconds(6)
  }

  #if os(Windows)
    typealias NativeSidebarList = WinUISidebarList
  #else
    typealias NativeSidebarList = GtkSidebarList
  #endif
#endif
