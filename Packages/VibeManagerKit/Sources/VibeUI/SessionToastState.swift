import Foundation
import VibeDomain

/// Dismissing an informational state belongs to this window and this lifecycle, not to the
/// session's persisted data. Remember each session independently, and surface a later closure.
struct SessionToastState {
  private struct Key: Equatable {
    let status: SessionStatus
    let changedAt: Date
  }

  private var dismissed: [SessionID: Key] = [:]

  func notice(
    for session: WorkSession?, isPresentingDraft: Bool,
    restartFailureSession: SessionID?, switchFailureSession: SessionID?,
    actionFailureSession: SessionID? = nil
  ) -> WorkSession? {
    guard !isPresentingDraft, let session,
      session.status == .closed || session.status == .archived,
      dismissed[session.id] != key(for: session),
      restartFailureSession != session.id, switchFailureSession != session.id,
      actionFailureSession != session.id
    else { return nil }
    return session
  }

  private func key(for session: WorkSession) -> Key {
    Key(
      status: session.status,
      changedAt: session.status == .archived
        ? (session.archivedAt ?? session.updatedAt)
        : (session.closedAt ?? session.startedAt ?? session.createdAt))
  }

  mutating func dismiss(_ session: WorkSession) {
    dismissed[session.id] = key(for: session)
  }
}
