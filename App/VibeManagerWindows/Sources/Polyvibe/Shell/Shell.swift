#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePersistence
  import VibePresentation

  /// A session as the sidebar lists it: its name, and the folder it works in.
  struct ShellSessionRow: Identifiable, Equatable {
    let id: SessionID
    let name: String
    let folder: String

    init(_ session: WorkSession) {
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
    /// The sessions of the sidebar: the rows the Mac's sidebar draws, in its order.
    let sessions: ModelMirror<[ShellSessionRow]>
    let selection: ModelMirror<SessionID?>
    /// The session selected, as the detail shows it.
    let selectedSession: ModelMirror<ShellSessionRow?>
    /// Where the window was left at the last launch, read before it opens.
    let restoredFrame: WindowFrame?
    /// The menus, and their shortcuts: the commands of the parts ported so far (#493).
    let menus: ShellMenus
    private let frames: FileWindowFrameStore
    private let report: ShellReport?
    private var selectionReport: ModelWatch<[String]>?
    private var window: NativeWindow?
    private var started = false
    private var isClosing = false

    private init() {
      let hooks = ShellHooks.make()
      let environment = DesktopEnvironment(hooks: hooks)
      self.environment = environment
      let model = environment.appModel
      sessions = ModelMirror { Self.sidebarRows(of: model) }
      selection = ModelMirror { model.selectedSessionID }
      selectedSession = ModelMirror {
        model.selectedSessionID.flatMap { id in
          model.sessions.first { $0.id == id }.map(ShellSessionRow.init)
        }
      }
      frames = FileWindowFrameStore(directory: environment.dataDirectory)
      restoredFrame = frames.read()
      report = ShellReport(environment: ProcessInfo.processInfo.environment)
      menus = ShellMenus(
        menus: DesktopMenus(model: model, surfaces: .sessionList, openURL: hooks.openURL))
    }

    /// The size the window opens at: the one kept where the system lets an application choose it,
    /// the Mac's default otherwise.
    var initialSize: (width: Int, height: Int) {
      WindowPlacement.defaultSize(restoring: restoredFrame) ?? (1_180, 760)
    }

    /// What the sidebar lists: the rows the Mac's sidebar draws (`displayedSessions`) — the column
    /// on screen, in its order, a folded group's sessions left out —, which Ctrl+1…9 number and
    /// the next and previous sessions walk. Read by its mirror, and by the report straight from
    /// the model — the mirror catches up on the next turn of the main actor.
    private static func sidebarRows(of model: AppModel) -> [ShellSessionRow] {
      model.displayedSessions.map(ShellSessionRow.init)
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
          shown: Self.sidebarRows(of: environment.appModel).map(\.id),
          selected: environment.appModel.selectedSessionID, stored: stored,
          restoredFrame: restoredFrame)
        if let report {
          let model = environment.appModel
          selectionReport = ModelWatch({
            model.selectedSession.map { [$0.name, String(describing: $0.taskStatus)] } ?? []
          }) { report.selected($0.first, status: $0.last) }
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
      NativeHooks.decorate(window: window)
      WindowPlacement.restore(restoredFrame, on: window)
      WindowPlacement.interceptClose(of: window) { [weak self] frame in self?.quit(keeping: frame) }
      WindowActivation.presentOnActivation(of: window) { [report] in report?.activated() }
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

    func select(_ id: SessionID?) {
      guard let id, id != environment.appModel.selectedSessionID else { return }
      environment.appModel.select(id)
    }
  }
#endif
