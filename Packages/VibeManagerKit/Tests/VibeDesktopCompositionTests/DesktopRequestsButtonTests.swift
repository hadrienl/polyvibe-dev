import Foundation
import Testing
import VibeDomain

@testable import VibeApplication
@testable import VibeDesktopComposition
@testable import VibePresentation

/// The button of the requests that wait while the sidebar is folded (#922), on the application
/// composed for real, over sessions a Mac wrote.
@MainActor
@Suite("The requests' button of Windows and Linux")
struct DesktopRequestsButtonTests {
  private static func ask(_ command: String, in session: WorkSession, of model: AppModel) {
    let id = AgentRequestID(sessionID: session.id, key: command)
    var state = model.activities[session.id] ?? AgentActivityState(source: .structured)
    state.activity = .awaitingUser(.approval)
    state.requests.append(
      AgentRequest(
        id: id, receivedAt: Date(), kind: .approval,
        content: .permission(AgentToolPermission(tool: .shell, toolName: "Bash", subject: command)),
        reference: AgentToolReference(tool: "Bash", subject: command), isShown: true))
    model.activities[session.id] = state
    model.requestAnswering[id] = .fromPalette([.allowOnce, .deny])
    model.requestsDidChange()
  }

  @Test("Only while the sidebar is folded and requests of other sessions wait; it leads to them")
  func button() async throws {
    let data = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeRequestsButton-\(UUID().uuidString)", isDirectory: true)
    let suite = "polyvibe-requests-button-\(UUID().uuidString)"
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: data)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("VibePersistenceTests/Fixtures/mac-sessions.json")
    try FileManager.default.copyItem(at: fixture, to: data.appendingPathComponent("sessions.json"))
    let environment = DesktopEnvironment(
      configuration: DesktopEnvironment.Configuration(
        environment: ["VIBE_DATA_DIRECTORY": data.path, "VIBE_TERMINAL_HOST": "off"],
        hostLaunch: .none, providers: { _ in [] }, defaultsSuite: suite))
    let model = environment.appModel
    await model.load()
    model.select(nil)
    var button: RequestsButtonState { RequestsButtonState(model) }
    let session = try #require(model.sessions.first { $0.taskStatus != .archived })

    model.layout.setSidebarVisible(false)
    #expect(!button.isShown && button.title.isEmpty)
    Self.ask("make", in: session, of: model)
    Self.ask("ls", in: session, of: model)
    #expect(button.count == model.pendingRequests.count && button.count > 0)
    #expect(button.title == "Pending requests: \(button.count)")

    // The session on screen shows its own.
    model.select(session.id)
    #expect(!button.isShown)
    model.select(nil)
    #expect(button.isShown)

    let asked = model.requestPaletteFocusRequest
    model.focusRequestPalette()
    #expect(model.layout.columns.isSidebarVisible && !button.isShown)
    #expect(model.requestPaletteFocusRequest == asked + 1)

    model.layout.setSidebarVisible(false)
    #expect(button.isShown)
    model.activities[session.id]?.requests = []
    model.requestsDidChange()
    #expect(!button.isShown)
    await environment.shutdown(keepingAgentsRunning: false)
  }
}
