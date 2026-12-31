import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeConversationDocument
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// The session's aside of Windows and Linux (#921), on the application composed for real, over the
/// sessions a Mac wrote, their agent the bundled one: it answers at once.
@MainActor
@Suite("The aside outside the Mac", .timeLimit(.minutes(2)))
struct AsidePaneTests {
  private struct Composed {
    let environment: DesktopEnvironment
    let data: URL
    let suite: String
    @MainActor var model: AppModel { environment.appModel }
    /// The one with a conversation, and an archived one.
    @MainActor var open: WorkSession? { model.sessions.first { $0.status != .archived } }
    @MainActor var archived: WorkSession? { model.sessions.first { $0.status == .archived } }

    @MainActor func cleanUp() async {
      await environment.shutdown(keepingAgentsRunning: false)
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  @MainActor
  private final class Log {
    var openings: [AsidePane.Opening?] = []
  }

  private static func compose() async throws -> Composed {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeAside-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures/mac-sessions.json")
    let sessions = try String(contentsOf: fixture, encoding: .utf8)
      .replacingOccurrences(of: #""providerID" : "claude""#, with: #""providerID" : "mock""#)
    try Data(sessions.utf8).write(to: data.appendingPathComponent("sessions.json"))
    let suite = "polyvibe-aside-tests-\(UUID().uuidString)"
    let variables = ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"]
    let provider = MockAgentProvider(environment: variables, behaviour: ["--hold"])
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: variables, hostLaunch: .none, providers: { _ in [provider] },
        defaultsSuite: suite))
    await environment.appModel.load()
    await environment.appModel.asides.refreshOffering()
    let composed = Composed(environment: environment, data: data, suite: suite)
    composed.model.select(try #require(composed.open).id)
    return composed
  }

  private static func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<500 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test("The button is filled while there is an aside, and marked by an answer out of sight")
  func button() async throws {
    let composed = try await Self.compose()
    let pane = AsidePane(model: composed.model)
    #expect(
      pane.button
        == AsidePane.Button(
          title: "Aside", tooltip: "Aside", spokenState: "", exists: false, hasNewAnswer: false,
          isEnabled: true))
    let log = Log()
    pane.onOpeningChanged { log.openings.append(pane.opening) }
    pane.toggle()
    let opening = try #require(pane.opening)
    #expect(!opening.isDetached && opening.takesKeyboard)
    let editing = pane.editing(for: opening)
    #expect(editing.contents.isEmpty && !editing.contents.canSend && !editing.contents.canErase)
    editing.draft = "Why?"
    #expect(editing.contents.canSend)
    // Put away before the answer comes.
    editing.send()
    #expect(editing.draft.isEmpty && editing.contents.isWaiting)
    pane.popoverClosed(opening)
    editing.end()
    #expect(log.openings == [opening, nil])
    #expect(await Self.eventually { pane.button.hasNewAnswer })
    #expect(pane.button.exists && pane.button.spokenState == "New answer")

    pane.toggle()
    let again = pane.editing(for: try #require(pane.opening))
    #expect(!pane.button.hasNewAnswer && pane.button.exists)
    again.erase()
    #expect(!pane.button.exists)
    await composed.cleanUp()
  }

  @Test("Its messages are a conversation of their own, without what is an agent's session's")
  func messages() async throws {
    let composed = try await Self.compose()
    let model = composed.model
    let pane = AsidePane(model: model)
    let id = try #require(composed.open).id
    let conversation = model.conversations.show(try #require(composed.open))
    #expect(pane.offersAside(id))
    conversation.offersAside = true
    conversation.asideAction(author: .agent, date: nil)?("First line\nSecond line")
    let opening = try #require(pane.opening)
    let editing = pane.editing(for: opening)
    #expect(editing.contents.title == "Aside · " + model.sessionName(for: id))
    #expect(editing.contents.quote?.excerpt == "First line Second line")
    #expect(editing.contents.quote?.title.hasPrefix("Replying to") == true)
    let reader = ConversationReader()
    reader.show(editing.messages)
    editing.draft = "Is it true?"
    editing.press()
    #expect(editing.contents.quote == nil)
    #expect(
      await Self.eventually { reader.shown.last?.text.contains("Mock aside on") == true })
    #expect(reader.shown.first?.text.contains("Is it true?") == true)
    #expect(reader.shown.allSatisfy { !$0.offersAside && $0.mark == nil && $0.canRun == nil })
    await composed.cleanUp()
  }

  @Test("Archived and brought back, the session's aside is a new one in the window left open")
  func released() async throws {
    let composed = try await Self.compose()
    let pane = AsidePane(model: composed.model)
    let id = try #require(composed.open).id
    pane.toggle()
    let editing = pane.editing(for: try #require(pane.opening))
    editing.draft = "Half a question"
    composed.model.asides.release(id)
    #expect(editing.draft.isEmpty)
    editing.draft = "Is it kept?"
    editing.send()
    #expect(await Self.eventually { editing.messages.blocks.count == 2 })
    #expect(composed.model.asides.existing(id)?.messages.count == 2)
    #expect(pane.button.exists)
    await composed.cleanUp()
  }

  @Test("Detached, it is kept there; its window closed, it goes back under its button")
  func placement() async throws {
    let composed = try await Self.compose()
    let pane = AsidePane(model: composed.model)
    pane.toggle()
    pane.detach()
    let detached = try #require(pane.opening)
    #expect(detached.isDetached)
    // The popover it left closes late: the window stays.
    pane.popoverClosed(
      AsidePane.Opening(
        id: UUID(), sessionID: detached.sessionID, isDetached: false, takesKeyboard: true))
    #expect(pane.opening == detached)
    pane.windowClosed(detached)
    #expect(pane.opening == nil)
    pane.toggle()
    #expect(pane.opening?.isDetached == false)
    await composed.cleanUp()
  }

  @Test("Without an aside to offer, the button says why and is not pressed")
  func unavailable() async throws {
    let composed = try await Self.compose()
    let pane = AsidePane(model: composed.model)
    let archived = try #require(composed.archived)
    composed.model.select(archived.id)
    #expect(pane.button.tooltip == "An archived session has no asides.")
    #expect(!pane.button.isEnabled)
    pane.toggle()
    #expect(pane.opening == nil)
    #expect(!pane.offersAside(archived.id) && !pane.offersAside(nil))
    await composed.cleanUp()
  }
}
