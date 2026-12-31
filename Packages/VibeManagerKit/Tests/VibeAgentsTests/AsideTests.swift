import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

#if os(Windows)
  import WinSDK
#endif

@Suite("Asides: the command lines and what they answer (#677)")
struct AsideCommandTests {
  private static func request(
    model: String? = nil, effort: String? = nil, servers: [AgentToolServer] = []
  ) -> AsideRequest {
    AsideRequest(
      conversationID: "conversation", workingDirectoryPath: "/tmp/project", modelID: model,
      effort: effort, prompt: "Why?", artifactsDirectory: URL(fileURLWithPath: "/tmp/asides/one"),
      toolServers: servers)
  }

  private static let webView = AgentToolServer(
    name: "vibe-browser", executablePath: "/tmp/bridge", arguments: ["/tmp/socket"])

  @Test("Claude Code forks the conversation, writes no transcript, and writes in its folder only")
  func claude() {
    let command = ClaudeCodeAsideCommand()
    let arguments = command.arguments(for: Self.request(model: "opus", effort: "high"))
    #expect(arguments.starts(with: ["-p", "--resume", "conversation", "--fork-session"]))
    for flag in ["--no-session-persistence", "--strict-mcp-config", "dontAsk"] {
      #expect(arguments.contains(flag))
    }
    #expect(arguments.contains(#"{"disableAllHooks":true}"#))
    #expect(arguments.contains("Read,Grep,Glob,Write,Edit,WebSearch"))
    #expect(arguments.contains("Edit(//tmp/asides/one/**)"))
    #expect(!arguments.contains("--mcp-config"))
    #expect(arguments.suffix(4) == ["--model", "opus", "--effort", "high"])
    #expect(command.workingDirectoryPath(for: Self.request()) == "/tmp/project")
    #expect(
      command.arguments(for: Self.request(servers: [Self.webView])).contains("--mcp-config"))
  }

  @Test("Codex forks without a rollout, and can write only where it runs, which is its folder")
  func codex() {
    let command = CodexAsideCommand()
    let arguments = command.arguments(for: Self.request(model: "gpt-6", servers: [Self.webView]))
    #expect(arguments.starts(with: ["exec", "fork", "--ephemeral"]))
    for setting in [
      "sandbox_mode=\"workspace-write\"", "approval_policy=\"never\"",
      "sandbox_workspace_write.network_access=false",
      "sandbox_workspace_write.writable_roots=[]",
      "mcp_servers.vibe-browser.default_tools_approval_mode=\"approve\"", "--ignore-user-config",
    ] {
      #expect(arguments.contains(setting))
    }
    #expect(arguments.suffix(2) == ["conversation", "-"])
    #expect(command.workingDirectoryPath(for: Self.request()) == "/tmp/asides/one")
  }

  private func read(_ lines: [String], with reader: any AsideOutputReading) -> [AsideOutput] {
    var reader = reader
    return lines.compactMap { reader.read(Data($0.utf8)) }
  }

  @Test("Claude Code's answer grows as it is streamed, and keeps what came before a tool")
  func claudeReading() {
    let outputs = read(
      [
        #"{"type":"system","subtype":"init"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Loo"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"king."}}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."}]}}"#,
        #"{"type":"assistant","parent_tool_use_id":"t","message":{"content":[{"type":"text","text":"sub"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read"}]}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Found"}}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Found"}"#,
      ], with: ClaudeCodeAsideReader())
    #expect(
      outputs == [
        .answer("Loo"), .answer("Looking."), .answer("Looking."), .answer("Looking.\n\nFound"),
        .finished,
      ])
  }

  @Test("Claude Code's answer follows the turn that tells a task the session left unfinished")
  func claudeReadingAfterAnUnfinishedTask() {
    let outputs = read(
      [
        #"{"type":"system","subtype":"task_notification","status":"stopped","reason":"unfinished_at_resume"}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"","num_turns":0,"origin":{"kind":"task-notification"}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Here."}]}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Here.","origin":null}"#,
      ], with: ClaudeCodeAsideReader())
    #expect(outputs == [.answer("Here."), .finished])
  }

  @Test("Claude Code's failure is said in its own words")
  func claudeFailure() {
    #expect(
      read(
        [
          #"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found"]}"#
        ], with: ClaudeCodeAsideReader()) == [.failed("No conversation found")])
    #expect(
      read(
        [#"{"type":"result","subtype":"success","is_error":true,"result":"Not signed in"}"#],
        with: ClaudeCodeAsideReader()) == [.failed("Not signed in")])
  }

  @Test("Codex tells its messages one after the other")
  func codexReading() {
    #expect(
      read(
        [
          #"{"type":"thread.started","thread_id":"t"}"#,
          #"{"type":"item.completed","item":{"type":"reasoning","text":"hm"}}"#,
          #"{"type":"item.completed","item":{"type":"agent_message","text":"One"}}"#,
          #"{"type":"item.completed","item":{"type":"agent_message","text":"Two"}}"#,
          #"{"type":"turn.completed"}"#,
        ], with: CodexAsideReader()) == [.answer("One"), .answer("One\n\nTwo"), .finished])
    #expect(
      read(
        [#"{"type":"turn.failed","error":{"message":"Quota"}}"#], with: CodexAsideReader())
        == [.failed("Quota")])
  }

  @Test("Lines cut anywhere come out whole")
  func lines() {
    var lines = AsideLines()
    #expect(lines.append(Data("on".utf8)).isEmpty)
    #expect(lines.append(Data("e\n\ntwo\nth".utf8)) == [Data("one".utf8), Data("two".utf8)])
    #expect(lines.append(Data("ree\nfour".utf8)) == [Data("three".utf8)])
    #expect(lines.rest() == [Data("four".utf8)])
    #expect(lines.rest().isEmpty)
  }
}

// The CLI is stood for by scripts: `/bin/sh`'s, and batch files on Windows (#921).
@Suite("Asides: the process that answers (#677)", .timeLimit(.minutes(2)))
struct CommandLineAsideAnswererTests {
  private struct Provider: AgentProvider {
    let executable: String
    var descriptor: AgentDescriptor { MockAgentProvider.agentDescriptor }

    func availability(forceRefresh: Bool) async -> AgentAvailability {
      await MockAgentProvider().availability(forceRefresh: forceRefresh)
    }

    func models() async -> [AgentModel] { [] }

    func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
      AgentLaunchPlan(
        providerID: descriptor.id, executablePath: executable, arguments: [],
        environment: ProcessInfo.processInfo.environment,
        workingDirectoryPath: request.workingDirectoryPath, promptDelivery: .none)
    }
  }

  /// Its arguments are not read: the script stands for the CLI, a batch file on Windows as npm
  /// installs one (#921).
  private final class Script {
    let folder: URL
    private let file: URL
    init(_ body: String, windows: String) throws {
      folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      #if os(Windows)
        file = folder.appendingPathComponent("cli.cmd")
        let lines = "@echo off\n\(windows)\n".replacingOccurrences(of: "\n", with: "\r\n")
        try Data(lines.utf8).write(to: file)
      #else
        file = folder.appendingPathComponent("cli")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
      #endif
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func nativePath(_ file: URL) -> String {
      file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
    }

    func answer(_ prompt: String = "Why?") -> AsyncThrowingStream<AsideEvent, any Error> {
      CommandLineAsideAnswerer(
        provider: Provider(executable: Self.nativePath(file)),
        command: CodexAsideCommand()
      ).answer(
        AsideRequest(
          conversationID: "c", workingDirectoryPath: folder.path, modelID: nil, effort: nil,
          prompt: prompt, artifactsDirectory: folder, toolServers: []))
    }
  }

  private static func isAlive(_ pid: Int32) -> Bool {
    #if os(Windows)
      guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid)) else {
        return false
      }
      defer { _ = CloseHandle(process) }
      return WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
    #else
      return kill(pid, 0) == 0
    #endif
  }

  @Test("The prompt is its standard input; its answer is streamed until it ends")
  func answers() async throws {
    let script = try Script(
      """
      read -r question
      printf '{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\\n' "$question"
      echo '{"type":"turn.completed"}'
      """,
      windows: """
        set /p question=
        echo {"type":"item.completed","item":{"type":"agent_message","text":"%question%"}}
        echo {"type":"turn.completed"}
        """)
    var events: [AsideEvent] = []
    for try await event in script.answer("Because") { events.append(event) }
    guard case .started(let pid) = events.first else {
      Issue.record("no process")
      return
    }
    #expect(pid > 0)
    #expect(events.dropFirst() == [.answer("Because"), .finished])
  }

  @Test("A CLI that leaves without an answer is quoted")
  func lastWords() async throws {
    let script = try Script(
      "cat > /dev/null; echo 'no rollout found' >&2; exit 1",
      windows: """
        findstr "^" >nul
        echo no rollout found>&2
        exit /b 1
        """)
    await #expect(throws: AsideError.failed("no rollout found")) {
      for try await _ in script.answer() {
        // Only how it ends is read.
      }
    }
  }

  @Test("Its standard error never cuts its records, and a last line needs no newline")
  func separateError() async throws {
    let script = try Script(
      """
      cat > /dev/null
      printf '{"type":"item.completed","item":'
      printf 'a warning' >&2
      printf '{"type":"agent_message","text":"Whole"}}\\n{"type":"turn.completed"}'
      """,
      // `set /p` writes its words without a newline.
      windows: """
        findstr "^" >nul
        <nul set /p "={"type":"item.completed","item":"
        <nul set /p "=a warning" >&2
        echo {"type":"agent_message","text":"Whole"}}
        <nul set /p "={"type":"turn.completed"}"
        """)
    var events: [AsideEvent] = []
    for try await event in script.answer() { events.append(event) }
    #expect(events.dropFirst() == [.answer("Whole"), .finished])
  }

  @Test("A problem Codex reported is the reason it failed, not what it always says")
  func problem() async throws {
    let script = try Script(
      """
      echo 'Reading prompt from stdin...' >&2
      cat > /dev/null
      echo '{"type":"error","message":"Not signed in"}'
      exit 1
      """,
      windows: """
        echo Reading prompt from stdin...>&2
        findstr "^" >nul
        echo {"type":"error","message":"Not signed in"}
        exit /b 1
        """)
    await #expect(throws: AsideError.failed("Not signed in")) {
      for try await _ in script.answer() {
        // Only how it ends is read.
      }
    }
  }

  @Test("Ending the stream stops the process")
  func cancellation() async throws {
    let script = try Script(
      "cat > /dev/null; while :; do sleep 1; done",
      windows: """
        findstr "^" >nul
        :again
        ping -n 2 127.0.0.1 >nul
        goto again
        """)
    let started = AsyncStream<Int32>.makeStream()
    let reading = Task {
      for try await event in script.answer() {
        if case .started(let pid) = event { started.continuation.yield(pid) }
      }
    }
    var pids = started.stream.makeAsyncIterator()
    let pid = try #require(await pids.next())
    #expect(Self.isAlive(pid))
    reading.cancel()
    while Self.isAlive(pid) { try await Task.sleep(for: .milliseconds(20)) }
  }
}
