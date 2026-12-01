import Foundation
import Testing
import VibeDomain

@testable import VibeUI

@Suite("Session state toasts")
struct SessionToastStateTests {
  private func notice(
    _ state: SessionToastState, _ session: WorkSession?, draft: Bool = false,
    restart: SessionID? = nil, switching: SessionID? = nil, action: SessionID? = nil
  ) -> WorkSession? {
    state.notice(
      for: session, isPresentingDraft: draft,
      restartFailureSession: restart, switchFailureSession: switching, actionFailureSession: action)
  }

  @Test("Closed and archived sessions have a toast; a running session and a draft do not")
  func states() {
    let state = SessionToastState()
    let closed = WorkSession(name: "Closed")
    let archived = WorkSession(name: "Archived", status: .archived)
    #expect(notice(state, closed)?.id == closed.id)
    #expect(notice(state, archived)?.id == archived.id)
    #expect(notice(state, WorkSession(name: "Running", status: .active)) == nil)
    #expect(notice(state, closed, draft: true) == nil)
    #expect(notice(state, nil) == nil)
  }

  @Test("An error for this session replaces its state toast; another session's error does not")
  func noDuplicate() {
    let state = SessionToastState()
    let session = WorkSession(name: "Missing folder")
    #expect(notice(state, session, restart: session.id) == nil)
    #expect(notice(state, session, switching: session.id) == nil)
    #expect(notice(state, session, action: session.id) == nil)
    #expect(notice(state, session, restart: SessionID())?.id == session.id)
  }

  @Test("Dismissing two sessions remembers both, across navigation")
  func remembersEachSession() {
    var state = SessionToastState()
    let first = WorkSession(name: "First")
    let second = WorkSession(name: "Second")
    state.dismiss(first)
    #expect(notice(state, second)?.id == second.id)
    state.dismiss(second)
    #expect(notice(state, first) == nil)
    #expect(notice(state, second) == nil)
  }

  @Test("Renaming a closed session does not redisplay its dismissed state")
  func renameIsNotAnotherClosure() {
    let date = Date(timeIntervalSince1970: 1_000)
    let session = WorkSession(name: "A", createdAt: date, updatedAt: date, closedAt: date)
    var state = SessionToastState()
    state.dismiss(session)
    let renamed = WorkSession(
      id: session.id, name: "Renamed", createdAt: date,
      updatedAt: date.addingTimeInterval(60), closedAt: date)
    #expect(notice(state, renamed) == nil)
  }

  @Test("A later closure or archive is shown again after the old state was dismissed")
  func newLifecycle() {
    let date = Date(timeIntervalSince1970: 1_000)
    let session = WorkSession(name: "A", createdAt: date, updatedAt: date)
    var state = SessionToastState()
    state.dismiss(session)
    let later = WorkSession(
      id: session.id, name: "A", createdAt: date,
      updatedAt: date.addingTimeInterval(60), closedAt: date.addingTimeInterval(60))
    #expect(notice(state, later)?.id == session.id)
    let archived = WorkSession(
      id: session.id, name: "A", status: .archived, createdAt: date, updatedAt: date)
    #expect(notice(state, archived)?.id == session.id)
  }
}
