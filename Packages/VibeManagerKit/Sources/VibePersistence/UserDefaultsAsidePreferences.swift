import Foundation
import VibeApplication

/// The model of each agent's asides, kept across launches, one key per agent.
///
/// A key never written reads as the least expensive model. A model is kept as `model:<id>`, so no
/// identifier is mistaken for one of the two other choices.
@MainActor
public final class UserDefaultsAsidePreferences: AsidePreferences {
  private static let session = "session"
  private static let modelPrefix = "model:"
  private let defaults: UserDefaults

  public init(suiteName: String? = nil) {
    defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  public func model(for provider: AgentProviderID) -> AsideModelChoice {
    guard let kept = defaults.string(forKey: key(provider)) else { return .leastExpensive }
    if kept == Self.session { return .session }
    guard kept.hasPrefix(Self.modelPrefix) else { return .leastExpensive }
    let id = String(kept.dropFirst(Self.modelPrefix.count))
    return id.isEmpty ? .leastExpensive : .model(id)
  }

  public func setModel(_ choice: AsideModelChoice, for provider: AgentProviderID) {
    switch choice {
    case .leastExpensive: defaults.removeObject(forKey: key(provider))
    case .session: defaults.set(Self.session, forKey: key(provider))
    case .model(let id): defaults.set(Self.modelPrefix + id, forKey: key(provider))
    }
  }

  private func key(_ provider: AgentProviderID) -> String {
    "aside.\(provider.rawValue).model.v1"
  }
}
