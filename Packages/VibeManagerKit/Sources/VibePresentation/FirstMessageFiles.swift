import Foundation
import VibeApplication
import VibeDomain

/// The first messages still to be typed, on disk (#505): written and removed at once, or in order
/// away from the main thread when Windows refuses because another program holds the file (#855).
@MainActor
final class FirstMessageFiles {
  private let diagnostics: Diagnostics
  private var pending: [SessionID: (token: UUID, task: Task<Void, Never>)] = [:]

  init(diagnostics: Diagnostics) {
    self.diagnostics = diagnostics
  }

  /// Keeps a message on disk. When it cannot be, it is typed all the same, and lost only if the
  /// application quits before: the log says so. `typed`, it is not to be typed again.
  func keep(
    _ message: String, for id: SessionID, typed: Bool = false, in store: FirstMessageStore?
  ) {
    guard let store else { return }
    perform(
      for: id, failing: "session.firstMessageNotKept",
      { try store.save(message, for: id, typed: typed) },
      again: { try await store.saveAgain(message, for: id, typed: typed) })
  }

  /// Takes the message off the disk: left there, it would be typed again.
  func forget(_ id: SessionID, in store: FirstMessageStore?) {
    guard let store else { return }
    perform(
      for: id, failing: "session.firstMessageNotRemoved",
      { try store.remove(for: id) },
      again: { try await store.removeAgain(for: id) })
  }

  /// Once nothing more is to be written for this session.
  func settled(_ id: SessionID) async {
    while let task = pending[id]?.task { await task.value }
  }

  private func perform(
    for id: SessionID, failing event: StaticString, _ operation: () throws -> Void,
    again: @escaping @MainActor () async throws -> Void
  ) {
    // Behind what is still waiting, if anything is.
    if pending[id] == nil {
      do {
        return try operation()
      } catch let error where FileReplacement.isHeld(error) {
        // Waited for below.
      } catch {
        return record(event, id, error)
      }
    }
    let previous = pending[id]?.task
    let token = UUID()
    let task = Task {
      await previous?.value
      do {
        try await again()
      } catch {
        record(event, id, error)
      }
      if pending[id]?.token == token { pending[id] = nil }
    }
    pending[id] = (token, task)
  }

  private func record(_ event: StaticString, _ id: SessionID, _ error: any Error) {
    var fields: [(name: StaticString, value: DiagnosticValue)] = [
      ("session", diagnostics.pseudonym(id))
    ]
    if let code = DiagnosticValue.posixCode(of: error) { fields.append(("errno", code)) }
    if let code = DiagnosticValue.win32Code(of: error) { fields.append(("win32", code)) }
    diagnostics.log.record(DiagnosticEvent(.session, .error, event, fields: fields))
  }
}
