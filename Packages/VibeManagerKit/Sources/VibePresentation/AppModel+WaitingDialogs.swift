import Foundation
import VibeApplication
import VibeDomain

/// What was last read of a session's screen, looking for a dialog.
struct WaitingDialogRead {
  let follower: any TerminalScreenFollowing
  /// The terminal it is read from: another once the agent is started again.
  let terminal: any TerminalSession
  /// When the terminal had last written as it was read.
  var output: ContinuousClock.Instant?
  /// How many readings in a row showed a dialog.
  var sightings = 0
  /// First seen while the user looked at the agent's terminal: they may have opened it.
  var isSeenInTerminal = false
  /// Where the diagnostics last said the dialog is: once in each place, not at every reading.
  var recordedPlace: WaitingDialogPlace?
  /// Read as an agent starting, or under a panel the application opened: what was seen then says
  /// nothing of what comes after.
  var situation = WaitingDialogSituation.atWork
}

/// What a session was at when its dialog was last named: read again once either changes.
struct NamedDialogReading {
  let follower: any TerminalScreenFollowing
  let terminal: any TerminalSession
  var output: ContinuousClock.Instant?
  var requests: [AgentRequestID]?
  var isInDoubt = false
}

enum WaitingDialogSituation {
  case atWork
  case starting
  case ownPanel
}

/// Where a dialog nothing reports is left to the user, by name only, for the diagnostics (#915).
enum WaitingDialogPlace: String, DiagnosticTokenConvertible {
  /// Said to wait: a card that leads to the terminal.
  case card
  /// The user has it before them in the terminal: no card.
  case terminal
  /// Asked as the agent starts: the card of its start, sooner than its hooks' silence brings it.
  case startup
  /// Drawn while the application holds a panel of its own open, and a request is hidden: no card.
  case panel
}

/// The question of a start that was said, kept once its request is gone: an agent slow to draw what
/// follows still shows it, and it is not to be asked again (#915).
struct AnsweredStartupDialog {
  /// How long the same words may stay on screen, then, before they are a question again.
  static let limit: Duration = .seconds(10)

  let terminal: any TerminalSession
  /// When the terminal had last written as it was read.
  var output: ContinuousClock.Instant?
  private let words: String
  private var goneAt: ContinuousClock.Instant?

  init(screen: String, terminal: any TerminalSession) {
    self.terminal = terminal
    words = Self.words(of: screen)
  }

  /// Whether `screen` still shows that very question, its request there (`isAsked`) or just gone.
  /// The option pointed at may have moved: an arrow, then Return. Other words are another question,
  /// whatever is asked meanwhile.
  mutating func holdsBack(_ screen: String, isAsked: Bool, at now: ContinuousClock.Instant) -> Bool
  {
    guard Self.words(of: screen) == words else { return false }
    // Nothing was answered yet.
    if isAsked { return true }
    let gone = goneAt ?? now
    goneAt = gone
    return now - gone < Self.limit
  }

  private static func words(of screen: String) -> String {
    // Neither the blanks nor the rules, which follow the terminal's width.
    screen.filter {
      !$0.isWhitespace && !"─━".contains($0) && !AgentDialogScreen.defaultPointers.contains($0)
    }
  }
}

/// The safety net of the requests (#886): a dialog the agent's hooks did not report, or one of a
/// kind nobody knows, never holds an agent without a word. Its screen is read, the session shown to
/// wait, and the user sent to its terminal. Nothing is typed, nothing is answered.
extension AppModel {
  /// The agents whose dialogs `AgentPanelRecognition` was written for, and the one of the proofs.
  /// Not Antigravity: its screens are not read there, and one wrongly said to wait would close the
  /// composer.
  private static let watchedAgents: Set<String> = ["claude-code", "codex", "mock"]
  static let waitingDialogInterval: Duration = .seconds(1)
  /// How many readings in a row must show the dialog: a request reported meanwhile, which says
  /// more and may be answered from here, comes first.
  static let waitingDialogSightings = 3

  /// Reads the screens of the agents at work until `stopWatchingDialogs`.
  package func watchDialogs() {
    guard waitingDialogWatch == nil else { return }
    waitingDialogWatch = Task { [weak self] in
      while !Task.isCancelled {
        await self?.readWaitingDialogs()
        do { try await Task.sleep(for: Self.waitingDialogInterval) } catch { return }
        guard self != nil else { return }
      }
    }
  }

  package func stopWatchingDialogs() {
    waitingDialogWatch?.cancel()
    waitingDialogWatch = nil
    waitingDialogReads = [:]
    answeredStartupDialogs = [:]
    namedDialogReadings = [:]
  }

  private func readWaitingDialogs() async {
    guard let launcher, restoration == nil else { return }
    let watched = sessions.filter {
      Self.watchedAgents.contains($0.agent?.transcriptProviderID ?? "") && launcher.isRunning($0.id)
    }.map(\.id)
    let gone = Set(waitingDialogs.keys).union(waitingDialogReads.keys).subtracting(watched)
    for id in gone { forgetWaitingDialog(of: id) }
    answeredStartupDialogs = answeredStartupDialogs.filter { watched.contains($0.key) }
    namedDialogReadings = namedDialogReadings.filter { watched.contains($0.key) }
    for id in watched {
      guard !Task.isCancelled else { return }
      await nameDialog(of: id)
      // A request is known; or the application opened the panel itself and shows it: read then
      // only for the diagnostics, when a request the agent reported is hidden meanwhile.
      let isOwnPanel = handlesPanel(of: id)
      guard let terminal = pane(for: id)?.session,
        reportedActivity(for: id)?.requests.isEmpty ?? true, !isOwnPanel || hidesRequest(of: id)
      else {
        forgetWaitingDialog(of: id)
        await rememberStartupDialog(of: id)
        continue
      }
      if let read = waitingDialogReads[id], read.terminal !== terminal {
        forgetWaitingDialog(of: id)
      }
      var read =
        waitingDialogReads[id]
        ?? WaitingDialogRead(follower: launcher.makeScreenFollower(), terminal: terminal)
      let situation: WaitingDialogSituation =
        isOwnPanel ? .ownPanel : isStarting(id) ? .starting : .atWork
      if read.situation != situation {
        read.situation = situation
        read.sightings = 0
        read.recordedPlace = nil
        // Read again even at rest: what it shows is judged otherwise.
        read.output = nil
        setWaitingDialog(nil, of: id)
      }
      // A terminal at rest was read already, unless a dialog seen is still to be said.
      let output = await launcher.lastOutput(of: id)
      let isSettled = read.sightings == 0 || waitingDialogs[id] != nil
      if let output, output == read.output, isSettled { continue }
      guard let screen = await launcher.screen(of: id, following: read.follower) else { continue }
      read.output = output
      let showsDialog: Bool
      if situation == .starting {
        showsDialog = await activityTracker?.showsStartupDialog(screen, in: id) ?? false
      } else {
        showsDialog = AgentPanelRecognition.waitsForUser(screen: screen)
      }
      if showsDialog, isAnsweredStartup(screen, on: terminal, of: id) {
        read.sightings = 0
        // Read again though the terminal writes nothing: it may stay there for good.
        read.output = nil
      } else if showsDialog {
        if read.sightings == 0 { read.isSeenInTerminal = isTerminalInFront(of: id) }
        read.sightings += 1
      } else {
        read.sightings = 0
        read.recordedPlace = nil
        // Gone for good, not a screen blank for a moment: asked again, it is a question again.
        if !AgentPanelRecognition.waitsForUser(screen: screen),
          !screen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          answeredStartupDialogs[id] = nil
        }
      }
      // Started again while its screen was read: the next reading begins with the new terminal.
      guard pane(for: id)?.session === terminal else { continue }
      waitingDialogReads[id] = read
      guard reportedActivity(for: id)?.requests.isEmpty ?? true else { continue }
      guard situation == .atWork else {
        if read.sightings >= Self.waitingDialogSightings {
          await dialogStands(on: screen, of: terminal, in: situation, of: id)
        }
        continue
      }
      if read.sightings >= Self.waitingDialogSightings {
        // One already said stays so when the user goes to answer it in the terminal.
        let isLeftToTerminal = waitingDialogs[id] == nil && isTheirs(read, in: id)
        recordWaitingDialog(at: isLeftToTerminal ? .terminal : .card, of: id)
      }
      if read.sightings == 0 {
        setWaitingDialog(nil, of: id)
      } else if read.sightings >= Self.waitingDialogSightings, waitingDialogs[id] == nil,
        !isTheirs(read, in: id)
      {
        setWaitingDialog(
          AgentRequest(
            id: .readOffScreen(in: id), receivedAt: Date(), kind: .question,
            content: .inTerminal(AgentTerminalPrompt(kind: .other, message: nil)),
            reference: AgentToolReference(tool: nil), isShown: true), of: id)
      }
    }
  }

  /// Of several requests, or of one taken away too soon, the one whose dialog is drawn has its card
  /// shown (#915).
  private func nameDialog(of id: SessionID) async {
    guard let launcher, let answerRequest, let activityTracker,
      await activityTracker.mayNameDialog(in: id), let terminal = pane(for: id)?.session
    else {
      namedDialogReadings[id] = nil
      return
    }
    guard !isAnswering(id) else { return }
    var reading =
      namedDialogReadings[id].flatMap { $0.terminal === terminal ? $0 : nil }
      ?? NamedDialogReading(follower: launcher.makeScreenFollower(), terminal: terminal)
    let output = await launcher.lastOutput(of: id)
    let state = await activityTracker.state(for: id)
    let requests = state?.requests.map(\.id) ?? []
    let isInDoubt = state?.isFirstRequestUncertain ?? false
    guard
      output == nil || output != reading.output || requests != reading.requests
        || isInDoubt != reading.isInDoubt,
      let screen = await launcher.screen(of: id, following: reading.follower)
    else { return }
    reading.output = output
    reading.requests = requests
    reading.isInDoubt = isInDoubt
    namedDialogReadings[id] = reading
    // Read by the follower, which replays only what is new; whole, only for a dialog to name.
    guard await activityTracker.asksNaming(screen, in: id) else { return }
    let isNamed = await answerRequest.nameDialog(in: id) { @MainActor [weak self] in
      self?.isAnswering(id) ?? true
    }
    if isNamed {
      diagnostics.record(
        .session, .info, "dialog.named", ["session": diagnostics.pseudonym(id)])
    }
  }

  private func isAnswering(_ id: SessionID) -> Bool {
    answeringRequestIDs.contains { $0.sessionID == id }
  }

  /// A dialog read long enough where the watch says nothing itself: an agent's start has a request
  /// of its own for it, and a panel of the application's is on screen already.
  private func dialogStands(
    on screen: String, of terminal: any TerminalSession, in situation: WaitingDialogSituation,
    of id: SessionID
  ) async {
    if situation == .ownPanel {
      recordWaitingDialog(at: .panel, of: id)
    } else if await activityTracker?.startupDialogDrawn(screen, in: id) == true {
      answeredStartupDialogs[id] = AnsweredStartupDialog(screen: screen, terminal: terminal)
      recordWaitingDialog(at: .startup, of: id)
    }
  }

  /// Whether the dialog on screen is the question of the start already said, its request gone since.
  private func isAnsweredStartup(
    _ screen: String, on terminal: any TerminalSession, of id: SessionID
  ) -> Bool {
    guard var answered = answeredStartupDialogs[id] else { return false }
    let isHeld =
      answered.terminal === terminal
      && answered.holdsBack(screen, isAsked: asksStartup(id), at: .now)
    answeredStartupDialogs[id] = isHeld ? answered : nil
    return isHeld
  }

  /// Whether the request of the agent's start is there, its card shown or about to be.
  private func asksStartup(_ id: SessionID) -> Bool {
    activity(for: id)?.requests.contains { $0.id.key == "startup" } == true
  }

  /// Keeps the question of a start while its request is there, whoever brought it: this watch, or
  /// the silence of the hooks.
  private func rememberStartupDialog(of id: SessionID) async {
    guard let launcher, let terminal = pane(for: id)?.session, asksStartup(id) else { return }
    let output = await launcher.lastOutput(of: id)
    if let answered = answeredStartupDialogs[id], answered.terminal === terminal,
      let output, answered.output == output
    {
      return
    }
    guard let screen = await launcher.screen(of: id),
      AgentPanelRecognition.waitsForUser(screen: screen),
      // Answered while its screen was read: what is drawn may be the next question.
      asksStartup(id), pane(for: id)?.session === terminal
    else { return }
    var asked = AnsweredStartupDialog(screen: screen, terminal: terminal)
    asked.output = output
    answeredStartupDialogs[id] = asked
  }

  /// Whether the agent reported a request the user is not told of: its dialog is not known drawn.
  private func hidesRequest(of id: SessionID) -> Bool {
    activity(for: id)?.requests.contains(where: \.awaitsPermissionDialog) == true
  }

  /// A panel the application opened, drives or already speaks of: a command of the composer, the
  /// effort, the account's limit, its sign-in.
  private func handlesPanel(of id: SessionID) -> Bool {
    conversations.existingModel(for: id)?.terminalPanel != nil
      || effortMenu(for: id)?.isApplying == true
      || quotaResume.waits[id] != nil || signInNotice(for: id) != nil
  }

  private func isStarting(_ id: SessionID) -> Bool {
    if case .unconfirmed = activity(for: id)?.source { return true }
    return false
  }

  /// Whether the user has the dialog before them, or left it in the terminal where they saw it
  /// come: back in the conversation, it is said there.
  private func isTheirs(_ read: WaitingDialogRead, in id: SessionID) -> Bool {
    if isTerminalInFront(of: id) { return true }
    guard read.isSeenInTerminal, let session = sessions.first(where: { $0.id == id }) else {
      return false
    }
    return presentation(of: session) == .terminal
  }

  /// Whether the user looks at the agent's own terminal, where they may have opened the panel.
  private func isTerminalInFront(of id: SessionID) -> Bool {
    guard isApplicationActive, let session = selectedSession, session.id == id else { return false }
    return presentation(of: session) == .terminal
  }

  /// What the user was told of the dialog, and whether the agent had reported a request kept hidden
  /// — under its automatic review, or drawn as nothing reported —: never a word of either (#915).
  private func recordWaitingDialog(at place: WaitingDialogPlace, of id: SessionID) {
    guard waitingDialogReads[id]?.recordedPlace != place else { return }
    waitingDialogReads[id]?.recordedPlace = place
    diagnostics.record(
      .session, .notice, "dialog.unreported",
      [
        "session": diagnostics.pseudonym(id), "place": .token(DiagnosticToken(place)),
        "hiddenRequest": .flag(hidesRequest(of: id)),
      ])
  }

  private func forgetWaitingDialog(of id: SessionID) {
    waitingDialogReads[id] = nil
    setWaitingDialog(nil, of: id)
  }

  private func setWaitingDialog(_ request: AgentRequest?, of id: SessionID) {
    guard waitingDialogs[id] != request else { return }
    if request == nil {
      diagnostics.record(
        .session, .info, "dialog.unreportedGone", ["session": diagnostics.pseudonym(id)])
    }
    waitingDialogs[id] = request
    shownActivityChanged(id)
    requestsDidChange()
  }
}
