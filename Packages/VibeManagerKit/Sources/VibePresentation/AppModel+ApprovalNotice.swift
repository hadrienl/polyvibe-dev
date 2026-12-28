import VibeApplication
import VibeDomain

/// A session keeps the approval mode its agent was started with (#915), after `/new` too. One
/// started in Auto that is no longer to be says so, and offers the restart that applies the
/// choice; nothing restarts by itself.
extension AppModel {
  /// The approval mode chosen for the session's agent, `nil` for its CLI's own setting.
  private func chosenApprovalMode(of provider: AgentProviderID) -> AgentApprovalMode? {
    guard let endpoint = EndpointID(providerID: provider.rawValue) else {
      return approvalMode(for: provider)
    }
    // An endpoint has its own; one that is gone is taken for the strictest.
    return endpoints?.endpoints.first { $0.id == endpoint }?.codexApprovalMode ?? .manual
  }

  /// Whether the session's agent runs in Auto, started so, when Auto is not what is chosen now.
  /// The other way round nothing is said: the session is stricter than the choice.
  func keepsAutoAgainstChoice(_ id: SessionID) -> Bool {
    guard let launcher, launcher.launchApprovals[id] == .automatic, launcher.isRunning(id),
      let provider = agentProvider(of: id)
    else { return false }
    return chosenApprovalMode(of: provider) != .autoReview
  }

  public func approvalNotice(for id: SessionID) -> ConversationApprovalNotice? {
    guard let provider = agentProvider(of: id) else { return nil }
    let name = agentDescriptors.first { $0.id == provider }?.displayName ?? provider.rawValue
    if keepsAutoAgainstChoice(id), !closedApprovalNotices.contains(id) {
      return ConversationApprovalNotice(
        agentName: name, canRestart: canRestartInPlace(id),
        isPending: pendingApprovalRestarts.contains(id))
    }
    guard let launcher, launcher.sessionsWithoutUserLimits.contains(id), launcher.isRunning(id)
    else { return nil }
    return ConversationApprovalNotice(
      reason: .losesUserLimits, agentName: name, canRestart: false, isPending: false)
  }

  /// Restarts the agent in the mode chosen, its conversation resumed, as soon as it is done.
  public func restartForApproval(_ id: SessionID) {
    guard keepsAutoAgainstChoice(id), canRestartInPlace(id) else { return }
    pendingApprovalRestarts.insert(id)
    Task { await restartForUpdateIfReady(id) }
  }

  /// Puts the notice away until another mode is chosen, and drops the restart waiting.
  public func closeApprovalNotice(_ id: SessionID) {
    if approvalNotice(for: id)?.reason == .losesUserLimits {
      launcher?.sessionsWithoutUserLimits.remove(id)
      return
    }
    pendingApprovalRestarts.remove(id)
    closedApprovalNotices.insert(id)
  }
}
