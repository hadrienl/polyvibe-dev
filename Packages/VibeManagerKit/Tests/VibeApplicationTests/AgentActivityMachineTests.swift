import Foundation
import Testing

@testable import VibeApplication

private let start = Date(timeIntervalSince1970: 1_000_000)

private func at(_ seconds: TimeInterval) -> Date {
  start.addingTimeInterval(seconds)
}

private func context(
  _ seconds: TimeInterval = 0, visible: Bool = false, keys: Set<[UInt8]> = [[0x0D], [0x31]]
) -> AgentActivityContext {
  AgentActivityContext(now: at(seconds), isVisible: visible, approvalAnswerKeys: keys)
}

/// A state as it is once the hooks have spoken.
private func structured(_ activity: AgentActivity = .idle, unread: Date? = nil)
  -> AgentActivityState
{
  AgentActivityState(activity: activity, unreadSince: unread, source: .structured)
}

private func reduce(
  _ state: AgentActivityState, _ inputs: AgentActivityInput...,
  context: AgentActivityContext =
    context()
) -> AgentActivityState {
  inputs.reduce(state) { AgentActivityMachine.reduce($0, $1, context: context) }
}

@Suite("Agent activity: structured signals")
struct AgentActivityStructuredTests {
  @Test("A prompt makes the agent work, and its end leaves it waiting")
  func promptThenTurnEnd() {
    let working = reduce(structured(), .signal(.promptSubmitted(byUser: true)))
    #expect(working.activity == .working)
    let done = reduce(working, .signal(.turnEnded), context: context(5, visible: true))
    #expect(done.activity == .idle)
    #expect(done.unreadSince == nil)
  }

  @Test("An answer finished out of sight is unread, dated when it finished")
  func turnEndedUnseenIsUnread() {
    let done = reduce(
      structured(.working), .signal(.turnEnded), context: context(7, visible: false))
    #expect(done.activity == .idle)
    #expect(done.unreadSince == at(7))
  }

  @Test("A second unread answer keeps the date of the first")
  func unreadKeepsFirstDate() {
    let done = reduce(
      structured(.working, unread: at(1)), .signal(.turnEnded), context: context(9))
    #expect(done.unreadSince == at(1))
  }

  @Test("Writing to the agent reads what it said, a background task resuming it does not")
  func promptClearsUnreadOnlyFromUser() {
    let unread = structured(unread: at(1))
    #expect(reduce(unread, .signal(.promptSubmitted(byUser: true))).unreadSince == nil)
    let resumed = reduce(unread, .signal(.promptSubmitted(byUser: false)))
    #expect(resumed.activity == .working)
    #expect(resumed.unreadSince == at(1))
  }

  @Test("A turn a notice starts at rest is told apart until the agent says anything (#779)")
  func unpromptedTurn() {
    var state = reduce(structured(), .signal(.promptSubmitted(byUser: false)))
    #expect(state.isTurnUnprompted)
    #expect(!state.isAtWorkPastNotices && !state.isPromptAtWorkPastNotices)
    // Another notice behind it changes nothing, nor do its sub-agents stopping.
    state = reduce(state, .signal(.promptSubmitted(byUser: false)))
    state = reduce(state, .signal(.subagentEnded("a1")))
    state = reduce(state, .signal(.toolFinished("Bash", agentID: "a2")))
    #expect(state.isTurnUnprompted)
    // Told apart, it is published.
    #expect(!state.showsTheSame(as: reduce(state, .signal(.toolFinished("Bash")))))
    // The agent at work: a turn as any other.
    let working = reduce(state, .signal(.toolFinished("Bash")))
    #expect(!working.isTurnUnprompted && working.isAtWorkPastNotices)
    // A notice handed to a turn under way, or a prompt, starts none.
    #expect(!reduce(working, .signal(.promptSubmitted(byUser: false))).isTurnUnprompted)
    #expect(!reduce(state, .signal(.promptSubmitted(byUser: true))).isTurnUnprompted)
    #expect(!reduce(state, .processEnded).isTurnUnprompted)
  }

  @Test("A question holds even while the session is in front of the user")
  func questionHoldsWhileVisible() {
    for kind in [AgentQuestionKind.approval, .question] {
      let asked = reduce(
        structured(.working), .signal(.questionAsked(kind)), context: context(visible: true))
      #expect(asked.activity == .awaitingUser(kind))
      let still = reduce(asked, .output, .tick, context: context(60, visible: true))
      #expect(still.activity == .awaitingUser(kind))
    }
  }

  @Test("A resolved question puts the agent back to work")
  func questionResolved() {
    let resolved = reduce(structured(.awaitingUser(.approval)), .signal(.questionResolved))
    #expect(resolved.activity == .working)
  }

  @Test("A tool that finishes answers its own permission, not another tool's")
  func toolFinished() {
    let asked = reduce(structured(.working), .signal(.questionAsked(.approval, tool: "Bash")))
    let other = reduce(asked, .signal(.toolFinished("Read")))
    #expect(other.activity == .awaitingUser(.approval))
    #expect(reduce(other, .signal(.toolFinished("Bash"))).activity == .working)
    // A question whose tool is unknown is answered by whichever finishes.
    let unnamed = reduce(structured(.working), .signal(.questionAsked(.approval)))
    #expect(reduce(unnamed, .signal(.toolFinished("Read"))).activity == .working)
  }

  @Test("Hooks that speak late replace what the output suggested")
  func lateConfirmationForgetsTheGuess() {
    let guessed = reduce(
      AgentActivityState(source: .unconfirmed(since: start)), .output, context: context(1))
    #expect(guessed.activity == .working)
    let confirmed = reduce(guessed, .signal(.channelConfirmed), context: context(2))
    #expect(confirmed.activity == .idle)
    #expect(confirmed.source == .structured)
    // Once structured, a session started again — `/clear` — keeps what it was doing.
    #expect(reduce(structured(.working), .signal(.channelConfirmed)).activity == .working)
  }

  @Test("A permission key answers a permission, an arrow key does not")
  func approvalKeys() {
    let asked = structured(.awaitingUser(.approval))
    #expect(reduce(asked, .userInput([0x31])).activity == .working)
    #expect(reduce(asked, .userInput([0x0D])).activity == .working)
    #expect(reduce(asked, .userInput([0x1B, 0x5B, 0x42])).activity == .awaitingUser(.approval))
    #expect(reduce(asked, .userInput([0x32])).activity == .awaitingUser(.approval))
  }

  @Test("A drop typed into the terminal is no answer to a permission (#42)")
  func dropIsNoAnswer() {
    let asked = structured(.awaitingUser(.approval))
    let drop = PathInsertion.terminalBytes(
      for: [.file(URL(fileURLWithPath: "/tmp/1"))], bracketed: true)
    #expect(reduce(asked, .userInput(drop)).activity == .awaitingUser(.approval))
    let plain = PathInsertion.terminalBytes(for: [.text("1")], bracketed: false)
    #expect(reduce(asked, .userInput(plain)).activity == .awaitingUser(.approval))
  }

  @Test("No key answers a question: a free answer is typed one letter at a time")
  func questionIgnoresKeys() {
    let asked = structured(.awaitingUser(.question))
    #expect(reduce(asked, .userInput([0x0D])).activity == .awaitingUser(.question))
    #expect(reduce(asked, .userInput([0x31])).activity == .awaitingUser(.question))
  }

  @Test("A permission asked again after a provisional answer is a question again")
  func questionComesBack() {
    let answered = reduce(structured(.awaitingUser(.approval)), .userInput([0x0D]))
    #expect(answered.activity == .working)
    let again = reduce(answered, .signal(.questionAsked(.approval)))
    #expect(again.activity == .awaitingUser(.approval))
  }

  @Test("Escape or Control-C stops a turn, and nothing is left to read")
  func interruptKeys() {
    for key: [UInt8] in [[0x1B], [0x03]] {
      let stopped = reduce(structured(.working), .userInput(key))
      #expect(stopped.activity == .idle)
      #expect(stopped.unreadSince == nil)
    }
    // An arrow key begins with Escape but is not one.
    #expect(reduce(structured(.working), .userInput([0x1B, 0x5B, 0x41])).activity == .working)
  }

  @Test("An interruption the agent reports leaves it idle with nothing unread")
  func interruptedSignal() {
    let stopped = reduce(structured(.working), .signal(.interrupted))
    #expect(stopped.activity == .idle)
    #expect(stopped.unreadSince == nil)
  }

  @Test("The idle reminder only ends a turn nobody reported ending")
  func waitingForInput() {
    #expect(reduce(structured(.working), .signal(.waitingForInput)).activity == .idle)
    #expect(
      reduce(structured(.awaitingUser(.question)), .signal(.waitingForInput)).activity
        == .awaitingUser(.question))
  }

  @Test("Output never moves an agent whose hooks report it")
  func outputIgnoredWhenStructured() {
    #expect(reduce(structured(), .output).activity == .idle)
  }

  @Test("A process that ends keeps what was unread, and its question with it goes")
  func processEnded() {
    let ended = reduce(structured(.awaitingUser(.approval), unread: at(1)), .processEnded)
    #expect(ended.activity == .idle)
    #expect(ended.unreadSince == at(1))
  }

  @Test("A new process starts idle, unconfirmed, and still owes the unread answer")
  func processStarted() {
    let started = reduce(
      structured(.working, unread: at(1)), .processStarted(structured: true), context: context(3))
    #expect(started.activity == .idle)
    #expect(started.source == .unconfirmed(since: at(3)))
    #expect(started.unreadSince == at(1))
  }
}

@Suite("Agent activity: without structured signals")
struct AgentActivityInferredTests {
  private let inferred = AgentActivityState(source: .inferred)

  @Test("Output makes the agent work, and three silent seconds make it wait")
  func outputThenSilence() {
    let working = reduce(inferred, .output, context: context(0))
    #expect(working.activity == .working)
    #expect(reduce(working, .tick, context: context(2)).activity == .working)
    #expect(reduce(working, .tick, context: context(3)).activity == .idle)
  }

  @Test("The echo of a keystroke is not work")
  func echoIgnored() {
    let typed = reduce(inferred, .userInput([0x61]), context: context(0))
    #expect(reduce(typed, .output, context: context(0.1)).activity == .idle)
    #expect(reduce(typed, .output, context: context(0.5)).activity == .working)
  }

  @Test("Never a question, never an unread answer")
  func neverNeedsAttention() {
    var state = inferred
    for input: AgentActivityInput in [.output, .userInput([0x0D]), .userInput([0x31]), .tick] {
      state = reduce(state, input, context: context(10))
      #expect(state.unreadSince == nil)
      if case .awaitingUser = state.activity { Issue.record("inferred a question") }
    }
  }

  @Test("Hooks that never speak leave the session to its output after ten seconds")
  func unconfirmedFallsBack() {
    let launched = reduce(inferred, .processStarted(structured: true), context: context(0))
    #expect(reduce(launched, .tick, context: context(9)).source == .unconfirmed(since: at(0)))
    #expect(reduce(launched, .tick, context: context(10)).source == .inferred)
    // Until then, its output already counts.
    #expect(reduce(launched, .output, context: context(1)).activity == .working)
  }

  @Test("Hooks that speak late still take over")
  func lateSignalConfirms() {
    let late = reduce(inferred, .signal(.promptSubmitted(byUser: true)))
    #expect(late.source == .structured)
    #expect(late.activity == .working)
  }

  @Test("Deadlines: the confirmation, then the silence")
  func deadlines() {
    let launched = reduce(inferred, .processStarted(structured: true), context: context(0))
    #expect(AgentActivityMachine.nextDeadline(of: launched) == at(10))
    let working = reduce(inferred, .output, context: context(4))
    #expect(AgentActivityMachine.nextDeadline(of: working) == at(7))
    #expect(AgentActivityMachine.nextDeadline(of: structured(.working)) == nil)
  }
}

@Test("Activities are written as the words the ticket uses")
func activityCoding() throws {
  let all: [AgentActivity] = [.idle, .working, .awaitingUser(.approval), .awaitingUser(.question)]
  let data = try JSONEncoder().encode(all)
  #expect(
    String(decoding: data, as: UTF8.self)
      == #"["idle","working","awaitingUser.approval","awaitingUser.question"]"#)
  #expect(try JSONDecoder().decode([AgentActivity].self, from: data) == all)
}

@Suite("Agent activity: sub-agents in the background (#532)")
struct AgentActivitySubagentTests {
  /// A turn that launched a sub-agent in the background and went on.
  private func launching(_ ids: String...) -> AgentActivityState {
    ids.reduce(reduce(structured(), .signal(.promptSubmitted(byUser: true)))) {
      reduce($0, .signal(.subagentStarted($1)))
    }
  }

  @Test("A sub-agent that outlives the turn keeps the session working, its prompt free")
  func survivesTurnEnd() {
    let ended = reduce(
      launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])), context: context(5))
    #expect(ended.activity == .working)
    #expect(ended.promptActivity == .idle)
    // Said once the work it left running is done: unread then, not before.
    #expect(ended.unreadSince == nil)
    let done = reduce(ended, .signal(.subagentEnded("a1")), context: context(60))
    #expect(done.activity == .idle)
    #expect(done.promptActivity == .idle)
    #expect(done.unreadSince == at(60))
  }

  @Test("Its rest in front of the user is read as it comes")
  func restWhileVisible() {
    let ended = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    let done = reduce(ended, .signal(.subagentEnded("a1")), context: context(60, visible: true))
    #expect(done.unreadSince == nil)
  }

  @Test("A message written beside the sub-agents starts a turn of the main agent")
  func promptBesideSubagents() {
    var state = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    state = reduce(state, .signal(.promptSubmitted(byUser: true)))
    #expect(state.promptActivity == .working)
    // Its own end says its answer; the sub-agent still works.
    state = reduce(state, .signal(.turnEndedBesideSubagents(["a1"])), context: context(30))
    #expect(state.promptActivity == .idle)
    #expect(state.activity == .working)
    #expect(state.unreadSince == nil)
  }

  @Test("What waits on the user still shows at the prompt")
  func promptShowsRequests() {
    var state = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    state = reduce(state, .signal(.questionAsked(.approval, tool: "Bash")))
    #expect(state.promptActivity == .awaitingUser(.approval))
  }

  @Test("Several in parallel: the session rests once the last one ends")
  func severalInParallel() {
    var state = reduce(
      launching("a1", "a2"), .signal(.turnEndedBesideSubagents(["a1", "a2"])))
    state = reduce(state, .signal(.subagentEnded("a2")))
    #expect(state.activity == .working)
    state = reduce(state, .signal(.subagentEnded("a1")))
    #expect(state.activity == .idle)
  }

  @Test("One killed without a word is gone with the next end of a turn that no longer lists it")
  func killedWithoutStop() {
    // Stopped by `TaskStop`, it reports no end: the turn that tells the agent ends with none left.
    var state = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    state = reduce(state, .signal(.promptSubmitted(byUser: false)))
    state = reduce(state, .signal(.turnEndedBesideSubagents([])))
    #expect(state.activity == .idle)
    #expect(state.subagentsAtWork.isEmpty)
  }

  @Test("An end of turn that lists no sub-agent leaves none at work, as before")
  func endWithoutList() {
    let state = reduce(launching("a1"), .signal(.turnEnded))
    #expect(state.activity == .idle)
    #expect(reduce(state, .signal(.subagentEnded("a1"))).activity == .idle)
  }

  @Test("The end of the agent or of its process leaves no sub-agent at work")
  func agentEndClears() {
    let working = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    for input in [AgentActivityInput.signal(.agentEnded), .processEnded] {
      let ended = reduce(working, input)
      #expect(ended.activity == .idle)
      #expect(ended.subagentsAtWork.isEmpty)
    }
  }

  @Test("A sub-agent in the foreground ends before the turn: nothing changes")
  func foregroundSubagent() {
    var state = reduce(launching("a1"), .signal(.subagentEnded("a1")))
    #expect(state.activity == .working)
    state = reduce(state, .signal(.turnEndedBesideSubagents([])))
    #expect(state.activity == .idle)
  }

  @Test("Ending while the agent is told of it, the sub-agent leaves the new turn working")
  func endsDuringNotificationTurn() {
    // Claude Code hands the agent the sub-agent's report before its `SubagentStop`.
    var state = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    state = reduce(state, .signal(.promptSubmitted(byUser: false)))
    state = reduce(state, .signal(.subagentEnded("a1")))
    #expect(state.activity == .working)
    #expect(reduce(state, .signal(.turnEndedBesideSubagents([]))).activity == .idle)
  }

  @Test("Interrupting the turn leaves the sub-agents in the background at work")
  func interruptionKeepsSubagents() {
    // Escape stops the main agent, not what it launched in the background (checked on 2.1.332).
    var state = reduce(launching("a1"), .signal(.interrupted))
    #expect(state.activity == .working)
    state = reduce(state, .signal(.subagentEnded("a1")))
    #expect(state.activity == .idle)
    #expect(reduce(launching(), .signal(.interrupted)).activity == .idle)
  }

  @Test("Waiting for a prompt says no sub-agent works any more: one killed without a word is gone")
  func idlePromptClearsSubagents() {
    // Killed from its panel with no turn after it, or stopped by Escape in the foreground.
    for state in [
      reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"]))),
      reduce(launching("a1"), .signal(.interrupted)),
    ] {
      let rested = reduce(state, .signal(.waitingForInput))
      #expect(rested.activity == .idle)
      #expect(rested.subagentsAtWork.isEmpty)
    }
  }

  @Test("A sub-agent starting while the session rests makes it work only once a turn lists it")
  func startWhileIdle() {
    var state = reduce(structured(), .signal(.subagentStarted("a1")))
    #expect(state.activity == .idle)
    state = reduce(state, .signal(.subagentEnded("a1")))
    #expect(state.activity == .idle)
  }

  @Test("The real order: its report starts a turn before its end, whose answer is unread")
  func realOrderKeepsUnread() {
    var state = reduce(
      launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])), context: context(5))
    for signal in [
      AgentSignal.promptSubmitted(byUser: false), .subagentEnded("a1"),
      .turnEndedBesideSubagents([]),
    ] {
      state = reduce(state, .signal(signal), context: context(90))
    }
    #expect(state.activity == .idle)
    #expect(state.unreadSince == at(90))
  }

  @Test("A sub-agent's dialog still comes first, and the session works on once it is answered")
  func requestBesideSubagent() {
    var state = reduce(launching("a1"), .signal(.turnEndedBesideSubagents(["a1"])))
    state = reduce(state, .signal(.questionAsked(.approval, tool: "Bash")))
    #expect(state.activity == .awaitingUser(.approval))
    state = reduce(state, .signal(.toolFinished("Bash", agentID: "a1")))
    #expect(state.activity == .working)
    #expect(reduce(state, .signal(.subagentEnded("a1"))).activity == .idle)
  }
}
