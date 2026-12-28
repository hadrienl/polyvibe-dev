import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// What the published Claude Code and Codex ask of their user, on Windows and Linux (#886): the
/// dialogs are the CLIs' own, drawn in the application's own terminal — ConPTY on Windows — and the
/// session's conversation must show each one and answer it. Only the model is a stand-in,
/// `Scripts/ci/stub-model-api.py`: no account, no secret. `Scripts/ci/agent-requests.py` starts it,
/// runs this suite, and says:
///
/// - `VIBE_REAL_AGENT_MODEL`: the stand-in's address;
/// - `VIBE_REAL_AGENT_FOLDER`: the folder the agents work in, where the stand-in has them write;
/// - `VIBE_REAL_AGENT_RECORD`: where the screens and the output of the agents are kept.
@MainActor
@Suite(
  "Requests of the published agents, in the conversation", .serialized,
  .enabled(if: ProcessInfo.processInfo.environment["VIBE_REAL_AGENT_MODEL"] != nil),
  .timeLimit(.minutes(4)))
struct RealAgentRequestTests {
  nonisolated static let agents = ["codex", "claude-code"]

  /// One session of one agent, whose first message has the model ask for `ask`.
  @MainActor
  private final class Run {
    let agent: String
    let name: String
    let root: URL
    let project: URL
    /// What the model was told of the user's answers.
    private let answers: URL
    let suite = "polyvibe-real-agents-\(UUID().uuidString)"
    let environment: DesktopEnvironment
    private(set) var id: SessionID?
    var model: AppModel { environment.appModel }
    var conversation: ConversationModel? {
      id.flatMap { model.conversations.existingModel(for: $0) }
    }

    /// `asksTrust`: the folder is not known to the agent, which asks about it before anything.
    init(_ agent: String, _ name: String, asksTrust: Bool = false, readOnly: Bool = false) throws {
      self.agent = agent
      self.name = name
      let process = ProcessInfo.processInfo.environment
      let manager = FileManager.default
      let address = try #require(process["VIBE_REAL_AGENT_MODEL"])
      project = URL(
        fileURLWithPath: try #require(process["VIBE_REAL_AGENT_FOLDER"]), isDirectory: true)
      answers = project.deletingLastPathComponent().appendingPathComponent("answers.json")
      try? manager.removeItem(at: project)
      try? manager.removeItem(at: answers)
      try manager.createDirectory(at: project, withIntermediateDirectories: true)
      root = manager.temporaryDirectory
        .appendingPathComponent("Vibe real \(UUID().uuidString.prefix(8))", isDirectory: true)
      let codex = root.appendingPathComponent("codex-home", isDirectory: true)
      let claude = root.appendingPathComponent("claude-home", isDirectory: true)
      for folder in [codex, claude] {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let native = Self.native(project)
      try Data(
        """
        model = "gpt-6-astra"
        model_provider = "stub"
        check_for_update_on_startup = false
        \(readOnly ? "sandbox_mode = \"read-only\"" : "")
        [features]
        default_mode_request_user_input = true
        [model_providers.stub]
        name = "stub"
        base_url = "\(address)/v1"
        wire_api = "responses"
        \(asksTrust ? "" : "[projects.'\(native)']\ntrust_level = \"trusted\"")
        """.utf8
      ).write(to: codex.appendingPathComponent("config.toml"))
      try Data(#"{"OPENAI_API_KEY":"stub-not-a-key"}"#.utf8)
        .write(to: codex.appendingPathComponent("auth.json"))
      if asksTrust, agent == "codex" {
        // Codex asks about a folder that brings settings of its own (0.179).
        let own = project.appendingPathComponent(".codex", isDirectory: true)
        try manager.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("model_reasoning_effort = \"low\"\n".utf8)
          .write(to: own.appendingPathComponent("config.toml"))
      }
      try JSONSerialization.data(withJSONObject: [
        // The mode the CLI asks in, whatever its default is for an account.
        "permissions": ["defaultMode": "default", "ask": ["Bash", "PowerShell", "Write"]],
        "env": [
          "ANTHROPIC_BASE_URL": address, "ANTHROPIC_AUTH_TOKEN": "stub-not-a-key",
          "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
        ],
      ]).write(to: claude.appendingPathComponent("settings.json"))
      var known: [String: Any] = [:]
      for path in Set([native, project.path]) {
        known[path] = ["hasTrustDialogAccepted": !asksTrust]
      }
      try JSONSerialization.data(withJSONObject: [
        "hasCompletedOnboarding": true, "theme": "dark", "projects": known,
      ]).write(to: claude.appendingPathComponent(".claude.json"))

      var variables = process
      variables["VIBE_DATA_DIRECTORY"] = root.appendingPathComponent("data").path
      variables["VIBE_TERMINAL_HOST"] = "off"
      variables["CODEX_HOME"] = Self.native(codex)
      variables["CLAUDE_CONFIG_DIR"] = Self.native(claude)
      environment = DesktopEnvironment(
        configuration: DesktopEnvironment.Configuration(
          environment: variables, hostLaunch: .none, defaultsSuite: suite,
          agentHelperExecutable: try Self.helper().path))
    }

    private static func native(_ url: URL) -> String {
      #if os(Windows)
        url.path.replacingOccurrences(of: "/", with: "\\")
      #else
        url.path
      #endif
    }

    /// The program the hooks run on Windows, as `Polyvibe.exe` does.
    private static func helper() throws -> URL {
      #if os(Windows)
        let name = "VibeStandInAgentFixture.exe"
      #else
        let name = "VibeStandInAgentFixture"
      #endif
      return try #require(Bundle.main.executableURL).deletingLastPathComponent()
        .appendingPathComponent(name)
    }

    func start(asking ask: String) async throws {
      await model.load()
      model.beginNewSession()
      #expect(await eventually { model.newSessionModel?.agents.isEmpty == false })
      let draft = try #require(model.newSessionModel)
      await draft.folderChosen(project.path)
      draft.draft.name = name
      draft.draft.initialPrompt = "stub-asks \(ask)"
      draft.draftChanged()
      if draft.draft.providerID != agent { await draft.select(agent: agent) }
      let form = NewSessionForm(draft, themes: model.conversations.themes)
      try #require(form.canSubmit, "\(form.status ?? "")")
      model.sendNewSession(launching: true)
      if agent == "codex" {
        #expect(await eventually { model.hookConsentRequest != nil })
        model.answerHookConsent(.approved)
      }
      #expect(await eventually { model.sessions.contains { $0.name == name } })
      id = model.sessions.first { $0.name == name }?.id
      let session = try #require(model.sessions.first { $0.id == id })
      #expect(await eventually { environment.launcher.isRunning(session.id) })
      _ = model.conversations.show(session)
    }

    /// What the agent's terminal shows.
    func screen() async -> String {
      guard let id else { return "" }
      return await environment.launcher.screen(of: id) ?? ""
    }

    /// The size the agent's terminal has now.
    func size() async -> TerminalSize? {
      guard let id else { return nil }
      return await environment.launcher.pane(for: id)?.session?.history().sizes.last?.size
    }

    var answered: String { (try? String(contentsOf: answers, encoding: .utf8)) ?? "" }

    func has(_ file: String) -> Bool {
      FileManager.default.fileExists(atPath: project.appendingPathComponent(file).path)
    }

    /// Keeps what the terminal and the hooks said, for a person to read and for the fixtures.
    func record(_ moment: String) async {
      guard let id, let folder = ProcessInfo.processInfo.environment["VIBE_REAL_AGENT_RECORD"]
      else { return }
      let screen = await screen()
      let output = await environment.launcher.pane(for: id)?.session?.history().bytes ?? []
      let state = model.activity(for: id)
      let summary = """
        \(agent) · \(name) · \(moment)
        activity: \(String(describing: state?.activity)), source: \(String(describing: state?.source))
        requests: \(state?.requests.map { "\($0)" }.joined(separator: "\n  ") ?? "none")
        conversation: \(String(describing: conversation?.request))
        \(screen)
        """
      print("RECORD " + summary)
      let base = URL(fileURLWithPath: folder, isDirectory: true)
        .appendingPathComponent("\(name)-\(moment)")
      try? FileManager.default.createDirectory(
        at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? Data(summary.utf8).write(to: base.appendingPathExtension("txt"))
      try? Data(output).write(to: base.appendingPathExtension("output"))
      let logs = root.appendingPathComponent("data/AgentActivity", isDirectory: true)
      let files =
        (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil))
        ?? []
      for file in files where file.lastPathComponent.contains(id.rawValue.uuidString) {
        let copy = base.appendingPathExtension("hooks-\(file.lastPathComponent)")
        try? FileManager.default.copyItem(at: file, to: copy)
      }
    }

    /// Keys typed in the agent's own terminal.
    func type(_ bytes: [UInt8]) async {
      guard let id else { return }
      await environment.launcher.pane(for: id)?.write(bytes)
    }

    /// Whether the sidebar shows the session as waiting for its user.
    var readsAsWaiting: Bool {
      guard let id, case .awaitingUser = model.shownActivity(for: id)?.activity else {
        return false
      }
      return true
    }

    func end() async {
      await environment.shutdown(keepingAgentsRunning: false)
      try? FileManager.default.removeItem(at: root)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  /// Runs `body`, then ends the agent whatever became of it: the next one works in its folder.
  private func using(_ run: Run, _ body: @MainActor () async throws -> Void) async throws {
    do {
      try await body()
    } catch {
      await run.end()
      throw error
    }
    await run.end()
  }

  /// Waits for the conversation to show a request that `matches`, and keeps what was on screen.
  private func shown(
    in run: Run, _ matches: @MainActor (ConversationRequest) -> Bool
  ) async throws -> ConversationRequest {
    let isShown = await eventually(.seconds(60)) {
      guard let request = run.conversation?.request else { return false }
      return matches(request)
    }
    await run.record("asked")
    #expect(isShown, "\(run.name): the conversation does not show what the agent asks")
    // Out of the macros, which would write the whole application down in the log.
    let (readsAsWaiting, request) = (run.readsAsWaiting, run.conversation?.request)
    #expect(readsAsWaiting, "\(run.name): the session does not read as waiting")
    return try #require(request)
  }

  @Test("A command is allowed, or refused, from the conversation", arguments: agents)
  func command(agent: String) async throws {
    for answer in [AgentAnswer.allowOnce, .deny] {
      let run = try Run(agent, "\(agent)-command-\(answer == .deny ? "refused" : "allowed")")
      try await using(run) {
        try await run.start(asking: "command")
        let request = try await shown(in: run) { !$0.answers.isEmpty }
        guard case .permission(let permission) = request.request.content else {
          Issue.record("\(run.name): \(request.request.content)")
          return
        }
        #expect(permission.subject?.contains("allowed.txt") == true)
        #expect(request.answers.isSuperset(of: [.allowOnce, .deny]))
        #expect(!run.has("allowed.txt"))
        run.conversation?.answer(answer)
        #expect(await eventually { run.conversation?.request == nil }, "\(run.name)")
        if answer == .allowOnce {
          #expect(await eventually { run.has("allowed.txt") }, "\(run.name): not allowed")
        } else {
          try await Task.sleep(for: .seconds(3))
          #expect(!run.has("allowed.txt"), "\(run.name): not refused")
        }
        await run.record("answered")
      }
    }
  }

  @Test("A command too long for its terminal is allowed from the conversation (#915)")
  func script() async throws {
    let run = try Run("codex", "codex-script")
    try await using(run) {
      try await run.start(asking: "script")
      let request = try await shown(in: run) { !$0.answers.isEmpty }
      guard case .permission(let permission) = request.request.content else {
        Issue.record("\(run.name): \(request.request.content)")
        return
      }
      #expect(permission.subject?.contains("line 40") == true)
      // Codex leaves the end of the command out: read so, it was never answered.
      #expect(await eventually { await run.screen().contains("lines]") }, "\(run.name): not cut")
      #expect(!run.has("allowed.txt"))
      let size = await run.size()
      run.conversation?.answer(.allowOnce)
      #expect(await eventually { run.has("allowed.txt") }, "\(run.name): not allowed")
      #expect(await eventually { run.conversation?.request == nil }, "\(run.name)")
      #expect(await eventually { await run.size() == size }, "\(run.name): not its size again")
      await run.record("answered")
    }
  }

  @Test("An edit is allowed from the conversation", arguments: agents)
  func edit(agent: String) async throws {
    let run = try Run(agent, "\(agent)-edit", readOnly: true)
    try await using(run) {
      try await run.start(asking: "edit")
      let request = try await shown(in: run) { !$0.answers.isEmpty }
      guard case .permission(let permission) = request.request.content else {
        Issue.record("\(run.name): \(request.request.content)")
        return
      }
      #expect(permission.subject?.contains("edited.txt") == true)
      #expect(!run.has("edited.txt"))
      run.conversation?.answer(.allowOnce)
      #expect(await eventually { run.has("edited.txt") }, "\(run.name): not allowed")
      #expect(await eventually { run.conversation?.request == nil }, "\(run.name)")
      await run.record("answered")
    }
  }

  @Test("A question shows its choices, and takes the one chosen", arguments: agents)
  func question(agent: String) async throws {
    let run = try Run(agent, "\(agent)-question")
    try await using(run) {
      try await run.start(asking: "question")
      let request = try await shown(in: run) {
        // Claude Code's is answered from here once its dialog is known drawn.
        $0.questions != nil && (agent == "codex" || !$0.answers.isEmpty)
      }
      let question = try #require(request.questions?.first)
      #expect(question.text == "Which color?")
      #expect(question.options.map(\.label) == ["Red", "Blue"])
      if agent == "codex" {
        // Codex's questions are answered in its terminal, on the Mac as well: a digit takes its choice.
        #expect(request.answers.isEmpty)
        #expect(await eventually { await run.screen().contains("2. Blue") })
        await run.type(Array("2".utf8))
        try await Task.sleep(for: .seconds(1))
        if run.conversation?.request != nil {
          await run.type([0x0D])
        }
      } else {
        #expect(request.answers.contains(.chooseOption))
        run.conversation?.choose(option: 1, ofQuestion: 0)
      }
      #expect(await eventually { run.conversation?.request == nil }, "\(run.name)")
      #expect(await eventually { run.answered.contains("Blue") }, "\(run.name)")
      #expect(!run.answered.contains("Red"), "\(run.name): \(run.answered)")
      await run.record("answered")
    }
  }

  @Test("The folder's trust is asked in the conversation as the agent starts", arguments: agents)
  func trust(agent: String) async throws {
    let run = try Run(agent, "\(agent)-trust", asksTrust: true)
    try await using(run) {
      try await run.start(asking: "nothing")
      let request = try await shown(in: run) {
        if case .inTerminal(let prompt) = $0.request.content {
          agent == "codex" || prompt.kind == .trust
        } else {
          false
        }
      }
      if agent == "codex" {
        // Its words are not read: the conversation says it waits, the terminal answers.
        #expect(request.answers.isEmpty)
        await run.type([0x0D])
      } else {
        #expect(request.answers == [.trustFolder])
        run.conversation?.answer(.trustFolder)
      }
      #expect(await eventually { run.conversation?.request == nil }, "\(run.name)")
      #expect(
        await eventually { await run.screen().contains("Hello from the stub model") }, "\(run.name)"
      )
      await run.record("answered")
      guard agent == "claude-code" else { return }
      // Its turn over, Claude Code 2.1.358 offers its auto mode in a menu no hook reports: said to
      // wait, answered by nobody but the user.
      let offer = try await shown(in: run) {
        if case .inTerminal(let prompt) = $0.request.content {
          prompt.kind == .other
        } else {
          false
        }
      }
      await run.record("offered")
      #expect(offer.answers.isEmpty)
      #expect(await run.screen().contains("auto mode"))
    }
  }
}

@MainActor
private func eventually(
  _ limit: Duration = .seconds(45), _ condition: @MainActor () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + limit
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(100))
  }
  return await condition()
}
