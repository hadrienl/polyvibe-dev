import Foundation

/// The program the user chose for an agent, when the search does not find it (#880). Read by the
/// detection, off the main actor.
public protocol AgentExecutablePaths: Sendable {
  func path(for provider: AgentProviderID) -> String?
  /// `nil` goes back to the search.
  func setPath(_ path: String?, for provider: AgentProviderID)
}
