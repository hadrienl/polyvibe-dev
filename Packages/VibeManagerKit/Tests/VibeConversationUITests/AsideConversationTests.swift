import Foundation
import Testing
import VibeApplication

@testable import VibeConversationUI
@testable import VibePresentation

@MainActor
@Suite("An aside's conversation (#677)", .timeLimit(.minutes(1)))
struct AsideConversationTests {
  private typealias Stream = AsyncThrowingStream<AsideEvent, any Error>

  /// The agent, answered by hand.
  @MainActor
  private final class Agent {
    var questions: [AskAside.Question] = []
    var answers: [Stream.Continuation] = []
    var processes: [Int32?] = []
    let aside = AsideConversation()

    init() {
      aside.ask = { [unowned self] question in
        let (stream, continuation) = Stream.makeStream()
        self.questions.append(question)
        self.answers.append(continuation)
        return stream
      }
      aside.processChanged = { [unowned self] in self.processes.append($0) }
    }

    func ask(_ text: String) async {
      let count = answers.count
      aside.draft = text
      aside.send()
      while answers.count == count { await Task.yield() }
    }

    func finish(with text: String) async {
      answers.last?.yield(.answer(text))
      answers.last?.yield(.finished)
      answers.last?.finish()
      while aside.isAnswering { await Task.yield() }
    }
  }

  @Test("A question is sent once, its field emptied; the answer grows in place")
  func exchange() async {
    let agent = Agent()
    #expect(!agent.aside.exists)
    agent.aside.quote = ReplyQuote(excerpt: "passage", author: .agent, date: nil)
    await agent.ask(" Why? ")
    #expect(agent.aside.draft.isEmpty)
    #expect(agent.aside.quote == nil)
    #expect(agent.questions.first?.text == "Why?")
    #expect(agent.questions.first?.quote?.excerpt == "passage")
    #expect(!agent.aside.canSend)
    agent.answers.last?.yield(.started(processIdentifier: 42))
    agent.answers.last?.yield(.answer("Be"))
    await agent.finish(with: "Because")
    #expect(agent.aside.messages.map(\.text) == ["Why?", "Because"])
    #expect(agent.processes == [42, nil])
  }

  @Test("The next question carries the exchanges before it")
  func earlier() async {
    let agent = Agent()
    await agent.ask("One?")
    await agent.finish(with: "1")
    await agent.ask("Two?")
    #expect(
      agent.questions.last?.earlier == [AsidePrompt.Exchange(question: "One?", answer: "1")])
  }

  @Test("An answer out of sight is marked until it is seen; one on screen is not")
  func unseen() async {
    let agent = Agent()
    await agent.ask("One?")
    await agent.finish(with: "1")
    #expect(agent.aside.hasUnseenAnswer)
    agent.aside.seen()
    #expect(!agent.aside.hasUnseenAnswer)
    agent.aside.isOnScreen = { true }
    await agent.ask("Two?")
    await agent.finish(with: "2")
    #expect(!agent.aside.hasUnseenAnswer)
  }

  @Test("Erasing stops the answer, empties everything, and drops what comes late")
  func erase() async {
    let agent = Agent()
    await agent.ask("One?")
    agent.aside.draft = "Two?"
    agent.answers.last?.yield(.started(processIdentifier: 42))
    while agent.processes.isEmpty { await Task.yield() }
    agent.aside.erase()
    agent.answers.last?.yield(.answer("late"))
    agent.answers.last?.finish()
    for _ in 0..<50 { await Task.yield() }
    #expect(agent.aside.messages.isEmpty)
    #expect(agent.aside.draft.isEmpty)
    #expect(!agent.aside.exists)
    #expect(!agent.aside.hasUnseenAnswer)
    #expect(agent.processes == [42, nil])
  }

  @Test("A failure keeps the question, which can be asked again")
  func retry() async {
    let agent = Agent()
    await agent.ask("One?")
    agent.answers.last?.yield(.answer("half"))
    agent.answers.last?.finish(throwing: AsideError.failed("Quota reached"))
    while agent.aside.isAnswering { await Task.yield() }
    #expect(agent.aside.failure == "Quota reached")
    agent.aside.retry()
    while agent.answers.count < 2 { await Task.yield() }
    await agent.finish(with: "whole")
    #expect(agent.aside.messages.map(\.text) == ["One?", "whole"])
    #expect(agent.aside.failure == nil)
    #expect(agent.questions.last?.earlier == [])
  }

  @Test("An answer without a word can be asked again")
  func silent() async {
    let agent = Agent()
    await agent.ask("One?")
    agent.answers.last?.yield(.finished)
    agent.answers.last?.finish()
    while agent.aside.isAnswering { await Task.yield() }
    #expect(agent.aside.failure != nil)
  }

  @Test("Stopping keeps the answer so far")
  func stop() async {
    let agent = Agent()
    await agent.ask("One?")
    agent.answers.last?.yield(.answer("half"))
    while agent.aside.messages.count < 2 { await Task.yield() }
    agent.aside.stop()
    #expect(!agent.aside.isAnswering)
    #expect(agent.aside.messages.map(\.text) == ["One?", "half"])
    #expect(agent.aside.failure == nil)
  }
}
