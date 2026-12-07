import Foundation
import VibeDomain

/// One question asked in an aside (#677): a conversation beside the session's, which knows all of
/// it, writes nothing to it, and leaves nothing behind.
public struct AsideRequest: Sendable {
  /// The session's own conversation, as its agent names it. Forked for this question: read as it
  /// is now, never written.
  public let conversationID: String
  /// Where the session's agent runs.
  public let workingDirectoryPath: String
  public let modelID: String?
  public let effort: String?
  /// What the agent is asked: see `AsidePrompt`.
  public let prompt: String
  /// The only folder the aside may write in.
  public let artifactsDirectory: URL
  /// The web view's tools, when the agents are given them.
  public let toolServers: [AgentToolServer]

  public init(
    conversationID: String, workingDirectoryPath: String, modelID: String?, effort: String?,
    prompt: String, artifactsDirectory: URL, toolServers: [AgentToolServer]
  ) {
    self.conversationID = conversationID
    self.workingDirectoryPath = workingDirectoryPath
    self.modelID = modelID
    self.effort = effort
    self.prompt = prompt
    self.artifactsDirectory = artifactsDirectory
    self.toolServers = toolServers
  }
}

/// What an aside's agent does, as it does it.
public enum AsideEvent: Hashable, Sendable {
  /// Its process: what speaks for the aside on the web view's channel.
  case started(processIdentifier: Int32)
  /// The answer so far, whole.
  case answer(String)
  /// It is done, and the answer is the last one told.
  case finished
}

public enum AsideError: Error, Hashable, Sendable {
  case unavailable(AgentAvailabilityState)
  case couldNotStart
  /// Its own words for what went wrong, when it gave some.
  case failed(String?)
}

/// Answers one question of an aside. Ending the stream early — the user stopped it, erased the
/// aside, closed the session — stops the process and its children.
public protocol AsideAnswering: Sendable {
  func answer(_ request: AsideRequest) -> AsyncThrowingStream<AsideEvent, any Error>
}

/// Implemented by the providers whose CLI can fork a conversation without writing it, and be held
/// to reading: the only agents whose sessions offer an aside.
public protocol AsideProviding: Sendable {
  func asideAnswerer() -> any AsideAnswering
  /// The least expensive model that can answer an aside of a session on `sessionModelID` — one
  /// that reads as long a conversation —, as the agent's CLI names it; `nil` when nothing tells,
  /// and the session's own model is kept.
  func leastExpensiveAsideModelID(prices: ModelPriceList?, sessionModelID: String?) async
    -> String?
}

extension AsideProviding {
  /// The model of `models` whose input costs the least — an aside is mostly read —, among those
  /// the list prices under the agent's name for them.
  public static func leastExpensive(
    of models: [AgentModel], prices: ModelPriceList?, providerID: String
  ) -> String? {
    guard let prices else { return nil }
    let priced = models.compactMap { model in
      prices.price(for: model.id, providerID: providerID).map { (id: model.id, price: $0) }
    }
    // The catalogue's order breaks a tie: the first listed.
    return priced.enumerated().min {
      ($0.element.price.input, $0.offset) < ($1.element.price.input, $1.offset)
    }?.element.id
  }
}
