import Foundation
import VibeApplication

/// Answers at once: the application's scenarios, and a copy without any agent.
public struct MockAsideAnswerer: AsideAnswering {
  public func answer(_ request: AsideRequest) -> AsyncThrowingStream<AsideEvent, any Error> {
    AsyncThrowingStream { continuation in
      continuation.yield(.answer("Mock aside on \(request.conversationID)."))
      continuation.yield(.finished)
      continuation.finish()
    }
  }
}

extension MockAgentProvider: AsideProviding {
  public func asideAnswerer() -> any AsideAnswering { MockAsideAnswerer() }
  public func leastExpensiveAsideModelID(
    prices _: ModelPriceList?, sessionModelID _: String?
  ) async -> String? { nil }
}
