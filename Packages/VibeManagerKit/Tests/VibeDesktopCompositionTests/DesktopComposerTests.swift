import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDesktopComposition
import VibeDomain
import VibePresentation

@MainActor
@Suite("The desktop composer with the bundled agent", .timeLimit(.minutes(3)))
struct DesktopComposerTests {
  @Test func attachmentAndDraftAcrossLaunches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let workspace = root.appendingPathComponent("workspace")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = workspace.appendingPathComponent("attachment.txt")
    try Data("attachment".utf8).write(to: file)
    var variables = ProcessInfo.processInfo.environment
    variables.removeValue(forKey: "VIBE_AGENT_ACTIVITY_LOG")
    variables["VIBE_DATA_DIRECTORY"] = root.appendingPathComponent("data").path
    variables["VIBE_MOCK_TRANSCRIPT_DIRECTORY"] = root.appendingPathComponent("transcripts").path
    let suite = "polyvibe-composer-tests-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let provider = MockAgentProvider(environment: variables, behaviour: ["--hold"])
    let configuration = DesktopEnvironment.Configuration(
      environment: variables, hostLaunch: .none, providers: { _ in [provider] },
      defaultsSuite: suite)
    let environment = DesktopEnvironment(configuration: configuration)
    let app = environment.appModel
    await app.load()
    do {
      app.beginNewSession()
      let sheet = try #require(app.newSessionModel)
      await sheet.load()
      await sheet.refreshAgents(forceRefresh: false)
      await sheet.select(agent: "mock")
      sheet.draft.name = "Composer"
      sheet.draft.initialPrompt = "Start composer test"
      await sheet.folderChosen(workspace.path)
      let submitted = await sheet.submit()
      let made = try #require(submitted, "\(sheet.issues.map(\.message))")
      await app.complete(made)
      let session = made.session
      let composer = app.conversations.show(session)
      composer.setShown(true)
      try await wait { composer.composerState == .ready && !composer.commandIndex.isEmpty }
      composer.draft = "/comp"
      #expect(composer.insertSelectedCommand(onReturn: true))
      #expect(composer.draft == "/compact ")
      composer.draft = "read this file"
      composer.attach([file])
      try #require(await composer.send())
      let terminal = try #require(app.pane(for: session.id)?.session)
      try await wait {
        let output = String(decoding: await terminal.history().bytes, as: UTF8.self)
        return output.contains("echo: read this file") && output.contains("attachment.txt")
      }
      #expect(composer.draft.isEmpty)
      #expect(composer.attachments.isEmpty)
      let large = String(repeating: "あ", count: 100_000)
      #expect(!composer.acceptsInsertion(large))
      try await wait { !composer.attachments.isEmpty }
      let saved = try #require(composer.attachments.first)
      #expect(try String(contentsOf: saved, encoding: .utf8) == large)
      #expect(composer.draft.isEmpty)
      await environment.shutdown(keepingAgentsRunning: false)
      let reopened = DesktopEnvironment(configuration: configuration)
      await reopened.appModel.load()
      let restored = reopened.appModel.conversations.show(session)
      #expect(restored.draft.isEmpty)
      // Typed and not sent. Whether the agent is running again after the launch differs between
      // platforms (Linux starts it, and a send would go through); the field keeps what is left in
      // it either way. A refused send keeping its draft is ConversationUITests' case.
      restored.draft = "未送信 é"
      await reopened.shutdown(keepingAgentsRunning: false)
      let third = DesktopEnvironment(configuration: configuration)
      await third.appModel.load()
      #expect(third.appModel.conversations.show(session).draft == "未送信 é")
      await third.shutdown(keepingAgentsRunning: false)
    } catch {
      await environment.shutdown(keepingAgentsRunning: false)
      throw error
    }
  }

  private func wait(_ condition: () async -> Bool) async throws {
    let clock = ContinuousClock()
    // The bundled agent is a PowerShell script on Windows, slow to start on a busy machine.
    let deadline = clock.now + .seconds(60)
    while !(await condition()) {
      try #require(clock.now < deadline)
      try await Task.sleep(for: .milliseconds(50))
    }
  }
}
