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
  }

  private func readWaitingDialogs() async {
    guard let launcher, restoration == nil else { return }
    let watched = sessions.filter {
      Self.watchedAgents.contains($0.agent?.transcriptProviderID ?? "") && launcher.isRunning($0.id)
    }.map(\.id)
    let gone = Set(waitingDialogs.keys).union(waitingDialogReads.keys).subtracting(watched)
    for id in gone { forgetWaitingDialog(of: id) }
    for id in watched {
      guard !Task.isCancelled else { return }
      // An agent still starting has its own guess of a dialog, which says which one (#273); a
      // request is known; or the application opened the panel itself and shows it.
      guard let terminal = pane(for: id)?.session, !isStarting(id),
        reportedActivity(for: id)?.requests.isEmpty ?? true, !handlesPanel(of: id)
      else {
        forgetWaitingDialog(of: id)
        continue
      }
      if let read = waitingDialogReads[id], read.terminal !== terminal {
        forgetWaitingDialog(of: id)
      }
      var read =
        waitingDialogReads[id]
        ?? WaitingDialogRead(follower: launcher.makeScreenFollower(), terminal: terminal)
      // A terminal at rest was read already, unless a dialog seen is still to be said.
      let output = await launcher.lastOutput(of: id)
      let isSettled = read.sightings == 0 || waitingDialogs[id] != nil
      if let output, output == read.output, isSettled { continue }
      guard let screen = await launcher.screen(of: id, following: read.follower) else { continue }
      read.output = output
      if AgentPanelRecognition.waitsForUser(screen: screen) {
        if read.sightings == 0 { read.isSeenInTerminal = isTerminalInFront(of: id) }
        read.sightings += 1
      } else {
        read.sightings = 0
      }
      // Started again while its screen was read: the next reading begins with the new terminal.
      guard pane(for: id)?.session === terminal else { continue }
      waitingDialogReads[id] = read
      guard reportedActivity(for: id)?.requests.isEmpty ?? true else { continue }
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

  private func forgetWaitingDialog(of id: SessionID) {
    waitingDialogReads[id] = nil
    setWaitingDialog(nil, of: id)
  }

  private func setWaitingDialog(_ request: AgentRequest?, of id: SessionID) {
    guard waitingDialogs[id] != request else { return }
    waitingDialogs[id] = request
    shownActivityChanged(id)
    requestsDidChange()
  }
}
