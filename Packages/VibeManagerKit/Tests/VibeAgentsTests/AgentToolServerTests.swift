import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeAgents

@Suite("Handing the web view's tools to the CLIs")
struct AgentToolServerTests {
  private let server = AgentToolServer(
    name: "vibe-browser",
    executablePath: "/Applications/Polyvibe.app/Contents/MacOS/Polyvibe",
    arguments: ["--browser-bridge", "/var/folders/x/vibe-manager/ab/browser-v1.sock"])

  private func plan(_ arguments: [String]) -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: ClaudeCodeAgentProvider.id, executablePath: "/usr/local/bin/claude",
      arguments: arguments, environment: ["PATH": "/usr/bin"], workingDirectoryPath: "/tmp",
      promptDelivery: .argument)
  }

  @Test("Claude Code gets one --mcp-config and the server's tools allowed, before the prompt")
  func claude() throws {
    let provider = ClaudeCodeAgentProvider.make(environment: ["HOME": "/Users/a"])
    let result = provider.providingTools(
      [server], to: plan(["--session-id", "x", "--", "-prompt starting with a dash"]))
    let arguments = result.arguments
    #expect(Array(arguments.suffix(2)) == ["--", "-prompt starting with a dash"])
    let index = try #require(arguments.firstIndex(of: "--mcp-config"))
    let json = try #require(
      JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
    let servers = try #require(json["mcpServers"] as? [String: [String: Any]])
    let entry = try #require(servers["vibe-browser"])
    #expect(entry["command"] as? String == server.executablePath)
    #expect(entry["args"] as? [String] == server.arguments)
    #expect(entry["type"] as? String == "stdio")
    #expect(arguments.contains("--allowedTools"))
    #expect(arguments.contains("mcp__vibe-browser"))
    #expect(!arguments.contains("--strict-mcp-config"))
  }

  @Test("Codex gets its servers as TOML overrides, quoted by hand, before the prompt")
  func codex() {
    let quoted = AgentToolServer(
      name: "vibe-browser", executablePath: #"/tmp/a "b"\c"#, arguments: ["x\ny"])
    let options = CodexToolOptions.options(for: [quoted])
    #expect(
      options == [
        "-c", #"mcp_servers.vibe-browser.command="/tmp/a \"b\"\\c""#,
        "-c", #"mcp_servers.vibe-browser.args=["x\ny"]"#,
      ])
    let provider = CodexAgentProvider.make(environment: [:])
    let result = provider.providingTools([server], to: plan(["resume", "id", "--", "prompt"]))
    #expect(result.arguments.first == "resume")
    #expect(Array(result.arguments.suffix(2)) == ["--", "prompt"])
    #expect(result.arguments.filter { $0 == "-c" }.count == 2)
  }

  @Test("No server, no change")
  func nothing() {
    let original = plan(["--session-id", "x"])
    #expect(
      ClaudeCodeAgentProvider.make(environment: [:]).providingTools([], to: original) == original)
  }
}

@Suite("Giving a coordinator its tools and instructions (#352)")
@MainActor
struct CoordinatorLaunchTests {
  private let coordinationServer = AgentToolServer(
    name: "vibe-sessions", executablePath: "/Applications/Polyvibe.app/Contents/MacOS/Vibe",
    arguments: ["--browser-bridge", "/tmp/s.sock", "--server", "vibe-sessions"])

  private func plan(_ provider: AgentProviderID) -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: provider, executablePath: "/usr/local/bin/agent",
      arguments: ["--", "Handle the V2 tickets."], environment: ["PATH": "/usr/bin"],
      workingDirectoryPath: "/tmp", promptDelivery: .argument)
  }

  private let voiceServer = AgentToolServer(
    name: "vibe-voice", executablePath: "/Applications/Polyvibe.app/Contents/MacOS/Vibe",
    arguments: ["--browser-bridge", "/tmp/s.sock", "--server", "vibe-voice"])

  private func provide(
    _ session: WorkSession, provider: AgentProviderID, voice: Bool = false
  ) async -> AgentLaunchPlan {
    let registry = AgentProviderRegistry(providers: [
      ClaudeCodeAgentProvider.make(environment: [:]), CodexAgentProvider.make(environment: [:]),
    ])
    let tools = ProvideAgentTools(
      agents: registry, setup: { nil }, coordination: { [coordinationServer] in coordinationServer },
      voice: { [voiceServer] in voice ? voiceServer : nil })
    return await tools(plan(provider), for: session)
  }

  @Test("A child gets the voice, and no coordination tool (#777)")
  func childVoice() async {
    let result = await provide(
      WorkSession(name: "#351", coordination: .child(of: SessionID())),
      provider: ClaudeCodeAgentProvider.id, voice: true)
    #expect(result.arguments.contains("mcp__vibe-voice"))
    #expect(!result.arguments.contains("mcp__vibe-sessions"))
    #expect(result.arguments.filter { $0 == "--mcp-config" }.count == 1)
  }

  @Test("An ordinary session gets the voice beside the coordination tools (#777)")
  func ordinaryVoice() async {
    let result = await provide(
      WorkSession(name: "Alone"), provider: ClaudeCodeAgentProvider.id, voice: true)
    #expect(result.arguments.contains("mcp__vibe-voice"))
    #expect(result.arguments.contains("mcp__vibe-sessions"))
    #expect(result.arguments.filter { $0 == "--mcp-config" }.count == 1)
  }

  @Test("Claude Code's coordinator gets the server, its tools allowed, and the instructions")
  func claude() async throws {
    let result = await provide(
      WorkSession(name: "V2", coordination: .coordinator), provider: ClaudeCodeAgentProvider.id)
    let arguments = result.arguments
    #expect(arguments.contains("mcp__vibe-sessions"))
    let index = try #require(arguments.firstIndex(of: "--append-system-prompt"))
    #expect(arguments[index + 1] == CoordinatorInstructions.text)
    #expect(Array(arguments.suffix(2)) == ["--", "Handle the V2 tickets."])
  }

  @Test("A coordinator is given its open commitments back at each launch (#796)")
  func obligations() async throws {
    let registry = AgentProviderRegistry(providers: [ClaudeCodeAgentProvider.make(environment: [:])]
    )
    let destination = SessionID()
    let source = SessionID()
    var open = CoordinationObligation(
      destination: destination, source: source, commit: "6c7ae1d5",
      action: "Integrate in PR #233")
    open.validation = CoordinationBuildValidation(
      buildSHA: "6c7ae1d5", confirmation: "Validated on iPhone")
    var resolved = CoordinationObligation(
      destination: destination, source: nil, commit: nil, action: "Rebase PR #240")
    resolved.evidence = "Merged"
    let coordinator = WorkSession(name: "V2", coordination: .coordinator)
    let tools = ProvideAgentTools(
      agents: registry, setup: { nil },
      coordination: { [coordinationServer] in coordinationServer },
      obligations: { [open, resolved] in $0 == coordinator.id ? [open, resolved] : [] })
    let arguments = await tools(plan(ClaudeCodeAgentProvider.id), for: coordinator).arguments
    let index = try #require(arguments.firstIndex(of: "--append-system-prompt"))
    let instructions = arguments[index + 1]
    #expect(instructions.hasPrefix(CoordinatorInstructions.text))
    #expect(instructions.contains(open.id.uuidString))
    #expect(instructions.contains("6c7ae1d5"))
    #expect(instructions.contains("Validated on iPhone"))
    #expect(!instructions.contains("Rebase PR #240"))
    // A register that cannot be read is said, not taken for an empty one.
    struct Unreadable: Error {}
    let failing = ProvideAgentTools(
      agents: registry, setup: { nil },
      coordination: { [coordinationServer] in coordinationServer },
      obligations: { _ in throw Unreadable() })
    let told = await failing(plan(ClaudeCodeAgentProvider.id), for: coordinator).arguments
    let toldIndex = try #require(told.firstIndex(of: "--append-system-prompt"))
    #expect(told[toldIndex + 1].contains(CoordinatorInstructions.unreadableObligations))
    // A child is given none.
    let child = await tools(
      plan(ClaudeCodeAgentProvider.id),
      for: WorkSession(name: "#351", coordination: .child(of: coordinator.id)))
    #expect(!child.arguments.contains("--append-system-prompt"))
  }

  @Test("Codex's coordinator gets the server and developer instructions, as TOML")
  func codex() async {
    let result = await provide(
      WorkSession(name: "V2", coordination: .coordinator), provider: CodexAgentProvider.id)
    #expect(result.arguments.contains { $0.hasPrefix("mcp_servers.vibe-sessions.command=") })
    #expect(
      result.arguments.contains { $0.hasPrefix("developer_instructions=\"You are a coordinator") })
  }

  @Test(
    "An ordinary session gets the server, for the user to turn coordination on, but no instructions"
  )
  func ordinary() async {
    let result = await provide(WorkSession(name: "Alone"), provider: ClaudeCodeAgentProvider.id)
    #expect(result.arguments.contains("mcp__vibe-sessions"))
    #expect(!result.arguments.contains("--append-system-prompt"))
  }

  @Test("A child gets neither")
  func child() async {
    let result = await provide(
      WorkSession(name: "#351", coordination: .child(of: SessionID())),
      provider: ClaudeCodeAgentProvider.id)
    #expect(result.arguments == plan(ClaudeCodeAgentProvider.id).arguments)
  }

  @Test("A session kept without artifacts is started without the tool that publishes them")
  func withoutArtifacts() async throws {
    let child = WorkSession(
      name: "#351", coordination: .child(of: SessionID()), withoutArtifacts: true)
    let claude = await provide(child, provider: ClaudeCodeAgentProvider.id).arguments
    let index = try #require(claude.firstIndex(of: "--disallowedTools"))
    #expect(claude[index + 1] == "Artifact")
    // Before the prompt's `--`: the option takes values up to the next one.
    #expect(Array(claude.suffix(2)) == ["--", "Handle the V2 tickets."])
    // An agent without such a tool is started as it was.
    let codex = await provide(child, provider: CodexAgentProvider.id).arguments
    #expect(codex == plan(CodexAgentProvider.id).arguments)
    // Settings › Coordination: every child publishes them, from its next start.
    let registry = AgentProviderRegistry(providers: [ClaudeCodeAgentProvider.make(environment: [:])]
    )
    let every = ProvideAgentTools(
      agents: registry, setup: { nil }, everyChildPublishesArtifacts: { true })
    let given = await every(plan(ClaudeCodeAgentProvider.id), for: child).arguments
    #expect(!given.contains("--disallowedTools"))
  }

  @Test("A child is told where to create its worktrees, the coordinator too, in one instruction")
  func worktrees() async throws {
    let registry = AgentProviderRegistry(providers: [ClaudeCodeAgentProvider.make(environment: [:])]
    )
    let tools = ProvideAgentTools(
      agents: registry, setup: { nil },
      coordination: { [coordinationServer] in coordinationServer },
      worktrees: { WorktreeLocationSettings() })
    let child = await tools(
      plan(ClaudeCodeAgentProvider.id),
      for: WorkSession(name: "#351", coordination: .child(of: SessionID())))
    let childIndex = try #require(child.arguments.firstIndex(of: "--append-system-prompt"))
    #expect(child.arguments[childIndex + 1].contains("/.claude/worktrees/{branch}"))
    let coordinator = await tools(
      plan(ClaudeCodeAgentProvider.id), for: WorkSession(name: "V2", coordination: .coordinator))
    #expect(coordinator.arguments.filter { $0 == "--append-system-prompt" }.count == 1)
    let index = try #require(coordinator.arguments.firstIndex(of: "--append-system-prompt"))
    #expect(coordinator.arguments[index + 1].hasPrefix(CoordinatorInstructions.text))
    #expect(coordinator.arguments[index + 1].contains("{repo}/.claude/worktrees/{branch}"))
  }

  @Test("Codex keeps the developer instructions of the user's configuration, in front")
  func codexKeepsOwnInstructions() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try "model = \"x\"\ndeveloper_instructions = \"\"\"\nBe brief.\n\"\"\"\n[tools]\n".write(
      to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    var codexPlan = plan(CodexAgentProvider.id)
    codexPlan = codexPlan.adding(options: [], environment: ["CODEX_HOME": home.path])
    let result = CodexAgentProvider.make(environment: [:]).instructing(
      "Worktrees here.", to: codexPlan)
    #expect(
      result.arguments.contains("developer_instructions=\"Be brief.\\n\\n\\nWorktrees here.\""))
  }

  @Test("A configuration's developer instructions are read in each TOML form")
  func developerInstructionsForms() {
    #expect(
      CodexToolOptions.developerInstructions(in: "developer_instructions = \"a\\nb\"") == "a\nb")
    #expect(
      CodexToolOptions.developerInstructions(in: "developer_instructions='lit\\n'") == "lit\\n")
    #expect(
      CodexToolOptions.developerInstructions(in: "[x]\ndeveloper_instructions = \"no\"") == nil)
    #expect(CodexToolOptions.developerInstructions(in: "model = \"m\"") == nil)
  }
}
