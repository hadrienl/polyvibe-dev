import Foundation
import VibeApplication
import VibeDomain

/// What was last read of a session's screen, looking for a dialog.
struct WaitingDialogRead {
  let follower: any TerminalScreenFollowing
  /// When the terminal had last written as it was read.
  var output: ContinuousClock.Instant?
  /// How many readings in a row showed a dialog.
  var sightings = 0
}

/// The safety net of the requests (#886): a dialog the agent's hooks did not report, or one of a
/// kind nobody knows, never holds an agent without a word. Its screen is read, the session shown to
/// wait, and the user sent to its terminal. Nothing is typed, nothing is answered.
extension AppModel {
  /// The agents whose dialogs `AgentPanelRecognition` was written for, and the one of the proofs.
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
      // A request is known, or the application opened the panel itself and shows it.
      guard reportedActivity(for: id)?.requests.isEmpty ?? true, !handlesPanel(of: id) else {
        forgetWaitingDialog(of: id)
        continue
      }
      var read =
        waitingDialogReads[id] ?? WaitingDialogRead(follower: launcher.makeScreenFollower())
      // A terminal at rest was read already, unless a dialog seen is still to be said.
      let output = await launcher.lastOutput(of: id)
      let isSettled = read.sightings == 0 || waitingDialogs[id] != nil
      if let output, output == read.output, isSettled { continue }
      guard let screen = await launcher.screen(of: id, following: read.follower) else { continue }
      read.output = output
      if AgentPanelRecognition.waitsForUser(screen: screen) {
        read.sightings += 1
      } else {
        read.sightings = 0
      }
      waitingDialogReads[id] = read
      guard reportedActivity(for: id)?.requests.isEmpty ?? true else { continue }
      if read.sightings == 0 {
        setWaitingDialog(nil, of: id)
      } else if read.sightings >= Self.waitingDialogSightings, waitingDialogs[id] == nil,
        !isTerminalInFront(of: id)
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
