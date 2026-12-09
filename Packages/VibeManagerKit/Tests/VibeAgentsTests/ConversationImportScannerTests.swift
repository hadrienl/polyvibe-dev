import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

@Suite("Resuming a conversation on a copy (#693)")
struct ConversationCopyArgumentTests {
  private static let assigned = UUID(uuidString: "3f2b6c1e-8a4d-4f7b-9c2e-5d1a7b3c9e04")!
  private static let source = "0d6f3a8e-1c2b-4e5f-9a7b-3c4d5e6f7a8b"

  @Test("Claude Code forks the conversation under an identifier named up front")
  func claude() throws {
    let arguments = try ClaudeCodeArgumentBuilder(makeIdentifier: { Self.assigned }).arguments(
      for: AgentLaunchRequest(workingDirectoryPath: "/tmp/app", resume: .copy(Self.source)),
      promptDelivery: .none, descriptor: ClaudeCodeAgentProvider.descriptor)
    #expect(
      arguments == [
        "--resume", Self.source, "--fork-session", "--session-id",
        Self.assigned.uuidString.lowercased(),
      ])
    // The capture stores the copy's identifier, never the original's.
    #expect(
      ClaudeCodeArgumentBuilder.assignedSessionIdentifier(in: arguments)
        == Self.assigned.uuidString.lowercased())
  }

  @Test("Codex forks the rollout, and its new identifier is captured as a new conversation's")
  func codex() throws {
    let arguments = try CodexArgumentBuilder().arguments(
      for: AgentLaunchRequest(workingDirectoryPath: "/tmp/app", resume: .copy(Self.source)),
      promptDelivery: .none, descriptor: CodexAgentProvider.descriptor)
    #expect(arguments == ["fork", "-C", "/tmp/app", "--", Self.source])
    #expect(CodexArgumentBuilder.resumedIdentifier(in: arguments) == nil)
  }

  @Test("agy, which cannot copy a conversation, refuses rather than resume it in place")
  func antigravity() throws {
    #expect(throws: AgentLaunchError.resumeUnsupported) {
      _ = try AntigravityArgumentBuilder().arguments(
        for: AgentLaunchRequest(workingDirectoryPath: "/tmp", resume: .copy(Self.source)),
        promptDelivery: .none, descriptor: AntigravityAgentProvider.descriptor)
    }
  }
}

@Suite("Finding the conversations to import (#693)")
struct ConversationImportScannerTests {
  private let root: URL
  private let project: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
    project = root.appendingPathComponent("work/app", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  }

  private func write(_ lines: [[String: Any]], to file: URL, modified: Date = Date()) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let text = try lines.map {
      String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self)
    }.joined(separator: "\n")
    try Data((text + "\n").utf8).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
  }

  private func claudeLine(
    _ type: String, _ content: Any, cwd: String? = nil, entrypoint: String = "cli",
    extra: [String: Any] = [:]
  ) -> [String: Any] {
    var line: [String: Any] = [
      "type": type, "message": ["role": type, "content": content],
      "cwd": cwd ?? project.path, "entrypoint": entrypoint,
      "timestamp": "2026-12-01T10:00:00.000Z",
    ]
    line.merge(extra) { $1 }
    return line
  }

  private var claudeProjects: URL { root.appendingPathComponent("claude/projects") }
  private var codexSessions: URL { root.appendingPathComponent("codex/sessions") }

  private func scanner(running: [RunningAgent] = []) -> ConversationImportScanner {
    let claude = claudeProjects
    let codex = codexSessions
    return ConversationImportScanner(
      sources: {
        [
          .init(format: .claudeCode, folder: claude, providerID: "claude-code"),
          .init(format: .codex, folder: codex, providerID: "codex"),
        ]
      },
      processes: StubRunning(agents: running))
  }

  private func claudeFile(_ id: String) -> URL {
    claudeProjects.appendingPathComponent("-work-app/\(id).jsonl")
  }

  @Test("A Claude Code conversation is offered with its title, folder and last message")
  func claudeConversation() async throws {
    let id = UUID().uuidString.lowercased()
    try write(
      [
        claudeLine("user", "Fix the webhook signature"),
        claudeLine("assistant", [["type": "text", "text": "Done, the tests pass."]]),
        ["type": "ai-title", "aiTitle": "Webhook signature fix", "sessionId": id],
      ], to: claudeFile(id))

    let found = await scanner().conversations(since: .distantPast, excluding: [])

    let conversation = try #require(found.first)
    #expect(found.count == 1)
    #expect(conversation.identifier == id)
    #expect(conversation.providerID == "claude-code")
    #expect(conversation.folderPath == project.path)
    #expect(conversation.title == "Webhook signature fix")
    #expect(conversation.lastMessage == .init(author: .agent, text: "Done, the tests pass."))
    #expect(!conversation.isOpenElsewhere)
  }

  @Test("Headless runs, sub-agents, plumbing only, old, gone folders and known ones are left out")
  func leftOut() async throws {
    let headless = UUID().uuidString.lowercased()
    try write([claudeLine("user", "Summarise", entrypoint: "sdk-cli")], to: claudeFile(headless))
    let plumbing = UUID().uuidString.lowercased()
    try write(
      [claudeLine("user", "<local-command-stdout>ok</local-command-stdout>")],
      to: claudeFile(plumbing))
    let old = UUID().uuidString.lowercased()
    try write(
      [claudeLine("user", "Old work")], to: claudeFile(old),
      modified: Date(timeIntervalSinceNow: -30 * 86400))
    let gone = UUID().uuidString.lowercased()
    try write([claudeLine("user", "Elsewhere", cwd: "/no/such/folder")], to: claudeFile(gone))
    let known = UUID().uuidString.lowercased()
    try write([claudeLine("user", "Already a session")], to: claudeFile(known))
    let parent = UUID().uuidString.lowercased()
    try write(
      [claudeLine("user", "Sub-agent work")],
      to: claudeProjects.appendingPathComponent("-work-app/\(parent)/subagents/agent-1.jsonl"))

    let found = await scanner().conversations(
      since: Date(timeIntervalSinceNow: -14 * 86400), excluding: [known])

    #expect(found.isEmpty)
  }

  @Test("A Codex conversation is offered under the name Codex gave it, its context left out")
  func codexConversation() async throws {
    let id = "019e3ae2-b583-79a2-b3ed-b9324c3eee44"
    let file = codexSessions.appendingPathComponent(
      "2026/12/01/rollout-2026-12-01T10-00-00-\(id).jsonl")
    try write(
      [
        [
          "type": "session_meta", "timestamp": "2026-12-01T10:00:00.000Z",
          "payload": ["id": id, "cwd": project.path, "originator": "codex-tui", "source": "cli"],
        ],
        [
          "type": "response_item", "timestamp": "2026-12-01T10:00:01.000Z",
          "payload": [
            "type": "message", "role": "user",
            "content": [["type": "input_text", "text": "<environment_context>…"]],
          ],
        ],
        [
          "type": "response_item", "timestamp": "2026-12-01T10:00:02.000Z",
          "payload": [
            "type": "message", "role": "user",
            "content": [["type": "input_text", "text": "Migrate to Postgres 16"]],
          ],
        ],
      ], to: file)
    try Data(#"{"id":"\#(id)","thread_name":"Postgres 16"}"#.utf8 + [10])
      .write(to: root.appendingPathComponent("codex/session_index.jsonl"))
    let exec = "019e3ae2-0000-7000-8000-000000000000"
    try write(
      [
        [
          "type": "session_meta",
          "payload": [
            "id": exec, "cwd": project.path, "originator": "codex_exec", "source": "exec",
          ],
        ],
        [
          "type": "response_item",
          "payload": [
            "type": "message", "role": "user",
            "content": [["type": "input_text", "text": "Lint"]],
          ],
        ],
      ], to: codexSessions.appendingPathComponent("2026/12/01/rollout-x-\(exec).jsonl"))

    let found = await scanner().conversations(since: .distantPast, excluding: [])

    #expect(found.map(\.identifier) == [id])
    #expect(found.first?.title == "Postgres 16")
    #expect(found.first?.lastMessage == .init(author: .user, text: "Migrate to Postgres 16"))
  }

  @Test("A conversation still open in a terminal is marked, by its identifier or its folder")
  func openElsewhere() async throws {
    let newer = UUID().uuidString.lowercased()
    let older = UUID().uuidString.lowercased()
    try write([claudeLine("user", "Newer")], to: claudeFile(newer))
    try write(
      [claudeLine("user", "Older")], to: claudeFile(older),
      modified: Date(timeIntervalSinceNow: -3600))

    let byFolder = await scanner(running: [
      RunningAgent(providerID: "claude-code", arguments: ["claude"], workingDirectory: project.path)
    ]).conversations(since: .distantPast, excluding: [])
    #expect(byFolder.filter(\.isOpenElsewhere).map(\.identifier) == [newer])

    let byName = await scanner(running: [
      RunningAgent(
        providerID: "claude-code", arguments: ["claude", "--resume", older],
        workingDirectory: project.path)
    ]).conversations(since: .distantPast, excluding: [])
    #expect(byName.filter(\.isOpenElsewhere).map(\.identifier) == [older])

    let otherAgent = await scanner(running: [
      RunningAgent(providerID: "codex", arguments: ["codex"], workingDirectory: project.path)
    ]).conversations(since: .distantPast, excluding: [])
    #expect(otherAgent.allSatisfy { !$0.isOpenElsewhere })
  }

  @Test("A CLI that names a conversation not listed marks none, rather than its folder's latest")
  func namedButNotListed() async throws {
    let listed = UUID().uuidString.lowercased()
    try write([claudeLine("user", "Listed")], to: claudeFile(listed))
    let unlisted = UUID().uuidString.lowercased()

    for arguments in [
      ["claude", "--resume", unlisted], ["claude", "--resume=\(unlisted)"],
      ["codex", "resume", unlisted],
    ] {
      let found = await scanner(running: [
        RunningAgent(
          providerID: arguments[0] == "claude" ? "claude-code" : "codex", arguments: arguments,
          workingDirectory: project.path)
      ]).conversations(since: .distantPast, excluding: [])
      #expect(found.allSatisfy { !$0.isOpenElsewhere }, "\(arguments)")
    }

    let byFlagValue = await scanner(running: [
      RunningAgent(
        providerID: "claude-code", arguments: ["claude", "--resume=\(listed)"],
        workingDirectory: "/elsewhere")
    ]).conversations(since: .distantPast, excluding: [])
    #expect(byFlagValue.filter(\.isOpenElsewhere).map(\.identifier) == [listed])
  }

  @Test("A conversation started in the terminal stays offered once a script went on with it")
  func continuedHeadless() async throws {
    let id = UUID().uuidString.lowercased()
    try write(
      [
        claudeLine("user", "Started by hand"),
        claudeLine("user", "Then from a script", entrypoint: "sdk-cli"),
      ], to: claudeFile(id))

    let found = await scanner().conversations(since: .distantPast, excluding: [])

    #expect(found.map(\.identifier) == [id])
  }

  @Test("A Codex rollout whose first line is very long is still read")
  func longSessionMeta() async throws {
    let id = "019e3ae2-b583-79a2-b3ed-b9324c3eee45"
    let file = codexSessions.appendingPathComponent(
      "2026/12/01/rollout-2026-12-01T10-00-00-\(id).jsonl")
    let filler = String(repeating: "x", count: 300 * 1024)
    var lines: [[String: Any]] = [
      [
        "type": "session_meta", "timestamp": "2026-12-01T10:00:00.000Z",
        "payload": [
          "id": id, "cwd": project.path, "originator": "codex-tui", "source": "cli",
          "instructions": filler,
        ],
      ]
    ]
    // Past the head and the tail together, so that the file is sampled, not read whole.
    for index in 0..<12 {
      lines.append([
        "type": "response_item", "timestamp": "2026-12-01T10:00:00.000Z",
        "payload": [
          "type": "message", "role": index == 0 ? "user" : "assistant",
          "content": [["type": "input_text", "text": "Step \(index) " + filler.prefix(10_000)]],
        ],
      ])
    }
    try write(lines, to: file)

    let found = await scanner().conversations(since: .distantPast, excluding: [])

    #expect(found.map(\.identifier) == [id])
  }

  @Test("Servers an editor runs and scripted runs are not conversations open in a terminal")
  func interactive() {
    #expect(SystemRunningAgents.isInteractive(["claude"]))
    #expect(SystemRunningAgents.isInteractive(["claude", "--resume", "x"]))
    #expect(
      SystemRunningAgents.isInteractive(["node", "/lib/@openai/codex/bin/codex.js", "resume"]))
    #expect(!SystemRunningAgents.isInteractive(["codex", "app-server"]))
    #expect(!SystemRunningAgents.isInteractive(["claude", "mcp", "serve"]))
    #expect(!SystemRunningAgents.isInteractive(["claude", "-p", "hello"]))
    #expect(
      !SystemRunningAgents.isInteractive(["node", "/lib/@openai/codex/bin/codex.js", "exec"]))
    #expect(SystemRunningAgents.isInteractive(["claude", "fix the exec path"]))
  }

  @Test("Reading a conversation leaves its file exactly as it was")
  func readOnly() async throws {
    let id = UUID().uuidString.lowercased()
    let file = claudeFile(id)
    try write([claudeLine("user", "Keep me")], to: file)
    let before = try Data(contentsOf: file)
    let date =
      try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]
      as? Date

    _ = await scanner().conversations(since: .distantPast, excluding: [])

    #expect(try Data(contentsOf: file) == before)
    #expect(
      try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        == date)
  }

  @Test("A command line is recognised as Claude Code's or Codex's")
  func recognisesAgents() {
    #expect(SystemRunningAgents.agent(of: ["/Users/me/.local/bin/claude"]) == "claude-code")
    #expect(
      SystemRunningAgents.agent(of: ["node", "/opt/lib/node_modules/@openai/codex/bin/codex.js"])
        == "codex")
    #expect(SystemRunningAgents.agent(of: ["/usr/bin/vim", "claude.md"]) == nil)
    #if os(Windows)
      // Windows names a process by the file it runs, `.exe` included.
      #expect(
        SystemRunningAgents.agent(of: [#"C:\Users\me\.local\bin\claude.exe"#]) == "claude-code")
      #expect(SystemRunningAgents.agent(of: [#"C:\tools\Codex.EXE"#]) == "codex")
    #endif
  }

  @Test("A conversation running outside Polyvibe is found with its folder")
  func findsRunningAgent() async throws {
    // A `claude` that only waits, started by a shell that leaves it at once: its parent is no
    // longer this process, which would make it one of Polyvibe's own.
    let folder = root.appendingPathComponent("elsewhere", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let cli = folder.appendingPathComponent("claude")
    let pidFile = folder.appendingPathComponent("pid")
    try Data("#!/bin/sh\nsleep 60 &\necho \"$$ $!\" > '\(pidFile.path)'\nwait\n".utf8).write(
      to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "cd '\(folder.path)' && '\(cli.path)' >/dev/null 2>&1 </dev/null &"]
    // Not waited for: outside Apple's platforms, Foundation learns that a child ended when a socket
    // it gave it closes, and the `claude` left behind holds it until it is killed below.
    try shell.run()
    defer {
      // The script and its `sleep`.
      let text = (try? String(contentsOf: pidFile, encoding: .utf8)) ?? ""
      for pid in text.split(whereSeparator: \.isWhitespace).compactMap({ Int32($0) }) {
        #if !os(Windows)
          _ = kill(pid, SIGKILL)
        #endif
      }
    }

    // Bounded generously: the other tests run beside this one, and Linux took 4.7 s under them.
    // The script's numbers are awaited too, so that it is never left running.
    var found: RunningAgent?
    var written: Bool {
      ((try? String(contentsOf: pidFile, encoding: .utf8)) ?? "").contains(" ")
    }
    for _ in 0..<300 where found == nil || !written {
      found = SystemRunningAgents().runningAgents().first { $0.arguments.contains(cli.path) }
      if found == nil || !written { try await Task.sleep(nanoseconds: 100_000_000) }
    }

    let agent = try #require(found)
    #expect(agent.providerID == "claude-code")
    // The Mac names the temporary folder through `/private`.
    #expect(
      agent.workingDirectory.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        == folder.resolvingSymlinksInPath().path)
  }

  @Test("A long text is cut on a word")
  func oneLine() {
    #expect(ConversationImportScanner.oneLine("a  b\nc", limit: 10) == "a b c")
    #expect(ConversationImportScanner.oneLine("alpha beta gamma", limit: 12) == "alpha beta…")
  }
}

private struct StubRunning: RunningAgentListing {
  let agents: [RunningAgent]
  func runningAgents() -> [RunningAgent] { agents }
}
