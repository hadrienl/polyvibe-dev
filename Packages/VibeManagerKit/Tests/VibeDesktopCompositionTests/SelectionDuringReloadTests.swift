import Testing
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// A session chosen while the list is read again, as when a launch ends just as the user goes
/// elsewhere: the reload must not take them back.
@MainActor
@Suite("The selection while the sessions are read again")
struct SelectionDuringReloadTests {
  private let first = WorkSession(name: "First", taskStatus: .doing)
  private let second = WorkSession(name: "Second", taskStatus: .doing)

  private func model(_ store: Store) -> AppModel {
    let themes = ConversationThemesModel(
      isFontInstalled: { _ in true }, fontsDidChange: {}, announce: { _ in })
    let conversations = ConversationWorkspace(
      themes: themes, makeModel: { ConversationModel(sessionID: $0, measureUnits: { _ in [] }) },
      releaseSaid: {})
    return AppModel(
      repository: store, conversations: conversations, platform: .desktop(DesktopHooks()))
  }

  @Test("A session chosen meanwhile stays chosen")
  func chosenMeanwhile() async {
    let store = Store([first, second])
    let model = model(store)
    await model.reload()
    model.select(first.id)

    await store.setOnNextRead { [second] in model.select(second.id) }
    await model.reload()

    #expect(model.selectedSessionID == second.id)
  }

  @Test("Nothing chosen meanwhile, or a session the store does not have: the selection stays")
  func notChosenMeanwhile() async {
    let store = Store([first, second])
    let model = model(store)
    await model.reload()
    model.select(second.id)
    await model.reload()
    #expect(model.selectedSessionID == second.id)

    await store.setOnNextRead { [first] in model.select(first.id) }
    await store.remove(first.id)
    await model.reload()
    #expect(model.selectedSessionID == second.id)
  }
}

private actor Store: SessionRepository {
  private var stored: [WorkSession]
  private var onNextRead: (@MainActor @Sendable () -> Void)?

  init(_ sessions: [WorkSession]) { stored = sessions }

  func setOnNextRead(_ action: @escaping @MainActor @Sendable () -> Void) { onNextRead = action }
  func remove(_ id: SessionID) { stored.removeAll { $0.id == id } }

  func sessions() async -> [WorkSession] {
    if let action = onNextRead {
      onNextRead = nil
      await action()
    }
    return stored
  }

  func session(id: SessionID) -> WorkSession? { stored.first { $0.id == id } }
  func save(_ session: WorkSession) {
    stored.removeAll { $0.id == session.id }
    stored.append(session)
  }
}
