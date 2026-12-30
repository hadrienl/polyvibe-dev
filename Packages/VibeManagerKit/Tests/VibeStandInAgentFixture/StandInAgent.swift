import Foundation
import VibeAgentTools
import VibeProcess

#if canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// See `main.swift`.
struct StandInAgent {
  struct Hook {
    /// A command line for a shell, or a program with its arguments.
    var command: String
    var arguments: [String]?
  }

  let isCodex: Bool
  let folder: URL
  let arguments: [String]
  private let identifier: String

  init(isCodex: Bool, folder: URL, arguments: [String]) {
    self.isCodex = isCodex
    self.folder = folder
    self.arguments = arguments
    let options = arguments.prefix { $0 != "--" }
    let named = ["--session-id", "--resume"].lazy.compactMap { name in
      options.firstIndex(of: name).flatMap { index in
        index + 1 < options.endIndex ? options[index + 1] : nil
      }
    }.first
    // `codex resume … -- <identifier>`.
    let resumed =
      isCodex && arguments.first == "resume"
      ? arguments.firstIndex(of: "--").flatMap { index in
        index + 1 < arguments.endIndex ? arguments[index + 1] : nil
      } : nil
    identifier = resumed ?? named ?? UUID().uuidString.lowercased()
  }

  func run() -> Never {
    switch arguments.first {
    case "--version":
      say(isCodex ? "codex-cli 0.174.0\n" : "2.1.337 (Claude Code)\n")
      exit(0)
    case "auth":
      note(["arguments": arguments], in: "sign-in")
      say(#"{"loggedIn": true, "authMethod": "claude.ai", "email": "someone@example.com"}"# + "\n")
      exit(0)
    case "login":
      note(["arguments": arguments], in: "sign-in")
      say("Logged in using ChatGPT\n")
      exit(0)
    case "app-server":
      serve()
    case "exec":
      generate()
    case "-p" where arguments.contains("--json-schema"):
      generate()
    case "-p":
      // Asked for the account's quota, outside any session: it has nothing to say.
      exit(0)
    default:
      break
    }
    note(
      ["arguments": arguments, "folder": FileManager.default.currentDirectoryPath], in: "starts")
    openTerminal()
    if !isCodex { report("SessionStart", ["source": "startup"]) }
    if FileManager.default.fileExists(atPath: named("trust").path) { askTrust() }
    offerUpdate()
    // A first message handed as an argument.
    if let separator = arguments.firstIndex(of: "--"), separator + 1 < arguments.count,
      !(isCodex && arguments.first == "resume")
    {
      take(arguments[separator + 1])
    }
    listen()
  }

  // MARK: - One answer, outside any session

  /// `codex exec` and `claude -p` held to a schema (#900): what it was asked goes to
  /// `generations.jsonl`, and `answer.json` of its folder is its answer, given as each CLI gives it.
  private func generate() -> Never {
    var input = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { StandardStreams.read(into: $0) }
      guard count > 0 else { break }
      input.append(contentsOf: buffer[0..<count])
    }
    func value(of option: String) -> String? {
      arguments.firstIndex(of: option).flatMap { index in
        index + 1 < arguments.endIndex ? arguments[index + 1] : nil
      }
    }
    func contents(of option: String) -> String? {
      value(of: option).flatMap { FileManager.default.contents(atPath: $0) }
        .map { String(decoding: $0, as: UTF8.self) }
    }
    var asked: [String: Any] = ["input": String(decoding: input, as: UTF8.self)]
    asked["systemPrompt"] = value(of: "--system-prompt") ?? contents(of: "--system-prompt-file")
    asked["schema"] = value(of: "--json-schema") ?? contents(of: "--output-schema")
    note(asked, in: "generations")
    guard let answer = FileManager.default.contents(atPath: named("answer.json").path) else {
      exit(1)
    }
    if isCodex {
      // The picture it is told to draw, in the folder it runs in, when no answer is asked for.
      let file = URL(fileURLWithPath: value(of: "-o") ?? "sheet.png")
      do { try answer.write(to: file) } catch { exit(2) }
    } else {
      guard let object = try? JSONSerialization.jsonObject(with: answer),
        let output = try? JSONSerialization.data(withJSONObject: [
          "is_error": false, "structured_output": object,
        ])
      else { exit(2) }
      say(String(decoding: output, as: UTF8.self) + "\n")
    }
    exit(0)
  }

  // MARK: - The conversation

  private func listen() -> Never {
    var typed = [UInt8]()
    draw("")
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = buffer.withUnsafeMutableBytes { StandardStreams.read(into: $0) }
      guard count > 0 else { exit(0) }
      for byte in buffer[0..<count] {
        if byte == 0x03 { exit(0) }
        guard byte == 0x0D || (byte == 0x09 && isCodex && !isPasting(typed)) else {
          typed.append(byte)
          continue
        }
        let message = text(typed)
        typed = []
        if !message.isEmpty { take(message) }
      }
      if !typed.isEmpty, offerUpdate() { typed = [] }
      draw(text(typed))
    }
  }

  /// Whether a paste is under way: a Tab in it is text. Typed, it sends the message to Codex as
  /// Return does, queued behind a turn or at once without one (`chat_composer.rs`, 0.174): the
  /// application uses it for an agent its hooks say is at work.
  private func isPasting(_ bytes: [UInt8]) -> Bool {
    let text = String(decoding: bytes, as: UTF8.self)
    return text.components(separatedBy: "\u{1B}[200~").count
      > text.components(separatedBy: "\u{1B}[201~").count
  }

  /// What was typed, the marks of a paste aside.
  private func text(_ bytes: [UInt8]) -> String {
    String(decoding: bytes, as: UTF8.self)
      .replacingOccurrences(of: "\u{1B}[200~", with: "")
      .replacingOccurrences(of: "\u{1B}[201~", with: "")
  }

  /// A turn: the hooks of its start and its end, and between them the call the message asks for, on
  /// a line `call <tool> <arguments>`.
  private func take(_ message: String) {
    // The CLIs' own commands start no turn.
    if !isCodex, message.hasPrefix("/effort ") { return note(["command": message], in: "commands") }
    if isCodex, message == "/model" { return chooseEffort() }
    // Codex names its session with its first message; left unnamed when it writes none down.
    if isCodex, message.hasPrefix("remember"),
      !FileManager.default.fileExists(atPath: named("codex-session").path)
    {
      try? Data().write(to: named("codex-session"))
      report("SessionStart", ["source": "startup"])
    }
    report("UserPromptSubmit", ["prompt": message])
    note(["message": message], in: "messages")
    // A conversation is written down only when asked: without it, there is nothing to resume.
    if message.hasPrefix("remember") { writeTranscript(message) }
    for line in message.components(separatedBy: "\n") {
      if line.hasPrefix("ask ") { ask(String(line.dropFirst(4))) }
      if line.hasPrefix("reword ") { ask(String(line.dropFirst(7)), drawnAs: "reworded") }
      if line == "menu" { showUnknownMenu() }
      guard let start = line.range(of: "call ")?.upperBound else { continue }
      let call = line[start...].split(separator: " ", maxSplits: 1).map(String.init)
      guard !call.isEmpty else { continue }
      let answer = self.call(call[0], call.count > 1 ? call[1] : "{}")
      note(["tool": call[0], "answer": answer ?? "none"], in: "answers")
    }
    report("Stop", ["background_tasks": [Any]()])
  }

  /// The keys pressed next, as they come.
  private func keys() -> String {
    var buffer = [UInt8](repeating: 0, count: 256)
    let count = buffer.withUnsafeMutableBytes { StandardStreams.read(into: $0) }
    guard count > 0 else { exit(0) }
    return String(decoding: buffer[0..<count], as: UTF8.self)
  }

  /// A command to allow, reported then drawn as each CLI draws it; the key it is answered with.
  /// Drawn as `drawn`, the dialog is one no report names (#915).
  private func ask(_ command: String, drawnAs drawn: String? = nil) {
    report("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": command]])
    let dialog =
      isCodex
      ? [
        "  Would you like to run the following command?", "  $ \(drawn ?? command)", "",
        "› 1. Yes, proceed (y)", "  2. No, and tell Codex what to do differently (esc)", "",
        "  Press enter to confirm or esc to cancel",
      ]
      : [
        " Bash command", "", "   \(drawn ?? command)", "", " Do you want to proceed?", " ❯ 1. Yes",
        "   2. No", "", " Esc to cancel · Tab to amend",
      ]
    say("\u{1B}[2J\u{1B}[H" + dialog.joined(separator: "\r\n") + "\r\n")
    note(["key": keys()], in: "keys")
    say("".withScreenCleared)
    // The tool ran: said before the turn ends, as the CLIs do.
    report("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": command]])
  }

  /// A menu no hook reports and nobody knows (#886); the key it is answered with.
  private func showUnknownMenu() {
    say(
      [
        "  Pick a flavour", "", " \(isCodex ? "›" : "❯") Vanilla", "   Chocolate", "",
        isCodex ? "  enter select · esc back" : " Enter to confirm · Esc to cancel",
      ].joined(separator: "\r\n").withScreenCleared)
    note(["key": keys()], in: "keys")
    say("".withScreenCleared)
  }

  /// The folder to trust, asked at the start when the test left a file `trust` in its folder.
  private func askTrust() {
    say(
      [
        " Do you trust the files in this folder?", "",
        " \(isCodex ? "›" : "❯") 1. Yes, proceed", "   2. No, exit", "",
        " Enter to confirm · Esc to cancel",
      ].joined(separator: "\r\n").withScreenCleared)
    note(["key": keys()], in: "keys")
  }

  /// The update Codex offers, "Update now" pointed at, when the test left a file `update` in its
  /// folder: as it starts, or over what is being typed. Only Return answers it, noted; the other
  /// keys are lost.
  @discardableResult
  private func offerUpdate() -> Bool {
    let marker = named("update")
    guard isCodex, FileManager.default.fileExists(atPath: marker.path) else { return false }
    say(
      [
        "  Update available · 0.174.0 → 0.175.0", "", "› 1. Update now (runs `update`)",
        "  2. Skip", "  3. Skip until next version", "", "  enter continue · esc skip",
      ].joined(separator: "\r\n").withScreenCleared)
    // Once drawn: the test waits for it to go.
    try? FileManager.default.removeItem(at: marker)
    while !keys().contains("\r") {}
    note(["key": "\r"], in: "keys")
    say("".withScreenCleared)
    return true
  }

  /// Codex's `/model` panel: the model, then its level, moved by the arrows; `s` takes the level.
  private func chooseEffort() {
    say(
      [
        "  Select Model and Effort", "", "› 1. stub-model (current)  The stand-in's.", "",
        "  enter select · esc back",
      ].joined(separator: "\r\n").withScreenCleared)
    guard keys().contains("\r") else { return }
    let levels = ["Low", "Medium", "High"]
    var chosen = 0
    while true {
      let rows = levels.enumerated().map { index, level in
        "\(index == chosen ? "›" : " ") \(index + 1). \(level)\(index == 0 ? " (current)" : "")"
      }
      say(
        (["  Select Reasoning Level for stub-model", ""] + rows
          + ["", "  enter default · s session · esc back"]).joined(separator: "\r\n")
          .withScreenCleared)
      let pressed = keys()
      if pressed.contains("s") {
        return note(["command": "effort \(levels[chosen])"], in: "commands")
      }
      chosen += pressed.components(separatedBy: "\u{1B}[B").count - 1
      chosen -= pressed.components(separatedBy: "\u{1B}[A").count - 1
      chosen = min(max(chosen, 0), levels.count - 1)
      if pressed == "\u{1B}" { return }
    }
  }

  /// The conversation where the CLIs keep theirs, as the recorded ones read (`Fixtures/Transcripts`
  /// of VibeAgentsTests), with one answer that says what it used.
  private func writeTranscript(_ message: String) {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let now = formatter.string(from: Date())
    let cwd = FileManager.default.currentDirectoryPath
    let environment = ProcessInfo.processInfo.environment
    let lines: [[String: Any]]
    let file: URL
    if isCodex {
      guard let home = environment["CODEX_HOME"] else { return }
      let day = now.prefix(10).split(separator: "-").joined(separator: "/")
      let time = now.prefix(19).replacingOccurrences(of: ":", with: "-")
      file = URL(fileURLWithPath: home, isDirectory: true)
        .appendingPathComponent("sessions/\(day)/rollout-\(time)-\(identifier).jsonl")
      let usage: [String: Any] = [
        "input_tokens": 25_840, "cached_input_tokens": 0, "output_tokens": 0,
        "reasoning_output_tokens": 0, "total_tokens": 25_840,
      ]
      lines = [
        [
          "timestamp": now, "type": "session_meta",
          "payload": [
            "id": identifier, "session_id": identifier, "timestamp": now, "cwd": cwd,
            "originator": "codex_cli_rs", "cli_version": "0.174.0", "source": "cli",
          ],
        ],
        [
          "timestamp": now, "type": "turn_context",
          "payload": ["cwd": cwd, "model": "stub-model", "turn_id": UUID().uuidString],
        ],
        [
          "timestamp": now, "type": "event_msg",
          "payload": [
            "type": "token_count",
            "info": [
              "total_token_usage": usage, "last_token_usage": usage,
              "model_context_window": 258_400,
            ] as [String: Any],
          ],
        ],
      ]
    } else {
      guard let home = environment["CLAUDE_CONFIG_DIR"] else { return }
      let folder = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
      file = URL(fileURLWithPath: home, isDirectory: true)
        .appendingPathComponent("projects/\(folder)/\(identifier).jsonl")
      let common: [String: Any] = [
        "isSidechain": false, "timestamp": now, "cwd": cwd, "sessionId": identifier,
        "version": "2.1.337", "userType": "external",
      ]
      let question = UUID().uuidString.lowercased()
      lines = [
        common.merging([
          "type": "user", "uuid": question, "parentUuid": NSNull(),
          "message": ["role": "user", "content": message],
        ]) { $1 },
        common.merging([
          "type": "assistant", "uuid": UUID().uuidString.lowercased(), "parentUuid": question,
          "message": [
            "id": "msg_stand_in", "type": "message", "role": "assistant",
            "model": "claude-opus-5-5", "stop_reason": "end_turn",
            "content": [["type": "text", "text": "Remembered."]],
            "usage": [
              "input_tokens": 20_000, "cache_creation_input_tokens": 0,
              "cache_read_input_tokens": 0, "output_tokens": 7,
            ],
          ] as [String: Any],
        ]) { $1 },
      ]
    }
    let text = lines.compactMap { try? JSONSerialization.data(withJSONObject: $0) }
      .reduce(into: Data()) { $0 += $1 + Data([0x0A]) }
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: file)
  }

  private func draw(_ typed: String) {
    let rule = String(repeating: "─", count: 40)
    let lines = typed.components(separatedBy: "\n")
    let pointer = isCodex ? "›" : "❯"
    var screen = "\u{1B}[2J\u{1B}[HSTAND-IN \(isCodex ? "codex" : "claude")\r\n"
    if !isCodex { screen += rule + "\r\n" }
    screen += pointer + " " + lines.joined(separator: "\r\n  ") + "\r\n"
    screen += isCodex ? "\r\n" : rule + "\r\n"
    say(screen)
  }

  // MARK: - The hooks

  private func report(_ event: String, _ fields: [String: Any]) {
    var input = fields
    input["hook_event_name"] = event
    input["session_id"] = identifier
    input["cwd"] = FileManager.default.currentDirectoryPath
    guard let hook = hook(for: event),
      let data = try? JSONSerialization.data(withJSONObject: input)
    else { return }
    let process = Process()
    if let arguments = hook.arguments {
      process.executableURL = URL(fileURLWithPath: hook.command)
      process.arguments = arguments
      feed(data, to: process)
      return
    }
    #if os(Windows)
      feedShell(hook.command, data)
    #else
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", hook.command]
      feed(data, to: process)
    #endif
  }

  private func feed(_ input: Data, to process: Process) {
    let pipe = Pipe()
    let output = Pipe()
    process.standardInput = pipe
    process.standardOutput = output
    do { try process.run() } catch {
      note(["failed": "\(error)"], in: "hooks")
      return
    }
    try? pipe.fileHandleForWriting.write(contentsOf: input)
    try? pipe.fileHandleForWriting.close()
    let said = (try? output.fileHandleForReading.readToEnd()) ?? nil
    process.waitUntilExit()
    note(
      [
        "status": Int(process.terminationStatus),
        "said": String(decoding: said ?? Data(), as: UTF8.self),
      ],
      in: "hooks")
  }

  #if os(Windows)
    /// As Codex 0.174 does (`hooks/src/engine/command_runner.rs`): the whole command between one
    /// pair of quotes after `/C`, nothing in it escaped. `Process` would escape its quotes: the
    /// line is left in a batch file, which `cmd.exe` reads as it reads that one.
    private func feedShell(_ command: String, _ input: Data) {
      let script = named("hook-\(UUID().uuidString).cmd")
      try? Data("@echo off\r\n\(command)\r\n".utf8).write(to: script)
      defer { try? FileManager.default.removeItem(at: script) }
      let process = Process()
      process.executableURL = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"]
          ?? #"C:\Windows\System32\cmd.exe"#)
      process.arguments = ["/d", "/c", script.path.replacingOccurrences(of: "/", with: "\\")]
      feed(input, to: process)
    }
  #endif

  private func hook(for event: String) -> Hook? {
    if isCodex {
      return codexHooks().first { $0.event == event }.map { Hook(command: $0.command) }
    }
    guard let value = option("--settings") else { return nil }
    let data =
      value.hasPrefix("{") ? Data(value.utf8) : FileManager.default.contents(atPath: value)
    guard
      let settings = data.flatMap({ try? JSONSerialization.jsonObject(with: $0) })
        as? [String: Any],
      let groups = (settings["hooks"] as? [String: Any])?[event] as? [[String: Any]],
      let handler = (groups.first?["hooks"] as? [[String: Any]])?.first,
      let command = handler["command"] as? String
    else { return nil }
    return Hook(command: command, arguments: handler["args"] as? [String])
  }

  /// The `-c hooks.<Event>=[{hooks=[{…command="…"}]}]` options, their TOML string read as JSON.
  private func codexHooks() -> [(event: String, command: String)] {
    arguments.compactMap { argument in
      guard argument.hasPrefix("hooks."), let equal = argument.firstIndex(of: "="),
        let start = argument.range(of: "command=")?.upperBound,
        let end = argument.range(of: "}]}]", options: .backwards)?.lowerBound,
        let command = Self.json(String(argument[start..<end]))
      else { return nil }
      return (String(argument[argument.index(argument.startIndex, offsetBy: 6)..<equal]), command)
    }
  }

  private static func json(_ text: String) -> String? {
    ((try? JSONSerialization.jsonObject(with: Data("[\(text)]".utf8))) as? [String])?.first
  }

  private func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
      return nil
    }
    return arguments[index + 1]
  }

  // MARK: - The tools

  /// Calls one tool of `vibe-sessions`, by the bridge the options name: the text it answers.
  private func call(_ tool: String, _ parameters: String) -> String? {
    guard let (command, options) = toolServer() else { return "no server" }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = options
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    do { try process.run() } catch { return "\(error)" }
    let lines = [
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(parameters)}}"#,
    ]
    try? input.fileHandleForWriting.write(
      contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    var received = Data()
    while true {
      let chunk = output.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      received.append(chunk)
      for line in received.split(separator: 0x0A) {
        guard let answer = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
          answer["id"] == 2
        else { continue }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard case .array(let content)? = answer["result"]?["content"] else { return "error" }
        return content.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
      }
    }
    return nil
  }

  private func toolServer() -> (command: String, arguments: [String])? {
    if isCodex {
      let key = "mcp_servers.vibe-sessions."
      func value(_ name: String) -> String? {
        arguments.first { $0.hasPrefix(key + name + "=") }
          .map { String($0.dropFirst(key.count + name.count + 1)) }
      }
      guard let command = value("command").flatMap(Self.json), let list = value("args"),
        let options = (try? JSONSerialization.jsonObject(with: Data(list.utf8))) as? [String]
      else { return nil }
      return (command, options)
    }
    guard let value = option("--mcp-config"),
      let object = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any],
      let server = (object["mcpServers"] as? [String: Any])?["vibe-sessions"] as? [String: Any],
      let command = server["command"] as? String
    else { return nil }
    return (command, server["args"] as? [String] ?? [])
  }

  // MARK: - Codex's local server

  /// `codex app-server`, as far as the approval of hooks goes: what is approved is kept in the
  /// agent's folder, as Codex keeps it in its configuration.
  private func serve() -> Never {
    var received = [UInt8]()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { StandardStreams.read(into: $0) }
      guard count > 0 else { exit(0) }
      received += buffer[0..<count]
      while let newline = received.firstIndex(of: 0x0A) {
        let line = Data(received[..<newline])
        received.removeSubrange(...newline)
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
          let id = message["id"] as? Int, let method = message["method"] as? String
        else { continue }
        let result = answer(method, message["params"] as? [String: Any] ?? [:])
        let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8)
        say(#"{"id":\#(id),"result":"# + String(decoding: data, as: UTF8.self) + "}\n")
      }
    }
  }

  private func answer(_ method: String, _ parameters: [String: Any]) -> [String: Any] {
    let file = named("trusted.json")
    var trusted =
      (FileManager.default.contents(atPath: file.path)
        .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String]) ?? []
    switch method {
    case "hooks/list":
      let hooks = codexHooks().map { hook -> [String: Any] in
        [
          "source": "sessionFlags", "command": hook.command, "key": "flags:\(hook.event):0:0",
          "currentHash": hook.command,
          "trustStatus": trusted.contains(hook.command) ? "trusted" : "untrusted",
        ]
      }
      return ["data": [["hooks": hooks]]]
    case "config/batchWrite":
      trusted += (parameters["edits"] as? [[String: Any]] ?? []).compactMap {
        $0["value"] as? String
      }
      try? JSONSerialization.data(withJSONObject: trusted).write(to: file)
      return [:]
    default:
      return [:]
    }
  }

  // MARK: - Its folder and its terminal

  private func named(_ name: String) -> URL {
    folder.appendingPathComponent(name, isDirectory: false)
  }

  /// Appends `value` to `<name>.jsonl`.
  private func note(_ value: [String: Any], in name: String) {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    else { return }
    let file = named(name + ".jsonl")
    if !FileManager.default.fileExists(atPath: file.path) {
      _ = FileManager.default.createFile(atPath: file.path, contents: nil)
    }
    guard let handle = try? FileHandle(forWritingTo: file) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: data + Data([0x0A]))
  }

  private func say(_ text: String) {
    StandardStreams.write(Data(text.utf8))
  }

  /// Every key as it is typed, and nothing echoed: a TUI's terminal.
  private func openTerminal() {
    #if os(Windows)
      _ = SetConsoleCP(65001)
      _ = SetConsoleOutputCP(65001)
      let virtualTerminalInput: DWORD = 0x0200
      let virtualTerminalOutput: DWORD = 0x0001 | 0x0004
      _ = SetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), virtualTerminalInput)
      _ = SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), virtualTerminalOutput)
    #else
      var mode = termios()
      guard tcgetattr(STDIN_FILENO, &mode) == 0 else { return }
      cfmakeraw(&mode)
      _ = tcsetattr(STDIN_FILENO, TCSANOW, &mode)
    #endif
  }
}

extension String {
  fileprivate var withScreenCleared: String { "\u{1B}[2J\u{1B}[H" + self + "\r\n" }
}
