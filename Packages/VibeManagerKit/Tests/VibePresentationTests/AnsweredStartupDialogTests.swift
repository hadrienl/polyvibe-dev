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

  @Test("It is not asked again while the agent is slow to draw, an arrow pressed or not")
  func slowToDraw() {
    var answered = AnsweredStartupDialog(screen: trust, terminal: SilentTerminal())
    #expect(answered.stillShows(trust, at: start))
    let moved = trust.replacingOccurrences(of: "› 1.", with: "  1.")
      .replacingOccurrences(of: "  2.", with: "› 2.")
    #expect(moved != trust)
    #expect(answered.stillShows(moved, at: start + .seconds(9)))
  }

  @Test("Left there for good, it is a question again, as is another one at once")
  func askedAgain() {
    var answered = AnsweredStartupDialog(screen: trust, terminal: SilentTerminal())
    #expect(
      !answered.stillShows("Hooks need review\n› 1. Review\n  enter · esc", at: start))
    #expect(answered.stillShows(trust, at: start))
    #expect(!answered.stillShows(trust, at: start + .seconds(10)))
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
