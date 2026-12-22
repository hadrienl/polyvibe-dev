#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePersistence
  import VibePresentation

  #if os(Windows)
    import WinSDK
    import WinUI
  #endif

  /// A session as the sidebar lists it: its name, and the folder it works in.
  struct ShellSessionRow: Identifiable, Equatable {
    let id: SessionID
    let name: String
    let icon: URL?
    let folder: String

    let composer: ComposerSnapshot?

    init(_ session: WorkSession, icons: FileSessionIconStore, composer: ComposerSnapshot?) {
      self.composer = composer
      icon = session.appearance.iconID.map { icons.fileURL(for: $0) }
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
    let settings: ModelMirror<SettingsSnapshot>
    /// The session selected, as the detail shows it.
    let themePair: ModelMirror<DesktopConversationThemes>
    let selectedSession: ModelMirror<ShellSessionRow?>
    /// The conversation of the session selected, written into its native text view (#495).
    let conversation: ConversationScreen
    /// The bar under the session, its usage and its notes (#498).
    let inspector: InspectorScreen
    /// The new session's draft, and what else takes the session's place (#497).
    let creation: CreationScreen
    /// The palette of the agents' requests, at the sidebar's foot (#497).
    let requests: RequestPalettePresentation
    /// The same requests above the other applications.
    let floatingPanel: FloatingPanelController
    let requestPalette: ModelMirror<RequestPaletteSnapshot>
    let failure: ModelMirror<FailureNotice?>
    private var outcomeWatch: ModelWatch<UUID?>?
    /// Where the window was left at the last launch, read before it opens.
    let restoredFrame: WindowFrame?
    /// The menus, and their shortcuts: the commands of the parts ported so far (#493).
    let menus: ShellMenus
    private let frames: FileWindowFrameStore
    private let report: ShellReport?
    private let proof: ConversationProof?
    private var selectionReport: ModelWatch<[String]>?
    private var window: NativeWindow?
    private var started = false
    private var isClosing = false

    private init() {
      ExternalOpening.opener = SystemActions.Opener()
      let hooks = SystemActions.hooks
      let codec = DesktopImageCodec()
      let environment = DesktopEnvironment(
        hooks: hooks, imageCodec: codec, registerFont: registerDesktopFont,
        hasFont: desktopHasFont,
        projectIcons: FileSystemProjectIconFinder(encodePNG: codec.projectIcon))
      self.environment = environment
      let conversation = ConversationScreen()
      self.conversation = conversation
      let proof = ConversationProof(environment: ProcessInfo.processInfo.environment)
      self.proof = proof
      let model = environment.appModel
      themePair = ModelMirror {
        let session = model.sessions.first { $0.id == model.selectedSessionID }
        return DesktopConversationThemes(
          workspace: model.conversations, session: session?.conversationTheme)
      }
      let sidebar = SidebarPresentation(model: model)
      self.sidebar = sidebar
      sidebarChrome = ModelMirror { SidebarChrome(sidebar) }
      let icons = FileSessionIconStore(
        directory: environment.dataDirectory.appendingPathComponent("Icons"))
      sidebarDriver = SidebarListDriver(presentation: sidebar, icons: icons)
      settings = ModelMirror { SettingsSnapshot(model: model) }
      selectedSession = ModelMirror {
        let session = model.selectedSessionID.flatMap { id in
          model.sessions.first { $0.id == id }
        }
        if proof == nil { conversation.show(session, in: model.conversations) }
        return session.map { selected in
          let snapshot = conversation.reader.model.flatMap { reader in
            reader.sessionID == selected.id ? ComposerSnapshot(reader, app: model) : nil
          }
          return ShellSessionRow(selected, icons: icons, composer: snapshot)
        }
      }
      inspector = InspectorScreen(model: model)
      creation = CreationScreen(model: model)
      let requests = RequestPalettePresentation(model: model)
      self.requests = requests
      floatingPanel = FloatingPanelController(requests: requests)
      requestPalette = ModelMirror { RequestPaletteSnapshot(requests) }
      failure = ModelMirror { FailureNotice(model) }
      frames = FileWindowFrameStore(directory: environment.dataDirectory)
      restoredFrame = frames.read()
      report = ShellReport(environment: ProcessInfo.processInfo.environment)
      menus = ShellMenus(
        menus: DesktopMenus(
          model: model,
          surfaces: [
            .sessionList, .notes, .newSession, .quickOpen, .requests, .agentSwitch,
          ], openURL: hooks.openURL))
      inspector.folderAnchor = { [weak self] in
        self?.nativeSidebarList().anchor(of: SidebarLineID.group($0).token)
      }
    }

    /// The size the window opens at: the one kept where the system lets an application choose it,
    /// the Mac's default otherwise.
    var initialSize: (width: Int, height: Int) {
      WindowPlacement.defaultSize(restoring: restoredFrame) ?? (1_180, 760)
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
        report?.loaded(
          sessions: environment.appModel.sessions,
          shown: sidebar.lines.compactMap(\.id.sessionID),
          selected: environment.appModel.selectedSessionID, stored: stored,
          restoredFrame: restoredFrame)
        if let report {
          let model = environment.appModel
          selectionReport = ModelWatch({
            model.selectedSession.map { [$0.name, String(describing: $0.taskStatus)] } ?? []
          }) { report.selected($0.first, status: $0.last) }
        }
        CreationProof.run(
          on: creation, requests: requests, panel: floatingPanel, launcher: environment.launcher)
        InspectorProof.run(on: inspector, sidebar: sidebar) { [weak self] in
          self?.quit(keeping: nil)
        }
      }
    }

    /// The window, once SwiftCrossUI made it: its title bar, its place put back, and closing it
    /// quits the application the way the Mac quits.
    func attach(window: NativeWindow) {
      guard self.window == nil else { return }
      self.window = window
      #if os(Windows)
        // The apartment WinUI runs in, for the interface proof (#756).
        WinUIApartment.started()
        report?.started(apartment: WinUIApartment.report["atWindow"] as? String)
      #endif
      // The window's queue, which the conversation's view posts its idle work to (#495).
      NativeHooks.prepare(window: window)
      NativeHooks.decorate(window: window)
      WindowPlacement.restore(restoredFrame, on: window)
      WindowPlacement.interceptClose(of: window) { [weak self] frame in self?.quit(keeping: frame) }
      WindowActivation.presentOnActivation(of: window) { [report] in report?.activated() }
      inspector.start(in: window)
      creation.start(in: window)
      floatingPanel.start(above: window)
      environment.appModel.activateApplication = { [weak window] in
        guard let window else { return }
        #if os(Windows)
          try? window.activate()
          if let handle = window.getHWND() { SetForegroundWindow(handle) }
        #else
          window.takeKeyboard()
        #endif
      }
      // What an answer did is said for a moment, in the palette or in the floating panel.
      outcomeWatch = ModelWatch({ [requests] in requests.outcome?.id }) { [requests] _ in
        guard let outcome = requests.outcome else { return }
        NativeHooks.afterDelay(seconds: outcome.seconds) {
          requests.model.dismissRequestOutcome(outcome.id)
        }
      }
      // The ages of the requests follow the clock.
      NativeHooks.every(milliseconds: 30_000) { [requests] in
        requests.refresh()
        return true
      }
      proof?.run(on: conversation)
      #if os(Linux)
        ShellMenusGtk.install(on: window, menus: menus)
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
        // Notes that cannot be written are lost with the process: asked first, as on the Mac (#498).
        inspector.commitNotes()
        if let unsaved = await inspector.notes.flushBeforeQuitting() {
          switch await inspector.quitQuestion.ask(unsaved) {
          case .cancel:
            isClosing = false
            return
          case .copy:
            inspector.notes.copy(unsaved)
            // Where nothing keeps the clipboard, quitting would lose them all the same: the window
            // stays, with the notes copied, until they are pasted.
            guard await SystemActions.keepClipboard() else {
              isClosing = false
              return
            }
          case .quit: break
          }
        }
        shutDown(keeping: frame)
      }
    }

    private func shutDown(keeping frame: WindowFrame?) {
      if let frame { frames.write(frame) }
      report?.closed(savedFrame: frame)
      let environment = environment
      let keepingAgentsRunning = Self.keepsAgentsRunning(in: environment)
      Task {
        try? await Task.sleep(for: Self.shutdownDeadline)
        environment.diagnostics.record(.lifecycle, .error, "app.quitDeadlineReached")
        environment.diagnostics.flush()
        exit(0)
      }
      Task { [report] in
        await environment.shutdown(keepingAgentsRunning: keepingAgentsRunning)
        report?.shutDown(keepingAgentsRunning: keepingAgentsRunning)
        exit(0)
      }
    }

    /// The Mac's `shutdownDeadline`: three seconds of grace per terminal, and the writes around it.
    private static let shutdownDeadline: Duration = .seconds(6)

    /// Whether the agents go on once the window is closed, as the Mac decides it: no agent in the
    /// host, nothing to keep; otherwise the quit preference. The Mac's question, for "Ask", is not
    /// asked here yet: the agents are left running, its first answer, which loses nothing — the
    /// next launch finds them as they were.
    private static func keepsAgentsRunning(in environment: DesktopEnvironment) -> Bool {
      guard environment.hostedRunningCount > 0 else { return false }
      switch environment.appModel.quitBehavior {
      case .keepRunning, .ask: return true
      case .stopAll: return false
      }
    }

  }

  #if os(Windows)
    typealias NativeSidebarList = WinUISidebarList
  #else
    typealias NativeSidebarList = GtkSidebarList
  #endif
#endif
