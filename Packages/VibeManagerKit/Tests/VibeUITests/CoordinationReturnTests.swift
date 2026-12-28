import Foundation
import Testing
import VibeApplication

@testable import VibeUI

@MainActor
@Suite("A coordinator's message is sent, not left in the child's prompt (#435)")
struct CoordinationReturnTests {
  /// Claude Code's prompt as its screen shows it: the text typed shows after a few readings, and
  /// the Returns listed as lost leave it there.
  private final class Agent: @unchecked Sendable {
    var prompt = ""
    var readsBeforeText = 0
    var lostReturns = 0
    var written: [[UInt8]] = []

    func write(_ bytes: [UInt8]) -> Bool {
      written.append(bytes)
      if bytes == [0x0D] {
        if lostReturns > 0 { lostReturns -= 1 } else { prompt = "" }
      }
      return true
    }

    func screen() -> String? {
      if readsBeforeText > 0 { readsBeforeText -= 1 }
      let shown = readsBeforeText > 0 ? "" : prompt
      return "⏺ Done.\n✻ Worked for 6s\n────────\n❯ \(shown)\n────────\n  ⏵⏵ auto"
    }
  }

  private let text = "[From coordinator “Ajout de tickets”] Le ticket #411 est prêt à reprendre."

  private func submit(_ agent: Agent, _ message: String? = nil) async -> TypingOutcome {
    var promptReturn = PromptReturn()
    promptReturn.sendWaitLimit = .milliseconds(200)
    promptReturn.sendSettleDelay = .zero
    let format = AgentPromptFormat(readsInputOnScreen: true, readsDialogsOnScreen: true)
    return await SessionLauncher.submit(
      message ?? text, keys: [0x0D], format: format, promptReturn: promptReturn,
      readScreen: { agent.screen() }, write: { agent.write($0) }, state: { .atRest })
  }

  @Test("Return lost by the agent is written again, and the message sent")
  func lostReturnIsWrittenAgain() async {
    let agent = Agent()
    agent.prompt = text
    agent.lostReturns = 1
    #expect(await submit(agent) == .submitted)
    #expect(agent.prompt.isEmpty)
    #expect(agent.written.filter { $0 == [0x0D] }.count == 2)
  }

  @Test("Return waits for the prompt to show the message")
  func returnWaitsForTheText() async {
    let agent = Agent()
    agent.prompt = text
    agent.readsBeforeText = 3
    #expect(await submit(agent) == .submitted)
    #expect(agent.readsBeforeText == 0)
    #expect(agent.prompt.isEmpty)
  }

  @Test("Return is not pressed on a dialog opened while the message was typed")
  func dialogIsNotAnswered() async {
    let update = """
        Update available · 0.159.2 → 0.162.1

      › 1. Update now
        2. Skip
        3. Skip until next version

        enter continue · esc skip
      """
    var promptReturn = PromptReturn()
    promptReturn.sendWaitLimit = .milliseconds(200)
    for isRead in [false, true] {
      var written: [[UInt8]] = []
      let outcome = await SessionLauncher.submit(
        text, keys: [0x0D],
        format: AgentPromptFormat(
          readsInputOnScreen: isRead, readsDialogsOnScreen: true),
        promptReturn: promptReturn, readScreen: { update },
        write: {
          written.append($0)
          return true
        }, state: { .atRest })
      #expect(outcome == (isRead ? .notTaken : .leftInInput))
      #expect(written.isEmpty)
    }
  }

  @Test("An agent whose dialogs are not read on screen is given Return as before")
  func unreadDialogs() async {
    var written: [[UInt8]] = []
    let outcome = await SessionLauncher.submit(
      text, keys: [0x0D], format: AgentPromptFormat(), promptReturn: PromptReturn(),
      readScreen: { "Working\n\nesc to cancel" },
      write: {
        written.append($0)
        return true
      }, state: { .atRest })
    #expect(outcome == .submitted)
    #expect(written == [[0x0D]])
  }

  @Test("A message that names the keys of a dialog is sent")
  func messageNamingKeys() async {
    let message = "Translate the label Esc to cancel"
    let agent = Agent()
    agent.prompt = message
    #expect(await submit(agent, message) == .submitted)
    #expect(agent.prompt.isEmpty)

    // Codex's prompt, wrapped.
    let codex = "• Done.\n\n› Translate the label\n  Esc to cancel\n\n  GPT-6-Astra default · /tmp"
    var written: [[UInt8]] = []
    let outcome = await SessionLauncher.submit(
      message, keys: [0x0D], format: AgentPromptFormat(readsDialogsOnScreen: true),
      promptReturn: PromptReturn(),
      readScreen: { codex },
      write: {
        written.append($0)
        return true
      }, state: { .atRest })
    #expect(outcome == .submitted)
    #expect(written == [[0x0D]])
  }

  @Test("A short message is not taken for the hint of a dialog that has its words")
  func shortMessageOverDialog() async {
    let update = "  Update available\n\n› 1. Update now\n  2. Skip\n\n  enter continue · esc skip"
    for message in ["enter", "esc", "continue · esc skip"] {
      var written: [[UInt8]] = []
      let outcome = await SessionLauncher.submit(
        message, keys: [0x0D], format: AgentPromptFormat(readsDialogsOnScreen: true),
        promptReturn: PromptReturn(), readScreen: { update },
        write: {
          written.append($0)
          return true
        }, state: { .atRest })
      #expect(outcome == .leftInInput)
      #expect(written.isEmpty)
    }
  }

  @Test("A message that names the keys after an apostrophe is sent")
  func keysAfterAnApostrophe() async {
    let message = "Traduis le libellé d'Esc to cancel"
    var written: [[UInt8]] = []
    let outcome = await SessionLauncher.submit(
      message, keys: [0x0D], format: AgentPromptFormat(readsDialogsOnScreen: true),
      promptReturn: PromptReturn(), readScreen: { "• Done.\n\n› \(message)\n\n  GPT-6 · /tmp" },
      write: {
        written.append($0)
        return true
      }, state: { .atRest })
    #expect(outcome == .submitted)
    #expect(written == [[0x0D]])
  }

  @Test("A message left in the prompt is given Return once the dialog is gone, if shown there")
  func leftMessage() {
    let format = AgentPromptFormat(readsInputOnScreen: true, readsDialogsOnScreen: true)
    let message = "Translate the label Esc to cancel"
    let prompt = { (held: String) in "⏺ Done.\n────────\n❯ \(held)\n────────\n  ⏵⏵ auto" }
    let dialog = "  Trust this folder?\n\n❯ 1. Yes\n  2. No\n\n  Enter to confirm · Esc to cancel"
    #expect(SessionLauncher.leftMessage(message, on: dialog, format: format) == .notYet)
    #expect(SessionLauncher.leftMessage(message, on: prompt(message), format: format) == nil)
    #expect(SessionLauncher.leftMessage(message, on: prompt(""), format: format) == .gone)
    #expect(SessionLauncher.leftMessage(message, on: prompt("a draft"), format: format) == .gone)
  }

  @Test("A message the prompt showed is said shown, one a dialog took is not")
  func saysWhatWasShown() async {
    let format = AgentPromptFormat(readsInputOnScreen: true, readsDialogsOnScreen: true)
    let prompt = "────────\n❯ \(text)\n────────\n  ⏵⏵ auto"
    let dialog = "  Trust this folder?\n\n❯ 1. Yes\n  2. No\n\n  Enter to confirm · Esc to cancel"
    for (screens, expected) in [([dialog], false), ([prompt, dialog], true)] {
      var screens = screens
      var wasShown = false
      let read = { () -> String? in screens.count > 1 ? screens.removeFirst() : screens[0] }
      let outcome = await SessionLauncher.submit(
        text, keys: [0x0D], format: format, promptReturn: PromptReturn(),
        readScreen: { read() }, write: { _ in true }, onShown: { wasShown = true },
        state: { .atRest })
      #expect(outcome == .notTaken)
      #expect(wasShown == expected)
    }
  }

  @Test("A message the agent never takes is said not taken, not sent")
  func neverTakenIsLeftInInput() async {
    let agent = Agent()
    agent.prompt = text
    agent.lostReturns = 5
    #expect(await submit(agent) == .notTaken)
  }
}

@MainActor
@Suite("A session's first message a dialog stopped is neither lost nor sent twice")
struct LeftFirstMessageTests {
  /// An agent's screen, reading after reading, the last one staying. Return sends what the prompt
  /// holds, unless it is lost.
  @MainActor private final class Agent {
    enum Screen {
      case dialog
      case prompt(String)
      /// The message sent, over an empty prompt.
      case conversation(String)
      case codex(String)
    }
    var screens: [Screen]
    var losesReturn = false
    private(set) var returns = 0
    private(set) var readings = 0
    /// How many times the message was said shown: it is then forgotten on disk.
    var shown = 0

    init(_ screens: [Screen]) { self.screens = screens }

    func read() -> TerminalScreens {
      readings += 1
      let screen = screens[0]
      if screens.count > 1 { screens.removeFirst() }
      let text =
        switch screen {
        case .dialog:
          "  Trust this folder?\n\n❯ 1. Yes\n  2. No\n\n  Enter to confirm · Esc to cancel"
        case .prompt(let held): "⏺ Hi.\n────────\n❯ \(held)\n────────\n  ⏵⏵ auto"
        case .conversation(let sent):
          "❯ \(sent)\n\n✻ Thinking…\n────────\n❯ \n────────\n  ⏵⏵ auto"
        case .codex(let held): "• Hi.\n\n› \(held)\n\n  GPT-6 · /tmp"
        }
      return TerminalScreens(shown: text, undimmed: text)
    }

    func submit() -> LeftMessageOutcome {
      returns += 1
      if losesReturn { return .notYet }
      screens = [.prompt("")]
      return .sent
    }
  }

  private let message = "Read the ticket #411 and begin"

  /// The limit is a number of readings: on a busy machine, a time may pass before the first ones.
  private func follow(
    _ agent: Agent, wasShown: Bool = false, readings limit: Int = 1_000,
    isCurrent: () -> Bool = { true }
  ) async -> SessionLauncher.LeftFirstMessageEnd {
    await SessionLauncher.followLeftFirstMessage(
      message, format: AgentPromptFormat(readsInputOnScreen: true, readsDialogsOnScreen: true),
      wasShown: wasShown, isOver: { agent.readings >= limit }, every: .milliseconds(1),
      isCurrent: isCurrent, readScreens: { agent.read() }, onShown: { agent.shown += 1 },
      submit: { agent.submit() })
  }

  @Test("Never shown in the prompt, it is given back, and no Return is pressed")
  func neverShown() async {
    // The dialog may be gone before the first reading, or the user be typing something else.
    for screens: [Agent.Screen] in [
      [.dialog, .dialog, .prompt("")], [.prompt("")], [.dialog, .prompt("a draft of mine")],
      [.dialog, .codex("")],
    ] {
      let agent = Agent(screens)
      #expect(await follow(agent) == .notTyped)
      #expect(agent.returns == 0)
      #expect(agent.shown == 0)
    }
  }

  @Test("Shown once the dialog is gone, it is sent once")
  func shownAfterTheDialog() async {
    let agent = Agent([.dialog, .dialog, .prompt(message)])
    #expect(await follow(agent) == .sent)
    #expect(agent.returns == 1)
    #expect(agent.shown == 1)
  }

  @Test("Shown, then sent by the user, it is neither sent again nor given back")
  func sentByTheUser() async {
    let agent = Agent([.dialog, .prompt(message), .prompt("")])
    agent.losesReturn = true
    #expect(await follow(agent) == .sent)
    #expect(agent.returns == 1)
  }

  @Test("Shown before the dialog, it is never given back, gone or still covered")
  func shownBefore() async {
    let sent = Agent([.dialog, .prompt("")])
    #expect(await follow(sent, wasShown: true) == .sent)
    #expect(sent.returns == 0)
    let covered = Agent([.dialog])
    #expect(await follow(covered, wasShown: true, readings: 5) == .left)
    #expect(covered.returns == 0)
  }

  @Test("Sent by the user between two readings, the conversation shows it: it is not given back")
  func sentUnseen() async {
    let agent = Agent([.dialog, .conversation(message)])
    #expect(await follow(agent) == .sent)
    #expect(agent.returns == 0)
    // On two lines, as written or as wrapped.
    let wrapped = Agent([.dialog, .conversation("Read the ticket\n  #411 and begin")])
    #expect(await follow(wrapped) == .sent)
    let other = Agent([.dialog, .conversation("Something else")])
    #expect(await follow(other) == .notTyped)
  }

  @Test("Seen, then covered by another dialog until the limit, it is left there, not given back")
  func shownThenCovered() async {
    let agent = Agent([.dialog, .prompt(message), .dialog])
    agent.losesReturn = true
    #expect(await follow(agent, readings: 5) == .left)
    #expect(agent.returns == 1)
  }

  @Test("The dialog still open at the limit, it is given back, and nothing is pressed")
  func dialogOpenUntilTheLimit() async {
    let agent = Agent([.dialog])
    #expect(await follow(agent, readings: 5) == .notTyped)
    #expect(agent.returns == 0)
    #expect(agent.shown == 0)
  }

  @Test("A prompt read empty once, as it is drawn again, does not give it back")
  func emptyOnce() async {
    let agent = Agent([.dialog, .prompt(""), .prompt(message)])
    #expect(await follow(agent) == .sent)
    #expect(agent.returns == 1)
  }

  @Test("Codex's prompt, or a paste drawn otherwise, keeps it for the user to send")
  func drawnOtherwise() async {
    for screen: Agent.Screen in [
      .prompt("[Pasted text #1 +12 lines]"), .codex(message), .codex("[Pasted Content 1234 chars]"),
    ] {
      let agent = Agent([.dialog, screen])
      #expect(await follow(agent) == .left)
      #expect(agent.returns == 0)
      #expect(agent.shown == 1)
    }
  }

  @Test("Its agent gone, nothing is given back over the next start")
  func agentGone() async {
    let agent = Agent([.dialog])
    #expect(await follow(agent, isCurrent: { agent.readings < 3 }) == .left)
    #expect(agent.returns == 0)
  }

  @Test("The application letting go of the agent ends it, the message still kept on disk")
  func cancelled() async {
    let agent = Agent([.dialog])
    let following = Task { await follow(agent) }
    while agent.readings < 2 { await Task.yield() }
    following.cancel()
    #expect(await following.value == .cancelled)
    #expect(agent.returns == 0)
    #expect(agent.shown == 0)
  }
}
