import Foundation
import Observation
import VibeApplication

/// One session's aside (#677): its messages, what is being written, and the answer under way. It
/// lives as long as it is not erased, wherever it is shown, and is kept nowhere.
@MainActor
@Observable
public final class AsideConversation {
  public struct Message: Identifiable, Equatable {
    public enum Author: Equatable { case user, agent }

    public let id = UUID()
    public let author: Author
    public internal(set) var text: String
    /// The passage of the session a question is about.
    public var quote: ReplyQuote?
  }

  public private(set) var messages: [Message] = []
  public var draft = ""
  /// The passage the next question is about.
  public var quote: ReplyQuote?
  public private(set) var isAnswering = false
  /// Why the last question has no whole answer.
  public private(set) var failure: String?
  /// An answer that ended while the aside was out of sight.
  public private(set) var hasUnseenAnswer = false
  /// What the agent asked where the aside was opened from, told first to it.
  public var requestID: AgentRequestID?
  /// Bumped to give the field the keyboard.
  public private(set) var focusRequest = 0

  /// Asks the agent; `nil` in a workspace without any.
  @ObservationIgnored public var ask:
    ((AskAside.Question) async throws -> AsyncThrowingStream<AsideEvent, any Error>)?
  @ObservationIgnored public var isOnScreen: () -> Bool = { false }
  /// The process that answers, and then none.
  @ObservationIgnored public var processChanged: (Int32?) -> Void = { _ in }
  @ObservationIgnored private var answering: Task<Void, Never>?
  /// Which question is the current one: what comes late for another is dropped.
  @ObservationIgnored private var generation = 0

  public init() {
    // Starts empty.
  }

  /// Whether there is anything to erase: what fills the toolbar's icon.
  public var exists: Bool { !messages.isEmpty || isAnswering }

  public var canSend: Bool {
    !isAnswering && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func requestFocus() { focusRequest += 1 }

  public func seen() {
    if hasUnseenAnswer { hasUnseenAnswer = false }
  }

  public func send() {
    guard canSend else { return }
    let question = AskAside.Question(
      text: draft.trimmingCharacters(in: .whitespacesAndNewlines), quote: quote,
      earlier: exchanges)
    messages.append(Message(author: .user, text: question.text, quote: quote))
    draft = ""
    quote = nil
    answer(question)
  }

  /// Asks the last question again.
  public func retry() {
    guard !isAnswering, let index = messages.lastIndex(where: { $0.author == .user }) else {
      return
    }
    let asked = messages[index]
    messages.removeSubrange((index + 1)...)
    let earlier = Self.exchanges(in: messages[..<index])
    answer(AskAside.Question(text: asked.text, quote: asked.quote, earlier: earlier))
  }

  /// The answer so far stays.
  public func stop() {
    guard isAnswering else { return }
    end()
  }

  /// Stops the agent and forgets everything said and being written.
  public func erase() {
    end()
    messages = []
    draft = ""
    quote = nil
    requestID = nil
    failure = nil
    hasUnseenAnswer = false
  }

  private func end() {
    generation += 1
    answering?.cancel()
    answering = nil
    if isAnswering {
      isAnswering = false
      processChanged(nil)
    }
  }

  private func answer(_ question: AskAside.Question) {
    generation += 1
    let current = generation
    failure = nil
    isAnswering = true
    answering = Task { [weak self] in
      do {
        guard let stream = try await self?.ask?(question) else { throw AsideError.couldNotStart }
        for try await event in stream {
          guard let self, self.generation == current else { return }
          self.take(event)
        }
        self?.ended(current, failure: nil)
      } catch {
        self?.ended(current, failure: Self.message(for: error))
      }
    }
  }

  private func take(_ event: AsideEvent) {
    switch event {
    case .started(let processIdentifier): processChanged(processIdentifier)
    case .answer(let text):
      if messages.last?.author == .agent {
        messages[messages.count - 1].text = text
      } else {
        messages.append(Message(author: .agent, text: text))
      }
    case .finished: break
    }
  }

  private func ended(_ current: Int, failure: String?) {
    guard generation == current else { return }
    answering = nil
    isAnswering = false
    // Ended without a word: it can be asked again.
    let isSilent = messages.last?.author == .user
    self.failure = failure ?? (isSilent ? Self.message(for: AsideError.failed(nil)) : nil)
    processChanged(nil)
    if !isOnScreen() { hasUnseenAnswer = true }
  }

  private var exchanges: [AsidePrompt.Exchange] { Self.exchanges(in: messages[...]) }

  /// Each question with its answer; one without is left out.
  private static func exchanges(in messages: ArraySlice<Message>) -> [AsidePrompt.Exchange] {
    zip(messages, messages.dropFirst()).compactMap { question, answer in
      guard question.author == .user, answer.author == .agent else { return nil }
      let asked = question.quote.map { ReplyQuote.compose($0, message: question.text) }
      return AsidePrompt.Exchange(question: asked ?? question.text, answer: answer.text)
    }
  }

  private static func message(for error: any Error) -> String {
    switch error as? AsideError {
    case .unavailable(let state):
      return AgentLaunchError.unavailable(state).localizedDescription
    case .failed(let reason?): return reason
    case .failed(nil), .couldNotStart, nil:
      return String(localized: "The aside could not answer.", bundle: .module)
    }
  }
}
