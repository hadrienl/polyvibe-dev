import Foundation

/// The model an agent's asides are answered on. Each question reads the whole conversation anew,
/// on whatever answers it: the least expensive model unless the user chose another.
public enum AsideModelChoice: Hashable, Sendable {
  /// The least expensive model the agent has: see `AsideProviding.leastExpensiveAsideModelID`.
  case leastExpensive
  /// The session's own model, at its effort.
  case session
  case model(String)
}

/// The model of the asides, agent by agent. Read when a question is asked.
@MainActor
public protocol AsidePreferences: AnyObject {
  func model(for provider: AgentProviderID) -> AsideModelChoice
  func setModel(_ choice: AsideModelChoice, for provider: AgentProviderID)
}

/// Kept for this run only. What a workspace assembled without the system around it uses.
@MainActor
public final class InMemoryAsidePreferences: AsidePreferences {
  private var choices: [AgentProviderID: AsideModelChoice]

  public init(choices: [AgentProviderID: AsideModelChoice] = [:]) {
    self.choices = choices
  }

  public func model(for provider: AgentProviderID) -> AsideModelChoice {
    choices[provider] ?? .leastExpensive
  }

  public func setModel(_ choice: AsideModelChoice, for provider: AgentProviderID) {
    choices[provider] = choice
  }
}
