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
    /// The sessions of the sidebar, those not archived, as the Mac's sidebar opens on them.
    let sessions: ModelMirror<[ShellSessionRow]>
    let selection: ModelMirror<SessionID?>
    let settings: ModelMirror<SettingsSnapshot>
    /// The session selected, as the detail shows it.
    let selectedSession: ModelMirror<ShellSessionRow?>
    /// The conversation of the session selected, written into its native text view (#495).
    let conversation = ConversationScreen()
    /// Where the window was left at the last launch, read before it opens.
    let restoredFrame: WindowFrame?
    private let frames: FileWindowFrameStore
    private let report: ShellReport?
    private let proof: ConversationProof?
    private var window: NativeWindow?
    private var started = false
    private var isClosing = false

    private init() {
      let environment = DesktopEnvironment()
      self.environment = environment
      let model = environment.appModel
      sessions = ModelMirror { Self.sidebarRows(of: model) }
      settings = ModelMirror { SettingsSnapshot(model: model) }
      selection = ModelMirror { model.selectedSessionID }
      selectedSession = ModelMirror {
        model.selectedSessionID.flatMap { id in
          model.sessions.first { $0.id == id }.map(ShellSessionRow.init)
        }
      }
      frames = FileWindowFrameStore(directory: environment.dataDirectory)
      restoredFrame = frames.read()
      report = ShellReport(environment: ProcessInfo.processInfo.environment)
      proof = ConversationProof(environment: ProcessInfo.processInfo.environment)
      // The interface proof's conversation replaces the session selected (#495).
      if proof == nil { followSelection() }
    }

    /// Shows the conversation of the session selected, and again each time the selection
    /// changes — read under Swift's observation, as `ModelMirror` reads, without a SwiftCrossUI
    /// view laid out again for it.
    private func followSelection() {
      let model = environment.appModel
      let session = Observation.withObservationTracking {
        model.selectedSessionID.flatMap { id in model.sessions.first { $0.id == id } }
      } onChange: { [weak self] in
        Task { @MainActor in self?.followSelection() }
      }
      conversation.show(session, in: model.conversations)
    }

    /// The size the window opens at: the one kept where the system lets an application choose it,
    /// the Mac's default otherwise.
    var initialSize: (width: Int, height: Int) {
      WindowPlacement.defaultSize(restoring: restoredFrame) ?? (1_180, 760)
    }

    /// What the sidebar lists: the sessions not archived, as the Mac's sidebar opens on them. Read
    /// by its mirror, and by the report straight from the model — the mirror catches up on the
    /// next turn of the main actor.
    private static func sidebarRows(of model: AppModel) -> [ShellSessionRow] {
      model.sessions.filter { $0.status != .archived }.map(ShellSessionRow.init)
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
      }
    }

    /// The window, once SwiftCrossUI made it: its title bar, its place put back, and closing it
    /// quits the application the way the Mac quits.
    func attach(window: NativeWindow) {
      guard self.window == nil else { return }
      self.window = window
      // The window's queue, which the conversation's view posts its idle work to (#495).
      NativeHooks.prepare(window: window)
      NativeHooks.decorate(window: window)
      WindowPlacement.restore(restoredFrame, on: window)
      WindowPlacement.interceptClose(of: window) { [weak self] frame in self?.quit(keeping: frame) }
      proof?.run(on: conversation)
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
