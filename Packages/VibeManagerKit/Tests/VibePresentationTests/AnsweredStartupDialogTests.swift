import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation

@Suite("The question of a start, answered and still drawn (#915)")
struct AnsweredStartupDialogTests {
  private let trust = """
      Trust this folder?

    › 1. Trust and continue
      2. Quit

      enter continue · esc quit
    """
  private let start = ContinuousClock.now

  /// Outside `#expect`, which reads a value it cannot change.
  private func holds(
    _ dialog: inout AnsweredStartupDialog, _ screen: String, isAsked: Bool = false,
    after seconds: Int = 0
  ) -> Bool {
    dialog.holdsBack(screen, isAsked: isAsked, at: start + .seconds(seconds))
  }

  @Test("It is not asked again while the agent is slow to draw, an arrow pressed or not")
  func slowToDraw() {
    var dialog = AnsweredStartupDialog(screen: trust, terminal: SilentTerminal())
    let moved = trust.replacingOccurrences(of: "› 1.", with: "  1.")
      .replacingOccurrences(of: "  2.", with: "› 2.")
    #expect(moved != trust)
    let atOnce = holds(&dialog, trust)
    let later = holds(&dialog, moved + "\n────", after: 9)
    #expect(atOnce && later)
  }

  @Test("Left there for good, it is a question again; its time counts from its answer")
  func askedAgain() {
    var dialog = AnsweredStartupDialog(screen: trust, terminal: SilentTerminal())
    let asked = holds(&dialog, trust, isAsked: true)
    let answered = holds(&dialog, trust, after: 60)
    let forGood = holds(&dialog, trust, after: 70)
    #expect(asked && answered && !forGood)
  }

  @Test("Another question is said at once, a request of the start guessed meanwhile or not")
  func another() {
    var dialog = AnsweredStartupDialog(screen: trust, terminal: SilentTerminal())
    let hooks = "Hooks need review\n› Review hooks\n  enter select · esc back"
    let alone = holds(&dialog, hooks)
    let guessed = holds(&dialog, hooks, isAsked: true)
    #expect(!alone && !guessed)
  }
}

private actor SilentTerminal: TerminalSession {
  nonisolated let id = TerminalID()

  func attach() -> TerminalAttachment {
    let (events, _) = AsyncStream<TerminalEvent>.makeStream()
    return TerminalAttachment(state: state(), history: history(), events: events)
  }

  func state() -> TerminalProcessState { .running(processIdentifier: 4_242) }
  func history() -> TerminalHistorySnapshot {
    TerminalHistorySnapshot(bytes: [], droppedByteCount: 0)
  }
  func write(_ bytes: [UInt8]) {}
  func resize(to size: TerminalSize) {}
  func stop(gracePeriod: Duration) {}
  func kill() {}
}
