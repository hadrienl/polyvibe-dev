import Foundation
import Observation
import VibeApplication
import VibeDomain
import VibePresentation
import VibeTerminal

/// A question the window asks over everything else (#493, #494), as a native dialog draws it: what
/// it asks, its answers, and, when the answer can be kept, "Don't ask again".
public struct WindowQuestion: Equatable, Sendable {
  /// The question asked, whatever its words have become meanwhile: the dialog on screen is kept.
  public let id: String
  public let title: String
  public let message: String
  /// In the Mac's order, two or three at most, which is all a dialog of Windows has room for.
  public let answers: [String]
  /// The answer of Return; and that of Escape, or of a dialog closed without one.
  public let defaultAnswer: Int
  public let cancelAnswer: Int
  /// The words of the box that keeps the answer, when it can be kept.
  public let dontAskAgain: String?

  public init(
    id: String, title: String, message: String, answers: [String], defaultAnswer: Int? = nil,
    cancelAnswer: Int? = nil, dontAskAgain: String? = nil
  ) {
    self.id = id
    self.title = title
    self.message = message
    self.answers = answers
    let last = answers.count - 1
    self.cancelAnswer = cancelAnswer ?? last
    // Cancel, unless the question says otherwise: the key that asked must not also answer.
    self.defaultAnswer = defaultAnswer ?? cancelAnswer ?? last
    self.dontAskAgain = dontAskAgain
  }
}

extension WindowQuestion {
  /// Before quitting with `hosted` agents that could go on in the background, `inProcess` others
  /// that stop either way, and side terminals.
  public static func quitting(
    hosted: Int, inProcess: Int, hasSideTerminals: Bool
  ) -> WindowQuestion {
    QuestionWording.quitting(
      hosted: hosted, inProcess: inProcess, hasSideTerminals: hasSideTerminals)
  }

  /// Before a button of the settings does what cannot be undone; nil when it asks nothing.
  @MainActor
  public static func confirming(_ button: SettingsButton) -> WindowQuestion? {
    guard let confirmation = button.confirmation else { return nil }
    return WindowQuestion(
      id: "settings-\(button.id)", title: confirmation.title.string,
      message: confirmation.message.string,
      answers: [confirmation.confirm.string, SettingsForm.cancelTitle.string])
  }
}

/// Every question the Mac's window asks before a session's agent is stopped, moved or started, and
/// what a command could not do, one at a time (#493, #494): the model holds the question, this
/// words it as `RootView` does, and hands the answer back to the same calls.
///
/// One place for all of them, because WinUI shows one dialog at a time.
@MainActor
@Observable
public final class WindowQuestions {
  private struct Entry {
    let question: WindowQuestion
    /// One per answer, told whether to ask again.
    let perform: [@MainActor (Bool) -> Void]
  }

  private let model: AppModel
  private let sidebar: SidebarPresentation
  /// A question asked by the application itself, not by the model: before quitting.
  private var asked: Entry?
  @ObservationIgnored private var askedCount = 0
  /// The system's panel that says where a file goes, given a name for it (#905). It may never
  /// answer: a panel cancelled saves nothing.
  @ObservationIgnored public var chooseDestination:
    (@MainActor (String, @escaping @MainActor (URL?) -> Void) -> Void)?

  public init(model: AppModel, sidebar: SidebarPresentation) {
    self.model = model
    self.sidebar = sidebar
  }

  /// The question to show now, if any.
  public var current: WindowQuestion? { entry?.question }

  /// The answer given to `question`. Ignored when it is no longer the one asked.
  public func answer(_ index: Int, to question: WindowQuestion, dontAskAgain: Bool = false) {
    guard let entry, entry.question.id == question.id, entry.perform.indices.contains(index)
    else { return }
    entry.perform[index](!(dontAskAgain && entry.question.dontAskAgain != nil))
  }

  /// Asks a question of the application's own, over any other, and waits for its answer. One still
  /// unanswered is cancelled.
  public func ask(_ question: WindowQuestion) async -> (answer: Int, dontAskAgain: Bool) {
    if let asked { asked.perform[asked.question.cancelAnswer](true) }
    askedCount += 1
    let question = WindowQuestion(
      id: "asked-\(askedCount)-\(question.id)", title: question.title, message: question.message,
      answers: question.answers, defaultAnswer: question.defaultAnswer,
      cancelAnswer: question.cancelAnswer, dontAskAgain: question.dontAskAgain)
    return await withCheckedContinuation { continuation in
      asked = Entry(
        question: question,
        perform: question.answers.indices.map { index in
          { [weak self] askAgain in
            self?.asked = nil
            continuation.resume(returning: (index, !askAgain))
          }
        })
    }
  }

  /// Before quitting with agents left at work, as the Mac asks it: whether they go on in the
  /// background, or `nil` to stay. Asked only when there is something to leave, and only when the
  /// settings say to ask; "Don't ask again" writes the answer there.
  ///
  /// - Parameter ready: a version put off, installed as the application quits (#515). One that speaks
  ///   another core of the host's protocol could not take back agents left running: not offered.
  public func leavesAgentsRunning(
    in environment: DesktopEnvironment, installing ready: UpdateCandidate? = nil
  ) async -> Bool? {
    let hosted = environment.hostedRunningCount
    guard hosted > 0 else { return false }
    if let ready, let speaks = ready.hostProtocol, speaks != TerminalHost.protocolVersion {
      if model.quitBehavior == .stopAll { return false }
      let question = UpdateWording.quitting(installing: ready.version)
      return await ask(question).answer == question.cancelAnswer ? nil : false
    }
    switch model.quitBehavior {
    case .keepRunning: return true
    case .stopAll: return false
    case .ask: break
    }
    let question = QuestionWording.quitting(
      hosted: hosted, inProcess: environment.launcher.inProcessRunningCount,
      hasSideTerminals: environment.terminals.runningTerminalCount > 0)
    let (answer, dontAskAgain) = await ask(question)
    guard answer != question.cancelAnswer else { return nil }
    let keeps = answer == 0
    if dontAskAgain { model.quitBehavior = keeps ? .keepRunning : .stopAll }
    return keeps
  }

  /// Notes that could not be written (#498), before quitting loses them.
  public func ask(about notes: NotesPane.UnsavedNotes) async -> NotesAnswer {
    let question = WindowQuestion(
      id: "notes", title: notes.title, message: notes.message,
      answers: [notes.copyTitle, notes.quitTitle, notes.cancelTitle])
    return switch await ask(question).answer {
    case 0: .copy
    case 1: .quit
    default: .cancel
    }
  }

  public enum NotesAnswer: Sendable {
    case copy
    case quit
    case cancel
  }

  /// The first asked, the most pressing first. One at a time: a chain of `??` this long is more
  /// than the compiler can check.
  private var entry: Entry? {
    let readings: [@MainActor (WindowQuestions) -> Entry?] = [
      { $0.asked }, { $0.identityFailure }, { $0.close }, { $0.terminalClose }, { $0.setAside },
      { $0.coordinatorStop },
      { $0.archive }, { $0.statusRestart }, { $0.batch }, { $0.restartFailure },
      { $0.detachWarning }, { $0.notice }, { $0.diagnosticsExport },
    ]
    for reading in readings {
      if let entry = reading(self) { return entry }
    }
    return nil
  }

  // MARK: - One session

  private var close: Entry? {
    guard let request = model.pendingCloseRequest else { return nil }
    let (model, session, status) = (model, request.session, request.status)
    let offersKeeping =
      status.map { model.moveCloseOffersDontAskAgain(session, to: $0) } ?? true
    return Entry(
      question: WindowQuestion(
        id: "close-\(session.id)-\(String(describing: status))",
        title: QuestionWording.close(session.name), message: closeMessage(for: session),
        answers: [
          status == nil ? QuestionWording.closeSession : QuestionWording.moveAndClose,
          QuestionWording.cancel,
        ],
        dontAskAgain: offersKeeping ? QuestionWording.dontAskAgain : nil),
      perform: [
        { askAgain in
          Task { await model.confirmClose(session.id, movingTo: status, askAgain: askAgain) }
        },
        { _ in model.cancelClose() },
      ])
  }

  private var archive: Entry? {
    guard let session = model.pendingArchive else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "archive-\(session.id)", title: QuestionWording.archive(session.name),
        message: archiveMessage(for: session),
        answers: [QuestionWording.archive, QuestionWording.cancel],
        dontAskAgain: model.archiveOffersDontAskAgain(session)
          ? QuestionWording.dontAskAgain : nil),
      perform: [
        { askAgain in Task { await model.archive(session.id, askAgain: askAgain) } },
        { _ in model.cancelArchive() },
      ])
  }

  /// A side terminal closed while a command runs in it (#504).
  private var terminalClose: Entry? {
    guard let pending = model.pendingTerminalClose else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "terminal-\(pending.terminalID)", title: QuestionWording.closeTerminalQuestion,
        message: QuestionWording.stillRunning(pending.command),
        answers: [QuestionWording.closeTerminal, QuestionWording.cancel]),
      perform: [
        { _ in model.confirmCloseDrawerTerminal(pending) },
        { _ in model.cancelCloseDrawerTerminal() },
      ])
  }

  /// A session whose agent runs, moved to To Do or Waiting (#353).
  private var setAside: Entry? {
    guard let request = model.pendingSetAside else { return nil }
    let model = model
    let commands = model.runningDrawerCommands(of: request.session.id)
    var message = QuestionWording.setAside(to: request.status)
    if !commands.isEmpty {
      message += " " + QuestionWording.closingStops(QuestionWording.list(commands))
    }
    return Entry(
      question: WindowQuestion(
        id: "aside-\(request.session.id)-\(request.status)",
        title: QuestionWording.close(request.session.name), message: message,
        answers: [
          QuestionWording.moveAndClose, QuestionWording.keepOpen, QuestionWording.cancel,
        ],
        dontAskAgain: QuestionWording.dontAskAgain),
      perform: [
        { askAgain in
          Task { await model.confirmSetAside(request, closing: true, askAgain: askAgain) }
        },
        { askAgain in
          Task { await model.confirmSetAside(request, closing: false, askAgain: askAgain) }
        },
        { _ in model.cancelSetAside() },
      ])
  }

  /// A coordinator stopped while children of its still run (#352).
  private var coordinatorStop: Entry? {
    guard let stop = model.pendingCoordinatorStop else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "coordinator-\(stop.session.id)-\(stop.action)",
        title: stop.action == .close
          ? QuestionWording.close(stop.session.name) : QuestionWording.archive(stop.session.name),
        message: QuestionWording.childrenRunning(stop.runningChildren),
        answers: [
          QuestionWording.stopAll, QuestionWording.stopCoordinatorOnly, QuestionWording.cancel,
        ]),
      perform: [
        { _ in Task { await model.confirmCoordinatorStop(stop, includingChildren: true) } },
        { _ in Task { await model.confirmCoordinatorStop(stop, includingChildren: false) } },
        { _ in model.cancelCoordinatorStop() },
      ])
  }

  /// A status shortcut that would start a closed session's agent (#240).
  private var statusRestart: Entry? {
    guard let restart = model.pendingStatusRestart else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "status-\(restart.session.id)-\(restart.status)",
        title: QuestionWording.restart(restart.session.name),
        message: QuestionWording.movingRestarts(to: restart.status),
        answers: [QuestionWording.moveAndRestart, QuestionWording.cancel]),
      perform: [
        { _ in Task { await model.confirmStatusRestart(restart) } },
        { _ in model.cancelStatusRestart() },
      ])
  }

  // MARK: - Several sessions

  private var batch: Entry? {
    guard let question = sidebar.question, let confirmation = model.pendingBatch else {
      return nil
    }
    let sidebar = sidebar
    let kinds = question.answers.map(\.kind)
    return Entry(
      question: WindowQuestion(
        id: "batch-\(confirmation.id)", title: question.title, message: question.message,
        answers: question.answers.map(\.title),
        // Many agents to restart (#192): moving without restarting is the Mac's default.
        defaultAnswer: kinds.firstIndex(of: .withoutRestart),
        cancelAnswer: kinds.firstIndex(of: .cancel),
        dontAskAgain: confirmation.offersDontAskAgain ? QuestionWording.dontAskAgain : nil),
      perform: kinds.map { kind in { askAgain in sidebar.answer(kind, askAgain: askAgain) } })
  }

  // MARK: - What could not be done

  private var identityFailure: Entry? {
    guard let failure = model.identityFailure else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "identity", title: QuestionWording.notChanged, message: failure,
        answers: [QuestionWording.ok]),
      perform: [{ _ in model.dismissIdentityFailure() }])
  }

  private var restartFailure: Entry? {
    guard let failure = model.restartFailure else { return nil }
    let model = model
    // The session, not its name alone: two of the same name are two questions, one after the other.
    let session = failure.sessionID.map { "\($0)" } ?? failure.sessionName
    return Entry(
      question: WindowQuestion(
        id: "restart-\(session)", title: failure.message,
        message: failure.suggestion ?? "", answers: [QuestionWording.ok]),
      perform: [{ _ in model.dismissRestartFailure() }])
  }

  /// An agent stopped whose process did not answer.
  private var detachWarning: Entry? {
    guard let warning = model.detachWarning else { return nil }
    let model = model
    return Entry(
      question: WindowQuestion(
        id: "detach-\(warning.processIdentifier)", title: warning.message, message: "",
        answers: [QuestionWording.ok]),
      perform: [{ _ in model.dismissDetachWarning() }])
  }

  private var notice: Entry? {
    guard let notice = sidebar.notice else { return nil }
    let sidebar = sidebar
    return Entry(
      question: WindowQuestion(
        id: "notice-\(notice.title)", title: notice.title, message: notice.message,
        answers: [notice.dismissTitle]),
      perform: [{ _ in sidebar.dismissNotice() }])
  }

  // MARK: - Diagnostics

  /// The Mac's sheet, without the text of the files (#905): they are read in the archive, before
  /// the user attaches it to a report.
  private var diagnosticsExport: Entry? {
    guard let export = model.diagnosticsExport, export.state == .ready else { return nil }
    let model = model
    let size = ByteCountFormatter.string(
      fromByteCount: Int64(export.totalBytes), countStyle: .file)
    let hasCrashFiles = (model.detailedLog?.crashFiles?.count() ?? 0) > 0
    return Entry(
      question: WindowQuestion(
        id: "diagnostics-\(export.id)", title: QuestionWording.exportDiagnostics,
        message: [
          QuestionWording.diagnosticsExclusions,
          hasCrashFiles ? QuestionWording.crashFilesLeftOut : nil, QuestionWording.nothingSent,
          "\(QuestionWording.files(export.files.count)), \(size)",
        ].compactMap { $0 }.joined(separator: "\n\n"),
        answers: [QuestionWording.save, QuestionWording.cancel], defaultAnswer: 0),
      perform: [
        { [weak self] _ in
          model.endDiagnosticsExport()
          self?.chooseDestination?(export.suggestedFileName) { url in
            Task { await self?.save(export, to: url) }
          }
        },
        { _ in model.endDiagnosticsExport() },
      ])
  }

  private func save(_ export: DiagnosticsExportModel, to url: URL?) async {
    if let url { await export.saveInBackground(to: url) }
    let message =
      switch export.state {
      case .saved(let name): QuestionWording.saved(name)
      case .failed(let reason): reason
      case .collecting, .ready: QuestionWording.notSaved
      }
    let said = WindowQuestion(
      id: "diagnostics-end", title: QuestionWording.exportDiagnostics, message: message,
      answers: [QuestionWording.done])
    _ = await ask(said)
  }

  // MARK: - What closing stops

  private func closeMessage(for session: WorkSession) -> String {
    let drawer = drawerSentence(for: session)
    // Only side terminals at work (#115): the agent has nothing left to stop.
    if let drawer, model.launcher?.isRunning(session.id) != true { return drawer }
    return [QuestionWording.agentStopped, drawer].compactMap { $0 }.joined(separator: " ")
  }

  private func archiveMessage(for session: WorkSession) -> String {
    let isRunning = model.pane(for: session.id)?.status == .running
    return [
      isRunning ? QuestionWording.runningAgentStopped : nil, QuestionWording.nothingDeleted,
      drawerSentence(for: session),
    ].compactMap { $0 }.joined(separator: " ")
  }

  /// The commands a close or an archive stops in the session's side terminals (#43), named.
  private func drawerSentence(for session: WorkSession) -> String? {
    let commands = model.runningDrawerCommands(of: session.id)
    return commands.isEmpty ? nil : QuestionWording.drawerStopped(QuestionWording.list(commands))
  }
}

/// The Mac's own sentences, from the catalog its views say them from.
enum QuestionWording {
  static var exportDiagnostics: String {
    String(localized: "Export Diagnostics", bundle: .target("VibeUI"))
  }
  static var diagnosticsExclusions: String {
    String(
      localized:
        "Not included: what the terminals showed, prompts, notes, and the names of sessions and folders.",
      bundle: .target("VibeUI"))
  }
  static var crashFilesLeftOut: String {
    String(
      localized:
        "The crash files are not included either, as they may contain fragments of your sessions: Settings › Privacy shows them.",
      bundle: .module)
  }
  static var nothingSent: String {
    String(
      localized: "Read the file, then attach it to a report yourself: nothing is sent.",
      bundle: .module)
  }
  static func files(_ count: Int) -> String {
    String(localized: "\(count) files", bundle: .target("VibeUI"))
  }
  static var save: String { String(localized: "Save…", bundle: .target("VibeUI")) }
  static func saved(_ name: String) -> String {
    String(localized: "Saved as \(name).", bundle: .target("VibeUI"))
  }
  static var notSaved: String {
    String(localized: "The file could not be saved.", bundle: .target("VibePresentation"))
  }
  static var done: String { String(localized: "Done", bundle: .target("VibeUI")) }

  static func quitting(hosted: Int, inProcess: Int, hasSideTerminals: Bool) -> WindowQuestion {
    var message = [
      String(
        localized: """
          You can leave them working in the background and find them as they are the next time you \
          open Polyvibe. A restart of the computer stops them.
          """, bundle: .module)
    ]
    if hasSideTerminals {
      message.append(
        String(
          localized:
            "Their side terminals follow them: left running with them, or stopped with them.",
          bundle: .module))
    }
    if inProcess > 0 {
      message.append(
        String(
          localized: "\(inProcess) other agents run inside Polyvibe and will stop either way.",
          bundle: .module))
    }
    return WindowQuestion(
      id: "quit",
      title: hosted == 1
        ? String(localized: "An agent is still running.", bundle: .module)
        : String(localized: "Agents are running in \(hosted) sessions.", bundle: .module),
      message: message.joined(separator: "\n\n"),
      answers: [
        String(localized: "Keep Running", bundle: .module), stopAll, cancel,
      ],
      // The Mac's default: it loses nothing.
      defaultAnswer: 0, dontAskAgain: dontAskAgain)
  }

  static func list(_ commands: [String]) -> String {
    commands.map { "“\($0)”" }.formatted(.list(type: .and).locale(.interface))
  }

  static func close(_ name: String) -> String {
    String(localized: "Close “\(name)”?", bundle: .target("VibeUI"))
  }
  static func archive(_ name: String) -> String {
    String(localized: "Archive “\(name)”?", bundle: .target("VibeUI"))
  }
  static func restart(_ name: String) -> String {
    String(localized: "Restart “\(name)”?", bundle: .target("VibeUI"))
  }
  static var cancel: String { String(localized: "Cancel", bundle: .target("VibeUI")) }
  static var ok: String { String(localized: "OK", bundle: .target("VibeUI")) }
  static var archive: String { String(localized: "Archive", bundle: .target("VibeUI")) }
  static var closeTerminal: String {
    String(localized: "Close Terminal", bundle: .target("VibeUI"))
  }
  static var closeTerminalQuestion: String {
    String(localized: "Close this terminal?", bundle: .target("VibeUI"))
  }
  static func stillRunning(_ command: String) -> String {
    String(
      localized: "“\(command)” is still running in this terminal and will be stopped.",
      bundle: .target("VibeUI"))
  }
  static var closeSession: String {
    String(localized: "Close Session", bundle: .target("VibeUI"))
  }
  static var moveAndClose: String {
    String(localized: "Move and Close", bundle: .target("VibeUI"))
  }
  static var moveAndRestart: String {
    String(localized: "Move and Restart", bundle: .target("VibeUI"))
  }
  static var keepOpen: String { String(localized: "Keep Open", bundle: .target("VibeUI")) }
  static var stopAll: String { String(localized: "Stop All", bundle: .target("VibeUI")) }
  static var stopCoordinatorOnly: String {
    String(localized: "Stop the Coordinator Only", bundle: .target("VibeUI"))
  }
  static var dontAskAgain: String {
    String(localized: "Don’t ask again", bundle: .target("VibeUI"))
  }
  static var notChanged: String {
    String(localized: "The session could not be changed.", bundle: .target("VibeUI"))
  }
  static var agentStopped: String {
    String(
      localized: "The agent will be stopped. The session can be restarted later.",
      bundle: .target("VibeUI"))
  }
  static var runningAgentStopped: String {
    String(localized: "Its running agent will be stopped.", bundle: .target("VibeUI"))
  }
  static var nothingDeleted: String {
    String(
      localized: """
        Nothing is deleted: notes, repositories and Git metadata are kept, and the session stays \
        readable under Archived. It can no longer be reopened until it is unarchived.
        """,
      bundle: .target("VibeUI"))
  }
  static func drawerStopped(_ list: String) -> String {
    String(
      localized: "What runs in its side terminals will be stopped: \(list).",
      bundle: .target("VibeUI"))
  }
  static func closingStops(_ list: String) -> String {
    String(
      localized: "Closing it also stops what runs in its side terminals: \(list).",
      bundle: .target("VibeUI"))
  }
  static func setAside(to status: SessionTaskStatus) -> String {
    String(
      localized: """
        It moves to \(String(localized: status.label)). Its agent can be stopped now and \
        the session restarted later, or keep running.
        """,
      bundle: .target("VibeUI"))
  }
  static func movingRestarts(to status: SessionTaskStatus) -> String {
    String(
      localized: "Moving it to \(String(localized: status.label)) starts its agent again.",
      bundle: .target("VibeUI"))
  }
  static func childrenRunning(_ count: Int) -> String {
    String(
      localized:
        "\(count) child sessions are still running. Children left running go on, and find their coordinator when it starts again.",
      bundle: .target("VibeUI"))
  }
}
