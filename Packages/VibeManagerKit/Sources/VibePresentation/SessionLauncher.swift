import Foundation
import Observation
import VibeApplication
import VibeDomain

/// Starts the terminal and the agent of a session, and keeps one pane per session alive.
///
/// The pane outlives a tab change on purpose: #8 needs each terminal to keep its state and its
/// scroll, and an agent must never be restarted just because the user looked at another session.
/// What a start attempt did, rather than whether it "worked".
///
/// The distinction that matters is the middle one: a session that turned out to be running
/// already was not started, and is not a failure either — reported as one it produced an error
/// banner over a perfectly healthy agent.
public enum SessionStartOutcome: Equatable, Sendable {
  case started
  case alreadyRunning
  /// `reason` is filled when the launcher knows something the pane cannot say — because the pane
  /// was released, or because nothing was ever wrong with the terminal itself.
  case failed(reason: String?)

  public var isRunningNow: Bool {
    switch self {
    case .started, .alreadyRunning: return true
    case .failed: return false
    }
  }
}

@MainActor
@Observable
public final class SessionLauncher: SessionRuntime, SessionRestarting, SessionHandOff {
  private let supervisor: any TerminalSupervisor
  private let repository: any SessionRepository
  private let agents: any AgentProviderResolving
  private let changeStatus: ChangeSessionStatus
  private let changeTaskStatus: ChangeTaskStatus
  /// Where what is running is written down, for the next launch to read. Absent in a workspace
  /// assembled without the system around it, and the launcher then simply keeps no record.
  private let recorder: SessionRuntimeRecorder?
  /// Where each run of an agent is written down for the usage figures (#18). Absent in a workspace
  /// assembled without it, and no run is then recorded.
  private let usage: UsageRecorder?
  /// What each session's agent is doing (#45). Absent in a workspace assembled without it, and no
  /// activity is then followed.
  private let activity: TrackAgentActivity?
  /// Sets each launch up to report its agent's activity.
  private let reportActivity: ReportAgentActivity?
  /// Sets each launch up with the tools of its session's web view (#69).
  private let provideTools: ProvideAgentTools?
  /// Does what a provider can only do when its process is about to start: an endpoint starts its
  /// gateway and gives the session its token (#107).
  private let prepareLaunch: PrepareAgentLaunch?
  /// Asked when a CLI needs its hooks approved before the first launch that carries them. Until
  /// the workspace sets it, the answer is no: the agent then simply runs without hooks.
  public var askHookConsent: AgentHookConsentRequest = { _, _ in .undecided }

  private let diagnostics: Diagnostics
  /// When each running process was seen starting, for the duration its exit is logged with.
  private var startedAt: [SessionID: ContinuousClock.Instant] = [:]
  private var panes: [SessionID: TerminalPaneModel] = [:] {
    didSet {
      let kept = paneSessionIDs.filter { panes[$0] != nil }
      let known = Set(kept)
      // Assigned whole, and only when it changes: an equal list tells no view.
      paneSessionIDs = kept + panes.keys.filter { !known.contains($0) }
    }
  }
  /// The sessions that have a pane, in the order their panes were made: what the window mounts
  /// (#254). Changes only when a pane is made or released — never with what a terminal writes —
  /// and walks a few sessions rather than every one the store keeps, archived ones included.
  public private(set) var paneSessionIDs: [SessionID] = []
  private var observers: [SessionID: any AgentLaunchObserver] = [:]
  private var outputTasks: [SessionID: Task<Void, Never>] = [:]
  private var exitTasks: [SessionID: Task<Void, Never>] = [:]
  /// Tells the activity tracker that a terminal wrote something: the only signal an agent without
  /// hooks gives.
  private var activityTasks: [SessionID: Task<Void, Never>] = [:]
  /// Which exit watch is the current one for a session.
  ///
  /// Cancelling a task only asks. A watch that has already seen its process end, and is waiting
  /// its turn on the main actor, will still run: without this counter it could close a session
  /// that has just been relaunched, or drop a newer watch's entry and leave it untrackable.
  private var exitGenerations: [SessionID: Int] = [:]

  /// Called once a session's own process has ended and the store has been told. The workspace
  /// uses it to refresh: an agent that typed `exit` must not leave a session listed as running.
  /// Called with the state the process actually ended in.
  ///
  /// The state travels with the callback rather than being read back from the pane: the pane is
  /// driven by its own attachment, on its own task, and a listener that asked it what happened
  /// could be told "still running" about a process that had already exited.
  public var sessionDidClose: (@MainActor (SessionID, TerminalProcessState) -> Void)?

  /// Told of an address clicked in a session's terminal, or chosen from its menu (#69, #186).
  /// Unset, it opens in the default browser.
  public var openLink: (@MainActor (SessionID, URL, LinkGesture) -> Void)?
  /// Whether a session has a web view, for the menu of a link in its terminal (#186).
  public var hasWebView: (@MainActor (SessionID) -> Bool)?
  /// Told of what the user types into a session's terminal, or sends from its composer (#417).
  public var keyboardInput: (@MainActor (SessionID) -> Void)?
  /// Told of a session as an agent's launch wrote it: the identifier of its conversation, as soon
  /// as the agent has one (#574).
  public var agentRecorded: (@MainActor (WorkSession) -> Void)?

  /// The store as a launch's observer writes to it: what it records is told to `agentRecorded`.
  private var observedRepository: any SessionRepository {
    WriteReportingSessionRepository(repository) { [weak self] session in
      await self?.agentRecorded?(session)
    }
  }

  /// Told of each agent process as soon as it is known — started, or adopted from the terminal
  /// host — so that what it is can be read before its number could be given to another (#69).
  public var processDidStart: (@MainActor (SessionID, Int32) -> Void)?

  /// Told once a session's initial command is typed into its agent (#219): its panel, if it opens
  /// one, is looked for from then on.
  public var commandTyped: (@MainActor (SessionID, String) -> Void)?
  /// Told of the message a session was to start on, when it could not be typed (#505).
  public var messageNotTyped: (@MainActor (SessionID, String) -> Void)?
  /// Takes a session's input until the closure it returns is called, as the coordinators' messages
  /// and the user's own do: two texts never interleave.
  public var claimTyping: (@MainActor (SessionID) async -> @MainActor () -> Void)?
  /// What a session's agent does, as far as its hooks say.
  public var typingState: (@MainActor (SessionID) -> TypingState)?
  /// Where a message still to be typed is kept (#505); `nil` where an agent is always handed it.
  public var firstMessageStore: FirstMessageStore?
  /// The approval mode each running agent was started with (#915), which it keeps until it ends;
  /// none for one a version that did not write it down left running.
  public private(set) var launchApprovals: [SessionID: AgentLaunchApproval] = [:]
  /// The running agents started without limits the user set for them, until the user has read so.
  public internal(set) var sessionsWithoutUserLimits: Set<SessionID> = []
  /// The files written for the launches (#826); `nil` where no launch needs any.
  public var launchFiles: AgentLaunchFiles?
  private var firstMessages: [SessionID: (terminal: any TerminalSession, task: Task<Void, Never>)] =
    [:]

  /// The side terminals of each session's drawer (#43), which follow what happens to its agent.
  public weak var sideTerminals: (any SessionSideTerminals)?
  /// Sessions whose next stop must leave their side terminals running: an agent switch stops the
  /// agent and starts another, and the dev server in the drawer has nothing to do with that.
  private var preservingSideTerminals: Set<SessionID> = []

  /// How long a launch waits for the pane to measure itself before falling back to the spec's
  /// own size. Long enough for one layout pass, short enough never to feel like a delay.
  private let viewportTimeout: Duration

  /// The platform's (#492): the terminal emulator that reads a screen back, and the sound a
  /// refused link makes in a pane.
  @ObservationIgnored private let screenReading: TerminalScreenReading
  @ObservationIgnored private let refuseLink: @MainActor () -> Void
  /// The terminals made taller for a dialog, while its answer is typed (#915).
  @ObservationIgnored private var enlargedTerminals: [SessionID: EnlargedTerminal] = [:]

  package init(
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
    diagnostics: Diagnostics = .disabled,
    screenReading: TerminalScreenReading,
    refuseLink: @escaping @MainActor () -> Void
  ) {
    self.screenReading = screenReading
    self.refuseLink = refuseLink
    self.diagnostics = diagnostics
    firstMessageFiles = FirstMessageFiles(diagnostics: diagnostics)
    self.supervisor = supervisor
    self.repository = repository
    self.agents = agents
    self.recorder = recorder
    self.usage = usage
    self.activity = activity
    self.reportActivity = reportActivity
    self.provideTools = provideTools
    self.prepareLaunch = prepareLaunch
    self.viewportTimeout = viewportTimeout
    changeStatus = ChangeSessionStatus(repository: repository, clock: clock)
    changeTaskStatus = ChangeTaskStatus(repository: repository, clock: clock)
    if let activity { forwardConversationsNamed(by: activity) }
  }

  /// Hands each conversation an agent names through its hooks to the observer of its process
  /// (#144). Ends with the launcher: the stream is only read while it is there to act on it.
  private func forwardConversationsNamed(by activity: TrackAgentActivity) {
    Task { [weak self] in
      for await naming in await activity.conversationsNamed() {
        guard let self else { return }
        await self.observers[naming.sessionID]?.conversationNamed(naming.identifier)
      }
    }
  }

  /// A conversation the process named before its observer was there to be told.
  private func forwardConversationAlreadyNamed(_ id: SessionID) async {
    guard let observer = observers[id],
      let identifier = await activity?.conversationIdentifier(for: id)
    else { return }
    await observer.conversationNamed(identifier)
  }

  public func pane(for id: SessionID) -> TerminalPaneModel? {
    panes[id]
  }

  /// The process each running session's terminal started — its agent — for the web view's channel
  /// to know whose descendants it is talking to (#69).
  public func runningProcessIdentifiers() async -> [SessionID: Int32] {
    var result: [SessionID: Int32] = [:]
    for (id, pane) in panes {
      guard let terminal = pane.session,
        case .running(let processIdentifier) = await terminal.state()
      else { continue }
      result[id] = processIdentifier
    }
    return result
  }

  /// The sessions a launch is under way for, from its first check to its outcome: the hooks'
  /// consent, the tools and the gateway come before any pane, and can take as long as the user.
  public private(set) var launchesInFlight: Set<SessionID> = []

  /// Whether the session's agent runs, or a launch for it is under way: a second start then would
  /// ask for consent again and race the first to the terminal (#697).
  public func isRunning(_ id: SessionID) -> Bool {
    launchesInFlight.contains(id) || panes[id]?.status == .running
      || panes[id]?.status == .starting
  }

  /// Starts one launch. Returns `true` once the process is running.
  ///
  /// A session that already has a running pane is left alone rather than started twice: pressing
  /// Create twice, or restoring a session that is already up, must not fork a second agent.
  @discardableResult
  public func launch(session: WorkSession, plan: AgentLaunchPlan) async -> Bool {
    await start(session: session, plan: plan, notice: nil, run: UsageRunContext(kind: .start))
      .isRunningNow
  }

  /// - Parameter notice: a line written into the terminal just above the process, for a restart.
  ///   It travels with the launch rather than being posted beforehand, because posting it would
  ///   mean creating the pane first — and a pane that exists but has never started reads as
  ///   `starting`, which is exactly what this method refuses to start over.
  private func start(
    session: WorkSession,
    plan: AgentLaunchPlan,
    notice: String?,
    run: UsageRunContext,
    keepsTaskStatus: Bool = false
  ) async -> SessionStartOutcome {
    // An archived session is out of reach by design. Refusing here, rather than only hiding the
    // command, is what lets #10's Restart and #11's restore walk the whole store without having
    // to remember the rule — and it is how "no process stays attached" survives their arrival.
    guard session.status != .archived else {
      refused(session.id, DiagnosticToken("archived"))
      return .failed(reason: Self.archivedReason)
    }
    guard !isRunning(session.id) else { return .alreadyRunning }
    // Claimed before the first await, on the main actor: any start that comes while this one
    // waits — a Start from the phone on the session still stored closed — finds it running.
    launchesInFlight.insert(session.id)
    defer { launchesInFlight.remove(session.id) }
    // Asked of the store rather than of the value the caller holds. Between the moment a restart
    // read its session and the moment it gets here there is a detection and a launch plan, and a
    // session archived in that window would otherwise be handed a brand new process.
    if let current = try? await repository.session(id: session.id), current.status == .archived {
      refused(session.id, DiagnosticToken("archived"))
      return .failed(reason: Self.archivedReason)
    }
    let launchedAt = ContinuousClock.now
    // The hooks are part of the plan the process is started with. Asking whether a CLI may run
    // them can wait on the user, and the launch waits with it.
    let reported =
      await reportActivity?(plan, for: session.id, askConsent: askHookConsent)
      ?? ReportedLaunch(plan: plan, decoder: nil)
    // After the hooks: Codex's approval of them is keyed on the plan they were read from, and the
    // tool server is not theirs to approve.
    let toolsPlan = await provideTools?(reported.plan, for: session) ?? reported.plan
    // Last, and only now: an endpoint's gateway is started for a launch that is really happening,
    // never for a plan built to check a form.
    let plan: AgentLaunchPlan
    do {
      plan = try await prepareLaunch?(toolsPlan, session: session.id) ?? toolsPlan
    } catch {
      refused(session.id, DiagnosticToken("preparation"))
      return .failed(
        reason: (error as? LocalizedError)?.errorDescription ?? Self.preparationFailedReason)
    }

    // The pane a session already has is reused rather than replaced. The view that renders it
    // is keyed on the session id, so SwiftUI would keep its coordinator — and its keyboard and
    // resize wiring — pointed at a pane nobody renders any more.
    let pane = pane(for: session.id) ?? makePane(for: session.id, plan: plan)
    if let notice {
      pane.post(notice: notice)
    }
    await pane.start(spec: .agent(plan: plan))

    guard let terminal = pane.session else {
      // The separator announced a process that never started. Left queued it would be shown above
      // the *next* one, dating a restart that did not happen.
      _ = pane.takePendingNotice()
      var fields: [(name: StaticString, value: DiagnosticValue)] = [
        ("session", diagnostics.pseudonym(session.id)),
        ("provider", .token(plan.providerID.diagnosticToken)),
      ]
      if let error = pane.launchError {
        fields.append(("error", .token(error.diagnosticToken)))
        if let code = error.diagnosticCode { fields.append(("errorCode", .code(code))) }
      }
      diagnostics.log.record(
        DiagnosticEvent(.session, .error, "session.launchFailed", fields: fields))
      // The pane is kept, and it holds why: no reason is carried here, so the failure the user
      // reads is the terminal's own rather than a second, vaguer sentence over it.
      return .failed(reason: nil)
    }
    launchApprovals[session.id] = AgentLaunchApproval(plan.arguments)
    if plan.losesUserLimits { sessionsWithoutUserLimits.insert(session.id) }
    // Before anything that waits, the disk above all: the agent already runs, and its tools are
    // refused until its process is known (#847).
    if case .running(let processIdentifier) = await terminal.state() {
      processDidStart?(session.id, processIdentifier)
    }

    // The session becomes active before anything is armed on it: it is stored closed until a
    // process exists, so a launch that never reached one leaves a session the user can retry
    // rather than a lie about a running agent — and a watch armed first would have nothing to
    // close. A process that has already ended by now would run its watch during the observer's
    // own await, find the session still closed, and leave it listed as running for good.
    // `reopen` is legal only from `closed`, so its refusal is how the store says the session went
    // somewhere else while this launch was under way — or that the write itself failed. Only one
    // of those is harmless: the session is already active, because another path opened it first.
    // Every other refusal is let through at the cost of a live process attached to a session the
    // store still calls closed, which the exit's own `close` then fails to reconcile as well.
    if (try? await changeStatus(id: session.id, action: .reopen)) == nil {
      let current = (try? await repository.session(id: session.id)) ?? nil
      guard current?.status == .active else {
        await dispose(session.id)
        refused(
          session.id,
          current?.status == .archived ? DiagnosticToken("archived") : DiagnosticToken("store"))
        return .failed(
          reason: current?.status == .archived ? Self.archivedReason : Self.storeRefusedReason
        )
      }
    }
    // Starting a planned task, or restarting a finished one, is going back to work on it (#80).
    // A restoration after a relaunch is not: it brings back what was running, where it was. Nor
    // is a restart onto an updated CLI (#409): the agent was idle, and stays where it was.
    if !run.afterRelaunch, !keepsTaskStatus {
      _ = try? await changeTaskStatus.beginWork(id: session.id)
    }
    // The run is recorded before the exit is watched: a process that ends at once — a resume the
    // CLI refuses — has its exit seen during the awaits below, and a start written after that
    // would open a run nothing ever closes. The session read back from the store names the model
    // the switch or the restart settled on.
    let model = ((try? await repository.session(id: session.id)) ?? nil)?.agent?.modelID
    await usage?.started(
      session.id, providerID: plan.providerID.rawValue, modelID: model ?? session.agent?.modelID,
      context: run)
    watchForExit(id: session.id, terminal: terminal)
    signpostFirstOutput(of: terminal)
    await activity?.processStarted(session.id, decoder: reported.decoder)
    // Before anything else may be typed into it.
    if case .typedMessageOnceReady(let message) = plan.promptDelivery {
      startFirstMessage(message, for: session.id, once: terminal)
    } else {
      startFirstMessage(nil, for: session.id, once: terminal)
    }
    followOutput(of: session.id, terminal: terminal)
    await startObserver(
      for: session, plan: plan, hooksApproved: reported.hooksApproved, terminal: terminal)
    await forwardConversationAlreadyNamed(session.id)
    // Recorded once there is something to record, and from the terminal rather than from the
    // plan: the process group is the child's own pid, which only exists after the spawn. A
    // process that has already ended by now leaves no record, which is the truth — there is
    // nothing left to look for at the next launch.
    if case .running(let processIdentifier) = await terminal.state() {
      await recorder?.started(
        session.id, processGroup: processIdentifier, approval: AgentLaunchApproval(plan.arguments),
        losesUserLimits: plan.losesUserLimits)
    }
    startedAt[session.id] = launchedAt
    if case .typedOnceReady(let command) = plan.promptDelivery {
      let id = session.id
      let providerID = plan.providerID
      Task { [weak self] in
        await self?.type(command, into: id, once: terminal, isReadyFor: providerID)
      }
    }
    // Not waited for: a drawer left open comes back with its session, and its shells take their
    // own time to start.
    let startedID = session.id
    Task { [weak self] in await self?.sideTerminals?.sessionStarted(startedID) }
    diagnostics.record(
      .session, .info, "session.launched",
      [
        "session": diagnostics.pseudonym(session.id),
        "provider": .token(plan.providerID.diagnosticToken),
        "kind": .token(run.kind.diagnosticToken),
        "hosted": .flag(terminal is any HostedTerminal),
        "duration": .duration(ContinuousClock.now - launchedAt),
        "approval": .token(DiagnosticToken(AgentLaunchApproval(plan.arguments))),
        "hooks": .token(
          reported.decoder == nil ? "none" : reported.hooksApproved ? "approved" : "unconfirmed"),
      ])
    return .started
  }

  /// How long an agent's hooks are waited for before its initial command is given up.
  static let commandReadinessLimit = Duration.seconds(600)
  /// Once the agent is ready, before its command is typed: Claude Code connects its MCP servers
  /// after it started.
  package static let commandSettleDelay = Duration.milliseconds(1_500)

  /// Types a session's initial command once its agent is ready — its hooks have spoken — as the
  /// composer sends one (#219). Never before: until then the CLI may show a screen of its own — a
  /// folder to trust, an update offer — whose default the Return would choose. An agent whose
  /// hooks never speak, or a process replaced meanwhile, gets nothing; it is said in the
  /// diagnostics.
  private func type(
    _ command: String, into id: SessionID, once terminal: any TerminalSession,
    isReadyFor providerID: AgentProviderID
  ) async {
    let clock = ContinuousClock()
    let deadline = clock.now + Self.commandReadinessLimit
    var isReady = false
    while clock.now < deadline, !Task.isCancelled, pane(for: id)?.session === terminal {
      if case .structured = await activity?.state(for: id)?.source {
        isReady = true
        break
      }
      try? await Task.sleep(for: .milliseconds(200))
    }
    guard isReady else {
      diagnostics.record(
        .session, .notice, "session.initialCommandDropped",
        ["session": diagnostics.pseudonym(id), "provider": .token(providerID.diagnosticToken)])
      return
    }
    try? await Task.sleep(for: Self.commandSettleDelay)
    guard let pane = pane(for: id), let current = pane.session, current === terminal else {
      return
    }
    let format =
      (await agents.provider(id: providerID) as? any AgentConversationReporting)?.promptFormat
      ?? AgentPromptFormat()
    let keystrokes = PromptEncoding.keystrokes(
      for: PromptSubmission(text: command), format: format, whileWorking: false)
    for (index, keys) in keystrokes.writes.enumerated() {
      if index > 0 { try? await Task.sleep(for: keystrokes.delay(before: index)) }
      await pane.write(keys)
    }
    try? await Task.sleep(for: format.delayBeforeSubmit(attachmentCount: 0))
    await pane.write(keystrokes.submit)
    commandTyped?(id, command)
  }

  // MARK: - A first message to type (#505)

  /// Whether the message this session starts on is still to be typed: nothing else goes first.
  func awaitsFirstMessage(_ id: SessionID) -> Bool { firstMessages[id] != nil }

  private let firstMessageFiles: FirstMessageFiles

  /// What a launch, or the agent of the previous instance, still has to be typed. Kept on disk
  /// until it is, should the application quit and leave the agent waiting at a dialog of its start.
  private func startFirstMessage(
    _ message: String?, for id: SessionID, once terminal: any TerminalSession,
    isTyped: Bool = false
  ) {
    firstMessages.removeValue(forKey: id)?.task.cancel()
    guard let message else {
      firstMessageFiles.forget(id, in: firstMessageStore)
      return
    }
    firstMessageFiles.keep(message, for: id, typed: isTyped, in: firstMessageStore)
    firstMessages[id] = (
      terminal,
      Task { [weak self] in
        guard let self else { return }
        let isOver = await self.typeFirstMessage(
          message, into: id, once: terminal, isTyped: isTyped)
        guard isOver, self.firstMessages[id].map({ $0.terminal === terminal }) ?? true,
          self.pane(for: id)?.session === terminal
        else { return }
        self.firstMessages[id] = nil
        self.firstMessageFiles.forget(id, in: self.firstMessageStore)
      }
    )
  }

  /// Types the message a session starts on into its agent, once its prompt is there: one that could
  /// not be an argument of its program. Its screen says so, showing its prompt empty and no panel —
  /// twice in a row for an agent whose hooks have said nothing: Codex's are silent before a first
  /// message, and it may run without any. A dialog of the CLI's own — a folder to trust — and what
  /// the user types are left to them, and looked at again just before the first key.
  ///
  /// Whether it is over. A message still not typed after `commandReadinessLimit` is handed to
  /// `messageNotTyped`; one whose agent stopped or was replaced goes with it, the next start of the
  /// session carrying it again. `false` when the application lets go of the agent: the next
  /// instance takes it up.
  private func typeFirstMessage(
    _ message: String, into id: SessionID, once terminal: any TerminalSession, isTyped: Bool
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + Self.commandReadinessLimit
    if isTyped {
      return await followFirstMessage(
        message, into: id, once: terminal, wasShown: false, until: deadline)
    }
    var isCurrent: Bool {
      pane(for: id)?.session === terminal && pane(for: id)?.status == .running
    }
    var readings = 0
    while clock.now < deadline, !Task.isCancelled, isCurrent {
      var isStructured = false
      if case .structured = await activity?.state(for: id)?.source { isStructured = true }
      readings = await canTypeFirstMessage(into: id) ? readings + 1 : 0
      if readings >= (isStructured ? 1 : 2) {
        try? await Task.sleep(for: Self.commandSettleDelay)
        guard !Task.isCancelled else { return false }
        let release = await claimTyping?(id)
        // As a message, whatever it starts with: alone, a `!` would open the agent's shell.
        let text = message.hasPrefix("!") ? "\\" + message : message
        var outcome = TypingOutcome.notTyped
        var wasShown = false
        var format = AgentPromptFormat()
        if isCurrent, await canTypeFirstMessage(into: id) {
          // Said typed before it is: quit meanwhile, the next instance never types it twice. One
          // whose dialogs are not read could not be followed.
          format = await agentInput(of: id)?.format ?? format
          if format.readsDialogsOnScreen {
            firstMessageFiles.keep(message, for: id, typed: true, in: firstMessageStore)
          }
          let state = typingState
          outcome = await typeMessage(
            text, into: id,
            onShown: {
              wasShown = true
              self.firstMessageFiles.forget(id, in: self.firstMessageStore)
            }, state: { state?(id) ?? .atRest })
          if outcome == .notTyped, isCurrent {
            firstMessageFiles.keep(message, for: id, in: firstMessageStore)
          }
        }
        release?()
        switch outcome {
        case .queued: return true
        case .submitted:
          // Return went to a prompt that never showed it: a dialog may have taken it, and be gone.
          guard !wasShown, format.readsInputOnScreen, format.readsDialogsOnScreen,
            await !startsWorking(id)
          else { return true }
          return await followFirstMessage(
            message, into: id, once: terminal, wasShown: false, until: deadline)
        case .notTaken, .leftInInput:
          return await followFirstMessage(
            message, into: id, once: terminal, wasShown: wasShown, until: deadline)
        case .notTyped: readings = 0
        }
      }
      try? await Task.sleep(for: .milliseconds(500))
    }
    guard !Task.isCancelled else { return false }
    diagnostics.record(
      .session, .notice, "session.firstMessageNotTyped", ["session": diagnostics.pseudonym(id)])
    if isCurrent { messageNotTyped?(id, message) }
    return true
  }

  /// Gives Return again to a first message the agent did not take, or a dialog of its start kept
  /// from being sent, and hands it to `messageNotTyped` when it never reached the prompt. Until the
  /// prompt shows it, it stays on disk, said typed: the next instance follows it, and does not type
  /// it again. Whether it is over, as `typeFirstMessage` says.
  private func followFirstMessage(
    _ message: String, into id: SessionID, once terminal: any TerminalSession, wasShown: Bool,
    until deadline: ContinuousClock.Instant
  ) async -> Bool {
    let state = typingState
    let isCurrent = {
      self.pane(for: id)?.session === terminal && self.pane(for: id)?.status == .running
    }
    guard let format = await agentInput(of: id)?.format else {
      if !wasShown, isCurrent(), !Task.isCancelled {
        handBackFirstMessage(message, of: id)
      } else {
        noteFirstMessageLeft(id)
      }
      return !Task.isCancelled
    }
    guard format.readsDialogsOnScreen else {
      noteFirstMessageLeft(id)
      return true
    }
    let forget = {
      if isCurrent() { self.firstMessageFiles.forget(id, in: self.firstMessageStore) }
    }
    if wasShown { forget() }
    let end = await Self.followLeftFirstMessage(
      message, format: format, wasShown: wasShown,
      isOver: { ContinuousClock.now >= deadline }, isCurrent: isCurrent,
      readScreens: { await self.screens(of: id) }, onShown: forget,
      submit: {
        guard case .atRest = state?(id) ?? .atRest, !self.hasRecentKeyboardInput(id) else {
          return .notYet
        }
        let release = await self.claimTyping?(id)
        defer { release?() }
        return await self.submitLeftMessage(message, into: id) { state?(id) ?? .atRest }
      })
    switch end {
    case .sent: return true
    case .notTyped: handBackFirstMessage(message, of: id)
    case .left: noteFirstMessageLeft(id)
    case .cancelled: return false
    }
    return true
  }

  /// What became of a first message left in an agent's prompt, or typed into its dialog.
  package enum LeftFirstMessageEnd: Equatable, Sendable {
    /// By Return given again, or by the user, who may have taken it away instead.
    case sent
    /// Its prompt never showed it: the dialog took it.
    case notTyped
    /// Still in the prompt, or gone with its agent.
    case left
    case cancelled
  }

  /// Follows such a message until it is sent, or `isOver`. Once the prompt has shown it —
  /// `wasShown` when it already had —, one gone from there was sent, or taken away, by the user: it
  /// is never theirs to send again. One the prompt never showed went into the dialog, unless the
  /// conversation shows it. `submit` gives Return again, if it can be.
  package static func followLeftFirstMessage(
    _ message: String, format: AgentPromptFormat, wasShown: Bool,
    isOver: () -> Bool, every interval: Duration = .milliseconds(500),
    isCurrent: () -> Bool, readScreens: () async -> TerminalScreens?, onShown: () -> Void,
    submit: () async -> LeftMessageOutcome
  ) async -> LeftFirstMessageEnd {
    var wasShown = wasShown
    var wasGone = false
    while !isOver(), !Task.isCancelled, isCurrent() {
      let screens = await readScreens()
      // Nothing is waited for between this and the end returned.
      guard !Task.isCancelled, isCurrent() else { break }
      let place = screens.map { firstMessagePlace(message, on: $0, format: format) } ?? .unknown
      switch place {
      case .prompt, .unreadPrompt:
        if !wasShown { onShown() }
        wasShown = true
        wasGone = false
        // Return is not given into a prompt that cannot be read again after it.
        if place == .unreadPrompt { return .left }
        if await submit() == .sent { return .sent }
      case .conversation, .nowhere:
        // Seen twice: a prompt may be read as it is drawn again.
        if wasGone { return wasShown || place == .conversation ? .sent : .notTyped }
        wasGone = true
      case .unknown: wasGone = false
      }
      try? await Task.sleep(for: interval)
    }
    if Task.isCancelled { return .cancelled }
    return !wasShown && isCurrent() ? .notTyped : .left
  }

  /// Where a screen shows a message typed.
  private enum FirstMessagePlace {
    case prompt
    /// In a prompt only partly read: Codex's, or one showing a paste as a placeholder.
    case unreadPrompt
    /// Sent.
    case conversation
    case nowhere
    /// A dialog is open, or no prompt is drawn.
    case unknown
  }

  private static func firstMessagePlace(
    _ message: String, on screens: TerminalScreens, format: AgentPromptFormat
  ) -> FirstMessagePlace {
    let input = PromptInputRecognition.input(screen: screens.undimmed)
    if let input, PromptInputRecognition.holds(message, in: input) { return .prompt }
    if format.showsDialog(on: screens.shown) { return .unknown }
    if let input {
      if PromptInputRecognition.showsPastedText(input) { return .unreadPrompt }
    } else {
      guard
        PromptInputRecognition.unframedPromptHoldsText(undimmedScreen: screens.undimmed) != nil
      else { return .unknown }
      if PromptInputRecognition.unframedPromptShows(message, on: screens.undimmed) {
        return .unreadPrompt
      }
    }
    return PromptInputRecognition.conversationShows(message, on: screens.shown)
      ? .conversation : .nowhere
  }

  /// Gives a first message not typed to the user, as a draft.
  private func handBackFirstMessage(_ message: String, of id: SessionID) {
    diagnostics.record(
      .session, .notice, "session.firstMessageNotTyped", ["session": diagnostics.pseudonym(id)])
    messageNotTyped?(id, message)
  }

  /// Whether the agent is known at work within a few seconds: it took what it was just given.
  private func startsWorking(_ id: SessionID) async -> Bool {
    let limit = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < limit, !Task.isCancelled {
      if case .working = typingState?(id) ?? .atRest { return true }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  private func noteFirstMessageLeft(_ id: SessionID) {
    diagnostics.record(
      .session, .notice, "session.firstMessageLeftInInput",
      ["session": diagnostics.pseudonym(id)])
  }

  private func hasRecentKeyboardInput(_ id: SessionID) -> Bool {
    pane(for: id)?.lastKeyboardInputAt.map { ContinuousClock.now - $0 < .seconds(2) } ?? false
  }

  /// Whether a first message typed now would land in an empty prompt, and nowhere else.
  private func canTypeFirstMessage(into id: SessionID) async -> Bool {
    guard !hasRecentKeyboardInput(id) else { return false }
    guard case .atRest = typingState?(id) ?? .atRest else { return false }
    return await showsEmptyPrompt(of: id)
  }

  /// Whether `screen`, a session's, shows a dialog of its agent, as far as its dialogs are known.
  package func showsDialog(_ screen: String, of id: SessionID) async -> Bool {
    (await agentInput(of: id)?.format ?? AgentPromptFormat()).showsDialog(on: screen)
  }

  /// Whether a session's agent shows its prompt with nothing typed in it, and no panel over it.
  private func showsEmptyPrompt(of id: SessionID) async -> Bool {
    guard let screens = await screens(of: id), await !showsDialog(screens.shown, of: id)
    else { return false }
    if let input = PromptInputRecognition.input(screen: screens.undimmed) {
      return !PromptInputRecognition.holdsText(input)
    }
    return PromptInputRecognition.unframedPromptHoldsText(undimmedScreen: screens.undimmed)
      == false
  }

  /// Types a message into a session's agent as its composer would, and submits it (#352): a
  /// coordinator's message to a child, or Polyvibe's to a coordinator. The caller has checked
  /// the agent waits for no answer and shows no panel: keys typed into a dialog would answer it.
  /// `state` is asked again before each write and before Return: an agent gone to work meanwhile
  /// is given the message queued, as its composer queues one; one gone to wait for the user is
  /// typed no further, and never given Return. No more is one whose screen shows a dialog by then:
  /// no hook speaks of those of its start. `onShown` is called once its prompt shows the message.
  public func typeMessage(
    _ text: String, into id: SessionID, onShown: () -> Void = {},
    state: @MainActor () -> TypingState
  ) async -> TypingOutcome {
    guard let input = await agentInput(of: id) else { return .notTyped }
    let format = input.format
    let keystrokes = PromptEncoding.keystrokes(
      for: PromptSubmission(text: PromptEncoding.sanitized(text)), format: format,
      whileWorking: false)
    for (index, keys) in keystrokes.writes.enumerated() {
      if index > 0 { try? await Task.sleep(for: keystrokes.delay(before: index)) }
      if case .awaitingUser = state() { return index == 0 ? .notTyped : .leftInInput }
      guard await input.write(keys) else { return index == 0 ? .notTyped : .leftInInput }
    }
    try? await Task.sleep(for: format.delayBeforeSubmit(attachmentCount: 0))
    return await Self.submit(
      PromptEncoding.sanitized(text), keys: keystrokes.submit, format: format,
      promptReturn: promptReturn, readScreen: { [weak self] in await self?.screen(of: id) },
      write: input.write, onShown: onShown, state: state)
  }

  /// Presses Return on a message typed into an agent at rest, or its queue key into one at work.
  /// An agent whose prompt the screen shows is given Return once the text is in it, and again if
  /// the text is still there once it was written (#370): one written too soon was lost, and the
  /// message stayed unsent in its prompt (#435). Still there after that, it was not taken.
  /// Nothing is pressed over a dialog the screen shows in the prompt's place, for an agent whose
  /// dialogs can be read there.
  package static func submit(
    _ text: String, keys: [UInt8], format: AgentPromptFormat, promptReturn: PromptReturn,
    readScreen: @escaping () async -> String?, write: ([UInt8]) async -> Bool,
    onShown: () -> Void = {}, state: @MainActor () -> TypingState
  ) async -> TypingOutcome {
    let watched = format.readsInputOnScreen && !text.isEmpty
    if watched, await promptReturn.waitForInput(holding: text, readScreen) { onShown() }
    if format.readsDialogsOnScreen, let screen = await readScreen(),
      AgentPanelRecognition.dialogReplacesPrompt(holding: text, screen: screen)
    {
      // Where the prompt can be read, Return is given once the dialog is gone, if the text is there.
      return watched ? .notTaken : .leftInInput
    }
    switch state() {
    case .awaitingUser:
      return .leftInInput
    case .working:
      return await write(format.queueKey) ? .queued : .leftInInput
    case .atRest:
      guard await write(keys) else { return .leftInInput }
    }
    guard watched, let input = await promptReturn.inputStillHolding(text, readScreen) else {
      return .submitted
    }
    onShown()
    // Gone to work or to wait meanwhile, the agent took Return, or what came is not the prompt.
    guard case .atRest = state() else { return .submitted }
    await PromptReturn.submitAgain(input, submit: keys) { _ = await write($0) }
    return await promptReturn.inputStillHolding(text, readScreen) == nil ? .submitted : .notTaken
  }

  /// Presses Return on a message an agent at rest did not take (#435), if its prompt still shows
  /// that text and nothing else — never a draft of the user's, nor into a panel. The caller has
  /// checked the agent is at rest; `state` is asked again before each key.
  public func submitLeftMessage(
    _ text: String, into id: SessionID, state: @MainActor () -> TypingState
  ) async -> LeftMessageOutcome {
    let text = PromptEncoding.sanitized(text)
    guard let agentInput = await agentInput(of: id), let screen = await screen(of: id)
    else { return .notYet }
    if let outcome = Self.leftMessage(text, on: screen, format: agentInput.format) {
      return outcome
    }
    let outcome = await Self.submit(
      text, keys: agentInput.format.submitKey, format: agentInput.format,
      promptReturn: promptReturn, readScreen: { [weak self] in await self?.screen(of: id) },
      write: agentInput.write, state: state)
    return outcome == .submitted ? .sent : .notYet
  }

  /// What keeps Return from a message left in a prompt, nil when it can be given: the prompt shows
  /// it. The message may name the keys of a dialog itself, which are then no dialog's.
  package static func leftMessage(
    _ text: String, on screen: String, format: AgentPromptFormat
  ) -> LeftMessageOutcome? {
    guard let input = PromptInputRecognition.input(screen: screen) else { return .notYet }
    if PromptInputRecognition.holds(text, in: input) { return nil }
    return format.showsDialog(on: screen) ? .notYet : .gone
  }

  /// Whether a session's agent runs, and shows its prompt if its screen is read for one: an agent
  /// started again draws it only once it is ready.
  package func showsPrompt(of id: SessionID) async -> Bool {
    guard let agentInput = await agentInput(of: id) else { return false }
    guard agentInput.format.readsInputOnScreen else { return true }
    guard let screen = await screen(of: id) else { return false }
    return PromptInputRecognition.input(screen: screen) != nil
  }

  /// The prompt format of a session's running agent, and what writes into its terminal as long as
  /// it is the same process.
  private func agentInput(of id: SessionID) async
    -> (format: AgentPromptFormat, write: ([UInt8]) async -> Bool)?
  {
    guard let pane = pane(for: id), pane.status == .running, let terminal = pane.session,
      let providerID = ((try? await repository.session(id: id)) ?? nil)?.agent?.providerID
    else { return nil }
    let format =
      (await agents.provider(id: AgentProviderID(providerID)) as? any AgentConversationReporting)?
      .promptFormat ?? AgentPromptFormat()
    return (
      format,
      { bytes in
        guard pane.session === terminal else { return false }
        await pane.write(bytes)
        return true
      }
    )
  }

  /// How long Return waits for an agent's prompt to show a message, and to be taken.
  var promptReturn = PromptReturn()

  /// From the launch to the first byte the agent writes, for Instruments.
  private func signpostFirstOutput(of terminal: any TerminalSession) {
    let state = Signposts.begin("session.firstOutput")
    Task.detached {
      let attachment = await terminal.attach()
      if attachment.history.bytes.isEmpty {
        for await event in attachment.events {
          if case .output = event { break }
        }
      }
      Signposts.end("session.firstOutput", state)
    }
  }

  private func refused(_ id: SessionID, _ reason: DiagnosticToken) {
    diagnostics.record(
      .session, .notice, "session.launchRefused",
      ["session": diagnostics.pseudonym(id), "reason": .token(reason)])
  }

  /// The port #11 restores through. One road to a process, and this is the door on it.
  public func attemptRestart(_ restart: SessionRestart) async -> SessionRestartAttempt {
    switch await self.restart(restart, afterRelaunch: true) {
    case .started, .alreadyRunning:
      return .started
    case .failed(let reason):
      let failure = failure(for: restart.session.id)
      return SessionRestartAttempt(
        started: false,
        message: reason ?? failure?.message
          ?? String(localized: "This session could not be restarted.", bundle: .module),
        suggestion: reason == nil ? failure?.suggestion : nil
      )
    }
  }

  package static var archivedReason: String {
    String(localized: "This session is archived.", bundle: .module)
  }
  static var preparationFailedReason: String {
    String(localized: "The agent could not be prepared to start.", bundle: .module)
  }
  package static var storeRefusedReason: String {
    String(
      localized: "The session store would not put this session back to work.", bundle: .module)
  }

  /// Starts a closed session again, in the pane it already has.
  ///
  /// The pane is reused rather than rebuilt, so what the previous agent said stays on screen
  /// above what the next one will say — that is what "restarting keeps its context" looks like
  /// to the person watching. A dated separator is written between the two: without it, two runs
  /// of an agent share one buffer and yesterday's output reads as today's.
  /// A session that turns out to be running already answers `alreadyRunning`, not a failure: the
  /// agent the user asked for is up, and reporting that as an error put a banner over it.
  ///
  /// - Parameters:
  ///   - keepsTaskStatus: the session stays in its column (#409).
  ///   - update: the update of its CLI the agent is restarted onto (#409), named in the
  ///     separator when its conversation is resumed.
  @discardableResult
  public func restart(
    _ restart: SessionRestart, at date: Date = Date(), afterRelaunch: Bool = false,
    keepsTaskStatus: Bool = false, update: AgentUpdate? = nil
  ) async -> SessionStartOutcome {
    let notice: String
    if let update, case .native = restart.mode {
      notice = Self.updateSeparator(for: update, at: date)
    } else {
      notice = Self.separator(for: restart.mode, at: date)
    }
    return await start(
      session: restart.session,
      plan: restart.plan,
      notice: notice,
      run: UsageRunContext(kind: Self.usageKind(for: restart.mode), afterRelaunch: afterRelaunch),
      keepsTaskStatus: keepsTaskStatus
    )
  }

  /// Starts the agent a session was just switched to, in the pane it already has.
  ///
  /// `session` is the one read back after the switch was recorded, so that everything the start
  /// consults — the observer, the record — already names the new agent.
  @discardableResult
  public func launchSwitch(
    _ plan: AgentSwitchPlan,
    session: WorkSession,
    previous: String,
    at date: Date = Date()
  ) async -> SessionStartOutcome {
    await start(
      session: session,
      plan: plan.plan,
      notice: Self.switchSeparator(for: plan, previous: previous, at: date),
      run: UsageRunContext(kind: Self.usageKind(for: plan.mode), afterSwitch: true)
    )
  }

  /// What a restart is, for the usage figures.
  package static func usageKind(for mode: SessionRestartMode) -> UsageRunKind {
    switch mode {
    case .firstLaunch: return .start
    case .native: return .resume
    case .freshWithContext: return .restartWithSummary
    case .freshWithoutContext: return .restartFresh
    }
  }

  package static func usageKind(for mode: AgentSwitchMode) -> UsageRunKind {
    switch mode {
    case .firstLaunch: return .start
    case .resumeWithModel: return .resume
    case .handover, .conversationHistory: return .restartWithSummary
    case .freshWithoutContext: return .restartFresh
    }
  }

  /// The line written into the terminal above the agent a session was switched to.
  ///
  /// It names both agents: the output above it is the previous one's, and without the line the
  /// user would read it as the new agent's own.
  package static func switchSeparator(
    for plan: AgentSwitchPlan,
    previous: String,
    at date: Date
  ) -> String {
    let stamp = date.formatted(date: .abbreviated, time: .shortened)
    let what: String
    switch plan.mode {
    case .resumeWithModel:
      what = String(
        localized: "same conversation", bundle: .module,
        comment: "In the line a terminal shows above a switched agent: how it was started.")
    case .firstLaunch:
      what = String(
        localized: "first start", bundle: .module,
        comment: "In the line a terminal shows above an agent: how it was started.")
    case .conversationHistory:
      what = String(localized: "conversation history", bundle: .module)
    case .handover:
      what = String(
        localized: "given a summary", bundle: .module,
        comment: "In the line a terminal shows above a switched agent: how it was started.")
    case .freshWithoutContext:
      what = String(
        localized: "new process", bundle: .module,
        comment: "In the line a terminal shows above an agent: how it was started.")
    }
    let next = plan.target.modelID.map { "\(plan.targetName) (\($0))" } ?? plan.targetName
    let title =
      plan.session.agent?.providerID == plan.target.providerID
      ? String(
        localized: "Model changed", bundle: .module,
        comment: "The title of the line a terminal shows above an agent whose model was changed.")
      : String(
        localized: "Agent switched", bundle: .module,
        comment: "The title of the line a terminal shows above an agent that replaced another.")
    return "\r\n\u{1B}[2m── \(title) · \(stamp) · \(previous) → \(next) · \(what) ──\u{1B}[0m\r\n"
  }

  /// The line written into the terminal above a restarted process.
  ///
  /// Dim, on its own lines, and it says which of the three restarts this was: a user who reads
  /// "new process" knows the agent above has not been told any of it.
  package static func separator(for mode: SessionRestartMode, at date: Date) -> String {
    let stamp = date.formatted(date: .abbreviated, time: .shortened)
    let what: String
    switch mode {
    case .firstLaunch:
      what = String(
        localized: "first start", bundle: .module,
        comment: "In the line a terminal shows above an agent: how it was started.")
    case .native:
      what = String(
        localized: "resumed conversation", bundle: .module,
        comment: "In the line a terminal shows above a restarted agent: how it was started.")
    case .freshWithContext:
      what = String(
        localized: "new process, given a summary", bundle: .module,
        comment: "In the line a terminal shows above a restarted agent: how it was started.")
    case .freshWithoutContext:
      what = String(
        localized: "new process", bundle: .module,
        comment: "In the line a terminal shows above an agent: how it was started.")
    }
    // A key of its own: the noun here, where the menus have the verb.
    let title = String(
      localized: "separator.restart", defaultValue: "Restart", bundle: .module,
      comment: "The title of the line a terminal shows above a restarted agent: a noun.")
    return "\r\n\u{1B}[2m── \(title) · \(stamp) · \(what) ──\u{1B}[0m\r\n"
  }

  /// The line written into the terminal above an agent restarted onto its updated CLI (#409):
  /// the output above it is the previous build's.
  package static func updateSeparator(for update: AgentUpdate, at date: Date) -> String {
    let stamp = date.formatted(date: .abbreviated, time: .shortened)
    let title = String(
      localized: "separator.update", defaultValue: "Update", bundle: .module,
      comment:
        "The title of the line a terminal shows above an agent restarted onto its updated CLI: a noun."
    )
    let what = String(
      localized: "resumed conversation", bundle: .module,
      comment: "In the line a terminal shows above a restarted agent: how it was started.")
    let versions =
      switch (update.runningVersion, update.installedVersion) {
      case (let old?, let new?): " · \(old) → \(new)"
      case (nil, let new?): " · \(new)"
      default: ""
      }
    return "\r\n\u{1B}[2m── \(title) · \(stamp)\(versions) · \(what) ──\u{1B}[0m\r\n"
  }

  /// Takes back a session whose process the terminal host kept while the application was closed,
  /// or one that ended in the meantime, to show its last output.
  ///
  /// Nothing is launched and nothing is written to the store: a running session is still `active`
  /// there, and one that ended was closed by the detection that found it.
  ///
  /// The launch plan stayed with the instance that launched the agent, and with it what its
  /// observer was watching for. What that instance wrote down on letting go of the process — the
  /// identifier the agent had not yet written its conversation under — is taken up here (#141): a
  /// session started without a prompt and left running before anyone wrote to it only gets its
  /// conversation now, and without this its identifier would never be stored. A process that
  /// ended while the application was closed is looked at once, for a conversation written before
  /// it ended.
  @discardableResult
  public func adopt(_ session: WorkSession) async -> Bool {
    guard let terminal = await supervisor.session(for: session.id) else { return false }
    let pane = pane(for: session.id) ?? makePane(for: session.id, spec: nil)
    await pane.adopt(terminal)
    let state = await terminal.state()
    // First, as for a launch: the agent may be calling its tools already (#847).
    if case .running(let processIdentifier) = state {
      processDidStart?(session.id, processIdentifier)
    }
    diagnostics.record(
      .session, .info, "session.adopted",
      ["session": diagnostics.pseudonym(session.id), "state": .token(state.diagnosticToken)])
    let inherited = await recorder?.inheritedRecord(of: session.id)
    let awaited = inherited?.awaitedResumeIdentifier
    let observer = await adoptionObserver(
      for: session, awaiting: awaited, isRunning: !state.isFinished)
    guard case .running(let processIdentifier) = state else {
      await observer?.finished()
      return true
    }
    // Armed before the exit watch, which is what finishes it: a process that ends at once has its
    // conversation looked for one last time, as a launched one would.
    if let observer { observers[session.id] = observer }
    startedAt[session.id] = .now
    launchApprovals[session.id] = inherited?.approval
    if inherited?.losesUserLimits == true { sessionsWithoutUserLimits.insert(session.id) }
    watchForExit(id: session.id, terminal: terminal)
    // The hooks it was started with still write to its log: what it did meanwhile is read from
    // where the last launch stopped.
    var decoder: (any AgentSignalDecoding)?
    if let providerID = session.agent?.providerID,
      let reporting = await agents.provider(id: AgentProviderID(providerID))
        as? any AgentActivityReporting
    {
      decoder = reporting.activityDecoder(
        workingDirectoryPath: RestartSession.workingDirectoryPath(of: session), environment: [:])
    }
    await activity?.processAdopted(session.id, decoder: decoder)
    if let message = firstMessageStore?.message(for: session.id) {
      startFirstMessage(
        message, for: session.id, once: terminal,
        isTyped: firstMessageStore?.isTyped(for: session.id) == true)
    }
    await forwardConversationAlreadyNamed(session.id)
    followOutput(of: session.id, terminal: terminal)
    // Still waited for, until the observer says otherwise: quitting again before the agent has
    // written its conversation hands the same identifier to the next instance.
    await recorder?.started(
      session.id, processGroup: processIdentifier, awaitedResumeIdentifier: awaited,
      approval: inherited?.approval, losesUserLimits: inherited?.losesUserLimits ?? false)
    // The side terminals it kept running are taken back with it.
    await sideTerminals?.sessionAdopted(session.id)
    return true
  }

  /// The observer that takes up the watch of an adopted agent, already watching; `nil` when the
  /// previous instance was waiting for nothing and the process has ended.
  ///
  /// A running process gets one even with nothing to take up: Codex names its conversation only
  /// with the first message, through its hooks, and that may come long after the relaunch (#144).
  ///
  /// Asked of the session's agent: the process was launched for it, and a switch would have
  /// replaced the process. The observer's own guard still refuses to write on a session switched
  /// in the meantime (#15).
  private func adoptionObserver(
    for session: WorkSession,
    awaiting identifier: String?,
    isRunning: Bool
  ) async -> (any AgentLaunchObserver)? {
    guard identifier != nil || isRunning, let providerID = session.agent?.providerID,
      let observing = await agents.provider(id: AgentProviderID(providerID))
        as? any AgentLaunchObserverProviding
    else { return nil }
    let observer = observing.launchObserver(for: session.id, repository: observedRepository)
    if let identifier { await observer.adopted(awaitedResumeIdentifier: identifier) }
    return observer
  }

  /// How many sessions are running in the terminal host, and so could be left running on quit.
  public var hostedRunningCount: Int {
    panes.values.filter { pane in
      (pane.status == .running || pane.status == .starting) && pane.session is any HostedTerminal
    }.count
  }

  /// How many sessions run their agent inside the application — the host could not be used —
  /// and so will stop with it whatever the answer to the question asked on quit.
  public var inProcessRunningCount: Int {
    panes.keys.filter(willStopWithApplication).count
  }

  /// Whether this session's agent runs inside the application, and so cannot be left running.
  public func willStopWithApplication(_ id: SessionID) -> Bool {
    guard let pane = panes[id], let session = pane.session else { return false }
    return (pane.status == .running || pane.status == .starting)
      && !(session is any HostedTerminal)
  }

  // MARK: - SessionHandOff

  /// Lets go of a session without stopping it, when the terminal host runs it.
  ///
  /// Its exit watch is retired, so the store is not told of an exit nobody here will see, and its
  /// observer is finished. The record of its process group stays: it is what the next launch looks
  /// for if the host turns out to be gone. So does, beside it, the identifier the agent had not yet
  /// written its conversation under, for the next instance to keep watching for it (#141).
  public func handOff(_ id: SessionID) async -> Bool {
    guard let terminal = panes[id]?.session, terminal is any HostedTerminal,
      await !terminal.state().isFinished
    else { return false }
    exitTasks.removeValue(forKey: id)?.cancel()
    firstMessages.removeValue(forKey: id)?.task.cancel()
    _ = nextExitGeneration(for: id)
    if let observer = forgetRuntime(of: id) {
      // Asked once the watch is over: its last look may just have stored the identifier.
      await observer.finished()
      await recorder?.awaiting(id, resumeIdentifier: observer.awaitedResumeIdentifier())
    }
    // The next instance reads it there, to type it.
    await firstMessageFiles.settled(id)
    // The run goes on without the application: the next launch says how it ended.
    await usage?.detached(id)
    await sideTerminals?.handOff(id)
    diagnostics.record(.session, .info, "session.handedOff", ["session": diagnostics.pseudonym(id)])
    return true
  }

  private func makePane(for id: SessionID, plan: AgentLaunchPlan) -> TerminalPaneModel {
    makePane(for: id, spec: .agent(plan: plan))
  }

  private func makePane(for id: SessionID, spec: TerminalSpec?) -> TerminalPaneModel {
    let pane = TerminalPaneModel(
      terminalID: id.agentTerminal,
      supervisor: supervisor,
      spec: spec,
      viewportTimeout: viewportTimeout,
      refuseLink: refuseLink
    )
    if let activity {
      pane.onUserInput = { bytes in
        Task { await activity.userInput(id, bytes) }
      }
    }
    pane.onOpenLink = { [weak self] url, gesture in
      self?.openLink?(id, url, gesture)
    }
    pane.hasWebView = { [weak self] in self?.hasWebView?(id) ?? false }
    pane.onKeyboardInput = { [weak self] in self?.keyboardInput?(id) }
    panes[id] = pane
    return pane
  }

  /// Types an answer into the terminal of a session whose agent runs (#40). Straight to the
  /// terminal, not through its pane: the user did not type it, and the pane's keystrokes are
  /// read as the user's.
  public func writeAnswer(_ bytes: [UInt8], to id: SessionID) async -> Bool {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return false
    }
    await terminal.write(bytes)
    return true
  }

  /// When a session's terminal last wrote something, for an answer typed in several keystrokes to
  /// wait until the interface has redrawn between two (#40). Asked of the terminal, which notes it
  /// as the output arrives: nothing here watches the output for it (#248).
  /// When this run of the application started the session's process, or took it back (#411).
  public func launchDate(of id: SessionID) -> Date? {
    guard let started = startedAt[id] else { return nil }
    let elapsed = (ContinuousClock.now - started).components
    return Date().addingTimeInterval(
      -(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18))
  }

  public func lastOutput(of id: SessionID) async -> ContinuousClock.Instant? {
    await panes[id]?.session?.lastOutputAt()
  }

  /// What the terminal of a session whose agent runs shows now, as text (#273): its history
  /// replayed at the size the pane measured — or, never shown, a size larger than any the agent
  /// draws to, where its lines fall on the same rows. Off the main actor: a long history takes a
  /// moment to replay.
  public func screen(of id: SessionID) async -> String? {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return nil
    }
    let history = await terminal.history()
    let waiting = await Self.waitsOnFrame(of: terminal)
    let size = readingSize(of: id, in: pane, history)
    let screen = screenReading.screen
    return await Task.detached(priority: .userInitiated) {
      screen(history.bytes, size, waiting)
    }.value
  }

  /// Has the agent of a session draw its whole screen again when the history `screen(of:)`
  /// replays was trimmed: what it drew once and left alone — a dialog under a spinner, ten hours
  /// on — is no longer in it (#563). `false` when nothing was asked: the history is whole, or no
  /// agent runs.
  public func redrawScreenIfTrimmed(of id: SessionID) async -> Bool {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return false
    }
    let history = await terminal.history()
    guard history.startOffset > 0 || history.droppedByteCount > 0 else { return false }
    await terminal.redraw()
    return true
  }

  /// The screen as `screen(of:)` reads it, and the same without its dim text: what an agent
  /// shows greyed in its prompt is not text typed into it (#464).
  public func screens(of id: SessionID) async -> TerminalScreens? {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return nil
    }
    let history = await terminal.history()
    let waiting = await Self.waitsOnFrame(of: terminal)
    let size = readingSize(of: id, in: pane, history)
    let screens = screenReading.screens
    return await Task.detached(priority: .userInitiated) {
      screens(history.bytes, size, waiting)
    }.value
  }

  /// The size the screen of a session is read at: its pane's, or the taller one its terminal is
  /// held at.
  private func readingSize(
    of id: SessionID, in pane: TerminalPaneModel, _ history: TerminalHistorySnapshot
  ) -> TerminalSize {
    let size = pane.viewportSize ?? Self.unseenSize(of: history)
    guard let held = enlargedTerminals[id] else { return size }
    return TerminalSize(columns: size.columns, rows: max(size.rows, held.rows))
  }

  /// Gives a session's terminal `rows` rows, its width unchanged, until `restoreTerminal(of:)`: a
  /// dialog too tall for it is then drawn whole, for its answer to be typed (#915). `false`, and
  /// nothing to restore, when it is as tall already, or when no agent runs. Two answers may hold it
  /// at once — the next request's, sent before the first is over —: the last one gives it back.
  package func enlargeTerminal(of id: SessionID, toRows rows: Int) async -> Bool {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return false
    }
    let noted = await terminal.history().sizes.last?.size
    guard panes[id] === pane, pane.session === terminal else { return false }
    let size: TerminalSize
    if var held = enlargedTerminals[id] {
      held.answers += 1
      held.rows = max(held.rows, rows)
      enlargedTerminals[id] = held
      size = held.previous
    } else {
      guard let current = pane.processSize ?? noted, current.rows < rows else { return false }
      enlargedTerminals[id] = EnlargedTerminal(rows: rows, previous: current)
      size = current
    }
    pane.heldRows = enlargedTerminals[id]?.rows
    await terminal.resize(to: pane.sizeToGive(for: pane.processSize ?? size))
    return true
  }

  /// Gives a terminal made taller its size back: its view's, when one measured it meanwhile.
  package func restoreTerminal(of id: SessionID) async {
    guard var held = enlargedTerminals[id] else { return }
    held.answers -= 1
    guard held.answers == 0 else {
      enlargedTerminals[id] = held
      return
    }
    enlargedTerminals[id] = nil
    guard let pane = panes[id] else { return }
    pane.heldRows = nil
    await pane.session?.resize(to: pane.processSize ?? held.previous)
  }

  private struct EnlargedTerminal {
    var rows: Int
    let previous: TerminalSize
    var answers = 1
  }

  /// The size to read the screen of an agent no view has shown yet at: room for a whole dialog,
  /// whose lines a program ends itself. Not under Windows, where the pseudoconsole draws the screen
  /// again its own way and goes to the next line by filling the last column: at any width but its
  /// own, two lines run into one, and no dialog is known for what it is (#886).
  package static func unseenSize(
    of history: TerminalHistorySnapshot, isPseudoconsole: Bool = drawsThroughPseudoconsole
  ) -> TerminalSize {
    let roomy = TerminalSize(columns: 300, rows: 120)
    return isPseudoconsole ? history.sizes.last?.size ?? roomy : roomy
  }

  #if os(Windows)
    package static let drawsThroughPseudoconsole = true
  #else
    package static let drawsThroughPseudoconsole = false
  #endif

  /// Whether a frame the terminal has begun is still waited on, as a view waits on it (#580): the
  /// program began one within `SynchronizedUpdate.wait`. Asked once the history is read: a begin
  /// that came after it holds the screen back a second at most, where asked before, it could let
  /// a frame half drawn through.
  private static func waitsOnFrame(of terminal: any TerminalSession) async -> Bool {
    guard let began = await terminal.synchronizedUpdateBeganAt() else { return false }
    return ContinuousClock.now - began < SynchronizedUpdate.wait
  }

  /// A follower for `screen(of:following:)`, by the platform's terminal emulator (#492).
  package func makeScreenFollower() -> any TerminalScreenFollowing {
    screenReading.follower()
  }

  /// The last lines that say something, at most `count`, out of what a program wrote (#492).
  package func lastLines(of bytes: [UInt8], count: Int) -> [String] {
    screenReading.lastLines(bytes, count)
  }

  /// The screen, as `screen(of:)` reads it, by a follower that replays only what is new: for a
  /// screen read again and again (#411).
  public func screen(of id: SessionID, following follower: any TerminalScreenFollowing) async
    -> String?
  {
    guard let pane = panes[id], pane.status == .running, let terminal = pane.session else {
      return nil
    }
    let history = await terminal.history()
    let waiting = await Self.waitsOnFrame(of: terminal)
    let size = readingSize(of: id, in: pane, history)
    return await follower.screen(of: history, size: size, waitingOnFrame: waiting)
  }

  public func failure(for id: SessionID) -> TerminalPaneModel.Failure? {
    panes[id]?.failure
  }

  public func stopAll(gracePeriod: Duration = .seconds(3)) async {
    // Asked for by the user — Quit and stop the agents, a relaunch to update: no session reads
    // as stopped on an error while the agents end (#235).
    for pane in panes.values { pane.markStoppingOnPurpose() }
    // Retired as well as cancelled, exactly as `detach` does: a watch already on its way to the
    // main actor would otherwise still write to the store and ask for a reload, during teardown.
    for (id, task) in exitTasks {
      _ = nextExitGeneration(for: id)
      task.cancel()
    }
    exitTasks.removeAll()
    let observers = trackedSessionIDs.compactMap { forgetRuntime(of: $0) }
    for observer in observers {
      await observer.finished()
    }
    await supervisor.stopAll(gracePeriod: gracePeriod)
  }

  /// Lets go of what the launcher holds for a session's process — its readers, its observer, when
  /// it started — on every path its run ends by: a dictionary left out of one of them would grow
  /// with each session run (#255). The observer is handed back, to be finished.
  ///
  /// `exitGenerations` is kept on purpose: counted from 1 again, a watch retired earlier and still
  /// waiting for the main actor could take itself for the current one.
  private func forgetRuntime(of id: SessionID) -> (any AgentLaunchObserver)? {
    outputTasks.removeValue(forKey: id)?.cancel()
    activityTasks.removeValue(forKey: id)?.cancel()
    startedAt[id] = nil
    launchApprovals[id] = nil
    sessionsWithoutUserLimits.remove(id)
    return observers.removeValue(forKey: id)
  }

  /// Every session the launcher still holds process state for.
  package var trackedSessionIDs: Set<SessionID> {
    Set(outputTasks.keys).union(activityTasks.keys).union(observers.keys).union(startedAt.keys)
      .union(exitTasks.keys)
  }

  // MARK: - SessionRuntime

  /// Lets go of everything this session was attached to: its exit watch, its output reader, its
  /// agent observer and its process. The pane stays, so a closed session is still readable.
  ///
  /// The outcome is read back from the terminal rather than assumed. A process group the kernel
  /// would not let go of leaves the session in `processOutcomeUnknown`, and saying "stopped"
  /// there would be exactly the lie the archive is not allowed to tell.
  public func detach(_ id: SessionID) async -> SessionDetachOutcome {
    // The session's side terminals are written down and stopped alongside its agent, not after
    // it: both wait out a grace period, and a quit has a deadline.
    let sideStop: Task<Void, Never>? =
      preservingSideTerminals.contains(id)
      ? nil : Task { [weak self] in await self?.sideTerminals?.shutDown(id) }
    let outcome = await detachAgent(id)
    await sideStop?.value
    return outcome
  }

  /// Leaves the side terminals of this session running through its next stop: an agent switch.
  public func preserveSideTerminals(of id: SessionID) {
    preservingSideTerminals.insert(id)
  }

  public func stopPreservingSideTerminals(of id: SessionID) {
    preservingSideTerminals.remove(id)
  }

  private func detachAgent(_ id: SessionID) async -> SessionDetachOutcome {
    exitTasks.removeValue(forKey: id)?.cancel()
    // Retires the watch as well as cancelling it: one already on its way to the main actor is
    // past the point where cancellation can stop it.
    _ = nextExitGeneration(for: id)
    if let observer = forgetRuntime(of: id) {
      await observer.finished()
    }
    await activity?.processEnded(id)

    let pane = panes[id]
    var terminal = pane?.session
    if terminal == nil {
      terminal = await supervisor.session(for: id)
    }

    var wasRunning = false
    var wasAlreadyUnreachable = false
    if let terminal {
      let state = await terminal.state()
      wasRunning = !state.isFinished
      if case .failed(.processOutcomeUnknown) = state { wasAlreadyUnreachable = true }
    }

    if let pane {
      await pane.stop()
    } else {
      await supervisor.stop(id: id, gracePeriod: .seconds(3))
    }
    // The record is dropped only once the process really is stopped. Dropped beforehand, a
    // `SIGKILL` landing inside the grace period would leave a live process group whose
    // identifiers have just been erased: nothing to look for at the next launch, and nothing to
    // tell the user about.
    await recorder?.stopped(id)
    await usage?.ended(id, exit: .stopped)

    // Asked before "was it running": a terminal whose group could not be reaped is already
    // finished, so answering `wasNotRunning` first would drop the warning on exactly the session
    // that still has a process behind it.
    //
    // Only when this call is the one that left it there. A terminal parked in that state by an
    // earlier close has already had its warning; repeating it on the archive would claim a stop
    // that was never attempted, against a process that may have been gone for hours.
    if let terminal, !wasAlreadyUnreachable,
      case .failed(.processOutcomeUnknown(let processIdentifier)) = await terminal.state()
    {
      // Nothing else says it once the application is started again (#826).
      await launchFiles?.hold(for: id, by: processIdentifier)
      return .unreachable(processIdentifier: processIdentifier)
    }

    guard wasRunning else { return .wasNotRunning }
    return .stopped
  }

  /// Releases the pane itself, and with it the terminal's replay buffer. Only archiving does it.
  public func dispose(_ id: SessionID) async {
    _ = await detach(id)
    let terminal = panes.removeValue(forKey: id)?.session
    await removeLaunchFiles(of: id, lastTerminal: terminal)
  }

  // MARK: - The launches' files (#826)

  /// Takes away the files of every session that is archived, or no longer in the store: what a
  /// crash, or a version before #826, left. Once the agents left running are adopted. Nothing goes
  /// when the store cannot be read or holds nothing, nor when another copy of the application, or a
  /// terminal host that did not answer, may run these agents.
  public func sweepLaunchFiles() async {
    guard let launchFiles, let stored = try? await repository.sessions(), !stored.isEmpty
    else { return }
    for id in launchFiles.sessions() {
      // An agent the last run left may still be there, though nobody holds it any more.
      guard await recorder?.inheritedRecord(of: id) == nil else { continue }
      await removeLaunchFiles(of: id, lastTerminal: nil)
    }
  }

  /// Takes away the files of a session's launches, once no agent can read them: the session is
  /// archived, or gone from the store, and its process known to have ended. A closed session keeps
  /// its own, being one to resume. An archived one brought back has them written again as it starts.
  private func removeLaunchFiles(of id: SessionID, lastTerminal: (any TerminalSession)?) async {
    // Another copy, or a host that did not answer, may run agents this one cannot see.
    guard let launchFiles, await recorder?.isReadOnly() != true, !launchFiles.isHeld(id) else {
      return
    }
    // The agent the last run left, after a crash, when it may still be there.
    if let record = await recorder?.inheritedRecord(of: id), let group = record.processGroup {
      switch SystemProcessLivenessProbe().identify(
        processGroup: group, startedAt: record.processStartedAt)
      {
      case .matches, .unknown: return
      case .differs, .gone: break
      }
    }
    do {
      if let session = try await repository.session(id: id), session.status != .archived { return }
    } catch {
      return
    }
    for terminal in [lastTerminal, await supervisor.session(for: id)].compactMap({ $0 }) {
      switch await terminal.state() {
      case .failed(.processOutcomeUnknown(let processIdentifier)):
        await launchFiles.hold(for: id, by: processIdentifier)
        return
      case .starting, .running: return
      case .exited, .terminated, .failed: break
      }
    }
    // Brought back and started meanwhile. Nothing is waited for from here to the deletion.
    // `isRunning` counts a launch under way, whose files may be written before its pane says so.
    guard !isRunning(id) else { return }
    launchFiles.remove(for: id)
  }

  /// A process that ends on its own closes its session, exactly as the command would.
  ///
  /// Without this, an agent that exits leaves a session stored `active` with nothing behind it:
  /// the sidebar would keep calling it running, and #11 would try to resume a session that has
  /// already had its say.
  private func watchForExit(id: SessionID, terminal: any TerminalSession) {
    exitTasks[id]?.cancel()
    let generation = nextExitGeneration(for: id)
    exitTasks[id] = Task { [weak self] in
      // State changes only: the watch is not woken by the output (#248).
      let attachment = await terminal.attach(.state)
      var finalState = attachment.state
      if !finalState.isFinished {
        for await event in attachment.events {
          guard case .stateChanged(let state) = event, state.isFinished else { continue }
          finalState = state
          break
        }
      }
      // The stream can end without ever announcing the finish — a terminal released under it.
      // Asking the session itself is the last word, and it is asked once, here.
      if !finalState.isFinished {
        finalState = await terminal.state()
      }
      guard !Task.isCancelled else { return }
      await self?.processDidFinish(id, generation: generation, state: finalState)
    }
  }

  private func nextExitGeneration(for id: SessionID) -> Int {
    let generation = (exitGenerations[id] ?? 0) + 1
    exitGenerations[id] = generation
    return generation
  }

  private func processDidFinish(
    _ id: SessionID,
    generation: Int,
    state: TerminalProcessState
  ) async {
    // The watch that reaches this point may have been superseded while it waited for the main
    // actor — by a detach, or by a relaunch that installed its own. Only the current one speaks.
    guard exitGenerations[id] == generation else { return }
    var fields: [(name: StaticString, value: DiagnosticValue)] = [
      ("session", diagnostics.pseudonym(id)), ("state", .token(state.diagnosticToken)),
    ]
    fields += state.diagnosticFields
    if let started = startedAt.removeValue(forKey: id) {
      fields.append(("duration", .duration(ContinuousClock.now - started)))
    }
    diagnostics.log.record(DiagnosticEvent(.session, .info, "session.exited", fields: fields))
    await recorder?.stopped(id)
    await usage?.ended(id, exit: .exited)
    // Asked again after every suspension: a switch can stop, record and relaunch the session
    // while this watch waits, and what follows would then finish the *new* agent's observer,
    // close the session under it and report its exit.
    guard exitGenerations[id] == generation else { return }
    exitTasks[id] = nil
    if let observer = forgetRuntime(of: id) {
      await observer.finished()
    }
    await activity?.processEnded(id)
    guard exitGenerations[id] == generation else { return }
    // The agent ended on its own, which closes the session: its side terminals close with it.
    await sideTerminals?.shutDown(id)
    guard exitGenerations[id] == generation else { return }
    // A session that was never marked active — a launch that failed — has nothing to close, and
    // `close` says so by refusing the transition rather than by inventing a second rule here.
    _ = try? await changeStatus(id: id, action: .close)
    guard exitGenerations[id] == generation else { return }
    sessionDidClose?(id, state)
  }

  /// Tells the tracker the terminal wrote something, at most every quarter of a second: the
  /// fallback it feeds counts silences in seconds, and a flood of output must not become a flood
  /// of messages.
  ///
  /// The terminal spaces the pulses out itself, and the loop runs off the main actor: the tracker
  /// is an actor of its own, and nothing here needs the main one (#248).
  private func followOutput(of id: SessionID, terminal: any TerminalSession) {
    guard let activity else { return }
    activityTasks[id]?.cancel()
    activityTasks[id] = Task.detached {
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          let attachment = await terminal.attach(.pulses(every: Self.activityPulseInterval))
          for await event in attachment.events {
            guard case .outputPulse = event else { continue }
            await activity.output(id)
          }
        }
        // What the agent announces on its terminal, which no hook reports (#273): its bytes are
        // read only for an agent that says something that way — Codex.
        guard await activity.readsTerminalNotifications(id) else { return }
        group.addTask {
          let attachment = await terminal.attach()
          var notifications = TerminalNotificationScanner()
          for await event in attachment.events {
            guard case .output(let bytes) = event else { continue }
            for message in notifications.scan(bytes) {
              await activity.terminalNotification(id, message)
            }
          }
        }
      }
    }
  }

  nonisolated static let activityPulseInterval = Duration.milliseconds(250)

  private func startObserver(
    for session: WorkSession,
    plan: AgentLaunchPlan,
    hooksApproved: Bool,
    terminal: any TerminalSession
  ) async {
    // The plan names the agent that is actually starting. The stored agent said the same until
    // agents could be switched; now the plan is the one fact that cannot lag behind.
    guard let provider = await agents.provider(id: plan.providerID),
      let observing = provider as? any AgentLaunchObserverProviding
    else {
      return
    }

    let observer = observing.launchObserver(for: session.id, repository: observedRepository)
    observers[session.id] = observer
    await observer.launched(plan: plan, hooksApproved: hooksApproved)

    outputTasks[session.id]?.cancel()
    outputTasks[session.id] = Task.detached {
      await Self.feed(observer, from: terminal)
      await observer.finished()
    }
  }

  /// Hands an observer the terminal's output for as long as it reads it, off the main actor, then
  /// waits for the process to end (#248). An observer that reads nothing — Claude Code's — is never
  /// handed a byte, and one that found what it looked for stops being handed any.
  package nonisolated static func feed(
    _ observer: any AgentLaunchObserver, from terminal: any TerminalSession
  ) async {
    if observer.readsOutput {
      // The stream is let go of as soon as the observer has enough: the terminal then stops
      // handing this subscriber its output.
      guard await read(terminal, into: observer) == .enough else { return }
    }
    await waitForEnd(of: terminal)
  }

  /// Hands `observer` the output until it has enough or the process ends.
  nonisolated private static func read(
    _ terminal: any TerminalSession, into observer: any AgentLaunchObserver
  ) async -> AgentOutputDemand {
    let attachment = await terminal.attach()
    // One decoder for the whole stream: a read can end in the middle of a character, and the
    // identifiers the observer looks for would be broken by a replacement character.
    var decoder = UTF8StreamDecoder()
    // What the agent printed before this task attached comes first: on a slow machine the agent
    // printed its identifier before the observer looked, and the line was never read.
    let history = decoder.decode(attachment.history.bytes)
    if !history.isEmpty, await observer.observe(output: history) == .enough { return .enough }
    for await event in attachment.events {
      guard case .output(let bytes) = event else { continue }
      let text = decoder.decode(bytes)
      guard !text.isEmpty else { continue }
      if await observer.observe(output: text) == .enough { return .enough }
    }
    let tail = decoder.flush()
    if !tail.isEmpty {
      _ = await observer.observe(output: tail)
    }
    return .more
  }

  /// Returns once the process has ended, woken by nothing but its state.
  nonisolated private static func waitForEnd(of terminal: any TerminalSession) async {
    let attachment = await terminal.attach(.state)
    guard !attachment.state.isFinished else { return }
    for await _ in attachment.events {}
  }
}

/// Where an agent stands while the application types a message into it (#352).
public enum TypingState: Sendable {
  case atRest
  case working
  case awaitingUser
}

/// What became of a message the application typed into an agent (#352).
public enum TypingOutcome: Equatable, Sendable {
  /// Nothing was typed: it can be typed again later.
  case notTyped
  case submitted
  /// The agent went to work while it was typed: given as its composer queues one.
  case queued
  /// The agent went to wait for the user while it was typed: what was typed stays in its input,
  /// unsent, for the user to see. Typing it again would put it there twice.
  case leftInInput
  /// Typed into an agent at rest, given Return twice, and still in its prompt (#435), or not
  /// given it, a dialog open: Return is written again once the agent is at rest, before anything
  /// else is typed, if its prompt shows the message then.
  case notTaken

  /// Whether the message reached the agent, or at least its input, and is not to be typed again.
  public var isDelivered: Bool { self != .notTyped }
}

/// What became of a message left in an agent's prompt, given Return again (#435).
public enum LeftMessageOutcome: Equatable, Sendable {
  case sent
  /// The prompt does not show it: sent or taken away by the user, or typed into a dialog.
  case gone
  /// Not now: the prompt cannot be read, a panel is open, or Return was not taken.
  case notYet
}
