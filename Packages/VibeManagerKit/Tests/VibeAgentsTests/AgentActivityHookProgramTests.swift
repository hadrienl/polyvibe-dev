import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// The activity hook run by the application's own binary (#505), against what the scripts write.
@Suite("The activity hook program")
struct AgentActivityHookProgramTests {
  private static let long = String(
    repeating: "x", count: 2 * AgentActivityHookCommand.payloadByteLimit)

  static let inputs: [String] = [
    "", "{}", "{\"tool_name\":\"Bash\"}\r\n",
    #"{"prompt":"<task-notification>\n<id>1"}"#, #"{"prompt":"what's the weather?"}"#,
    #"{"session_id":"s","tool_name":"Bash","tool_input":{"command":"echo \"tool_name\":\"x\" \\"},"tool_response":{"command":"no"}}"#,
    #"{"agent_id": "a", "agent_type":7,"error":"cut"#,
    #"{"last_assistant_message":"\#(long)","agent_id":"late","background_tasks":[{"id":"a1","type":"subagent","status":"running"},{"id":"b2","type":"shell","status":"running"},{"id":"d4","type":"subagent","status":"running","description":"é"}]}"#,
    #"{"background_tasks":[],"session_crons":[]}"#,
  ]

  private static var payloads: [(String, AgentActivityHookCommand.Payload)] {
    ClaudeCodeActivityHooks.hooks.map { ($0.event, $0.payload) }
      + CodexActivityHooks.hooks.map { ($0.event, $0.payload) }
  }

  @Test("What is kept of an input is one line, bounded, and only what the hook asks for")
  func kept() {
    func kept(_ input: String, _ payload: AgentActivityHookCommand.Payload) -> String {
      String(
        decoding: AgentActivityHookProgram.kept(of: Data(input.utf8), payload: payload),
        as: UTF8.self)
    }
    #expect(kept("{\"secret\":1}", .drop).isEmpty)
    #expect(kept("{\"a\":1}\r\n", .keep) == "{\"a\":1}")
    #expect(kept(Self.long, .keep).utf8.count == AgentActivityHookCommand.payloadByteLimit)
    let marker = ClaudeCodeActivityHooks.synthesizedPromptMarker
    #expect(kept(Self.inputs[3], .match(marker)) == marker)
    #expect(kept(Self.inputs[4], .match(marker)).isEmpty)
    #expect(
      kept(Self.inputs[5], .fields(["agent_id", "tool_name", "command"]))
        == #"{"tool_name":"Bash","command":"echo \"tool_name\":\"x\" \\"}"#)
    #expect(
      kept(Self.inputs[6], .fields(["agent_id", "agent_type", "error"])) == #"{"agent_id": "a"}"#)
    let tasks = AgentActivityHookCommand.Payload.captures(
      key: "background_tasks", pattern: ClaudeCodeActivityHooks.runningSubagentPattern)
    #expect(kept(Self.inputs[7], tasks) == #"{"background_tasks":["a1","d4"]}"#)
    #expect(kept(Self.inputs[8], tasks) == #"{"background_tasks":[]}"#)
    #expect(kept("{}", tasks).isEmpty)
  }

  #if !os(Windows)
    @Test("It writes what the scripts write, for every hook of both agents")
    func sameAsTheScripts() throws {
      for (event, payload) in Self.payloads {
        for input in Self.inputs {
          let log = try temporaryLog()
          _ = try runHook(
            AgentActivityHookCommand.command(event: event, payload: payload), input: input, log: log
          )
          let program = AgentActivityHookProgram.kept(of: Data(input.utf8), payload: payload)
          #expect(
            lines(of: log).first?.last == String(decoding: program, as: UTF8.self),
            "\(event): \(input.prefix(60))")
        }
      }
    }
  #endif

  @Test("Its lines are appended one after the other")
  func appends() throws {
    let log = try temporaryLog()
    let date = Date(timeIntervalSince1970: 12)
    for event in ["Stop", "SessionEnd"] {
      AgentActivityHookProgram.append(
        AgentActivityHookProgram.line(
          event: event, payload: .keep, input: Data("{}".utf8), date: date), to: log.path)
    }
    #expect(lines(of: log) == [["Stop", "12", "{}"], ["SessionEnd", "12", "{}"]])
  }

  private static let program = AgentActivityHookForm.program(
    #"C:\Program Files\Polyvibe\Polyvibe.exe"#)

  @Test("Claude Code starts the program without a shell; Codex's commands never name its path")
  func forms() throws {
    let settings = ClaudeCodeActivityHooks.settings(form: Self.program)
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
    let events = try #require(object["hooks"] as? [String: [[String: Any]]])
    let stop = try #require((events["Stop"]?.first?["hooks"] as? [[String: Any]])?.first)
    #expect(stop["command"] as? String == #"C:\Program Files\Polyvibe\Polyvibe.exe"#)
    #expect(stop["args"] as? [String] == ["--agent-hook", "claude", "Stop"])
    #expect(!settings.contains("/bin/sh"))

    let commands = CodexActivityHooks.commands(form: Self.program)
    #expect(commands.count == CodexActivityHooks.hooks.count)
    // Its words are fixed: Codex remembers its approval by them.
    #expect(commands.last == #"cmd.exe /d /s /c "call %VIBE_AGENT_HOOK% codex SessionEnd""#)
    #expect(
      Self.program.environment
        == [
          "VIBE_AGENT_HOOK": #""%VIBE_AGENT_HOOK_PATH%" --agent-hook"#,
          "VIBE_AGENT_HOOK_PATH": #"C:\Program Files\Polyvibe\Polyvibe.exe"#,
        ])
  }

  @Test("A Claude Code too old to start a program, or whose version is unknown, is given no hook")
  func oldClaudeCode() {
    let provider = ClaudeCodeAgentProvider.make(environment: ["HOME": "/Users/a"])
    func reported(_ version: AgentVersion?) -> [String] {
      provider.reportingActivity(
        AgentLaunchPlan(
          providerID: ClaudeCodeAgentProvider.id, executablePath: "claude", arguments: [],
          environment: [:], workingDirectoryPath: "/a", promptDelivery: .none, version: version),
        to: URL(fileURLWithPath: "/a/s.log"), form: Self.program
      ).arguments
    }
    #expect(reported(AgentVersion(major: 2, minor: 1, patch: 138)).isEmpty)
    #expect(reported(AgentVersion(major: 2, minor: 1, patch: 139)).first == "--settings")
    #expect(reported(nil).isEmpty)
  }
}
