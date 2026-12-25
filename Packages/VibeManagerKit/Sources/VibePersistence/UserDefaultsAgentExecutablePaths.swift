import Foundation
import VibeApplication

/// Opened at each access: `UserDefaults` is not `Sendable` everywhere, and is one store by name.
public struct UserDefaultsAgentExecutablePaths: AgentExecutablePaths {
  private let suiteName: String?

  public init(suiteName: String? = nil) {
    self.suiteName = suiteName
  }

  private var defaults: UserDefaults {
    suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  public func path(for provider: AgentProviderID) -> String? {
    defaults.string(forKey: key(provider)).flatMap { $0.isEmpty ? nil : $0 }
  }

  public func setPath(_ path: String?, for provider: AgentProviderID) {
    let defaults = defaults
    if let path {
      defaults.set(path, forKey: key(provider))
    } else {
      defaults.removeObject(forKey: key(provider))
    }
    defaults.synchronize()
  }

  private func key(_ provider: AgentProviderID) -> String {
    "agent.executablePath.\(provider.rawValue).v1"
  }
}
