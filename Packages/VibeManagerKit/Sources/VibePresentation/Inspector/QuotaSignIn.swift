import Foundation
import VibeApplication
import VibeDomain

/// Signing an account in again where its quota shows (#678): offered once it is signed out, as in
/// the settings.
@MainActor
package struct QuotaSignIn {
  package enum Step: Equatable {
    case offer
    case progress(AgentSignInProgress)
  }

  package let model: AppModel
  package let agent: AgentProviderID

  package init(model: AppModel, account: String) {
    self.model = model
    agent = AgentProviderID(account)
  }

  package func step(isSignedOut: Bool) -> Step? {
    switch model.signIns[agent] {
    // Under way, whatever the quota says meanwhile; or signed in, to an account the user may not
    // have meant: told with its quota.
    case .running?, .otherAccount?, .sameAccount?:
      return model.signIns[agent].map(Step.progress)
    case .failed(_, let at)? where isFailureCurrent(at):
      return model.signIns[agent].map(Step.progress)
    case .failed?, nil:
      // Not a key or a provider set outside the CLI, which a sign-in would replace (#419).
      guard isSignedOut, model.agentsSigningIn.contains(agent),
        model.signInRoutes[agent]?.route == .browser
      else { return nil }
      return .offer
    }
  }

  private func isFailureCurrent(_ at: Date) -> Bool {
    model.usage?.quotas.isSignInFailureCurrent(of: agent.rawValue, at: at) ?? true
  }

  /// The sign-in under way says it already, or why it failed.
  package nonisolated static func showsReason(_ reason: QuotaUnavailability, step: Step?) -> Bool {
    guard reason == .signedOut, case .progress(let progress)? = step else { return true }
    if case .failed(nil, _) = progress { return true }
    return false
  }
}
