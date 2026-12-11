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
    /// The sessions of the sidebar, those not archived, as the Mac's sidebar opens on them.
    let sessions: ModelMirror<[ShellSessionRow]>
    let selection: ModelMirror<SessionID?>
    /// The session selected, as the detail shows it.
    let selectedSession: ModelMirror<ShellSessionRow?>
    /// Where the window was left at the last launch, read before it opens.
    let restoredFrame: WindowFrame?
    private let frames: FileWindowFrameStore
    private let report: ShellReport?
    private var window: NativeWindow?
    private var started = false

    private init() {
      let environment = DesktopEnvironment()
      self.environment = environment
      let model = environment.appModel
      sessions = ModelMirror {
        model.sessions.filter { $0.status != .archived }.map(ShellSessionRow.init)
      }
      selection = ModelMirror { model.selectedSessionID }
      selectedSession = ModelMirror {
        model.selectedSessionID.flatMap { id in
          model.sessions.first { $0.id == id }.map(ShellSessionRow.init)
        }
      }
      frames = FileWindowFrameStore(directory: environment.dataDirectory)
      restoredFrame = frames.read()
      report = ShellReport(environment: ProcessInfo.processInfo.environment)
    }

    /// The size the window opens at: the one kept where the system lets an application choose it,
    /// the Mac's default otherwise.
    var initialSize: (width: Int, height: Int) {
      WindowPlacement.defaultSize(restoring: restoredFrame) ?? (1_180, 760)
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
          sessions: environment.appModel.sessions, selected: environment.appModel.selectedSessionID,
          stored: stored, restoredFrame: restoredFrame)
      }
    }

    /// The window, once SwiftCrossUI made it: its title bar, its place put back, and its place
    /// kept as it closes.
    func attach(window: NativeWindow) {
      guard self.window == nil else { return }
      self.window = window
      NativeHooks.decorate(window: window)
      WindowPlacement.restore(restoredFrame, on: window)
      WindowPlacement.observeClose(of: window) { [frames, report] frame in
        frames.write(frame)
        report?.closed(savedFrame: frame)
      }
    }

    func select(_ id: SessionID?) {
      guard let id, id != environment.appModel.selectedSessionID else { return }
      environment.appModel.select(id)
    }
  }
#endif
