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
    identifier =
      options.firstIndex(of: "--session-id").flatMap { index in
        index + 1 < options.endIndex ? options[index + 1] : nil
      } ?? UUID().uuidString.lowercased()
  }

  func run() -> Never {
    switch arguments.first {
    case "--version":
      say(isCodex ? "codex-cli 0.174.0\n" : "2.1.337 (Claude Code)\n")
      exit(0)
    case "auth":
      say(#"{"loggedIn": true}"# + "\n")
      exit(0)
    case "login":
      say("Logged in using ChatGPT\n")
      exit(0)
    case "app-server":
      serve()
    default:
      break
    }
    note(
      ["arguments": arguments, "folder": FileManager.default.currentDirectoryPath], in: "starts")
    openTerminal()
    if !isCodex { report("SessionStart", ["source": "startup"]) }
    // A first message handed as an argument.
    if let separator = arguments.firstIndex(of: "--"), separator + 1 < arguments.count,
      !(isCodex && arguments.first == "resume")
    {
      take(arguments[separator + 1])
    }
    listen()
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
        guard byte == 0x0D else {
          typed.append(byte)
          continue
        }
        let message = text(typed)
        typed = []
        if !message.isEmpty { take(message) }
      }
      draw(text(typed))
    }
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
    // Codex names its session with its first message.
    if isCodex, !FileManager.default.fileExists(atPath: named("codex-session").path) {
      try? Data().write(to: named("codex-session"))
      report("SessionStart", ["source": "startup"])
    }
    report("UserPromptSubmit", ["prompt": message])
    note(["message": message], in: "messages")
    for line in message.components(separatedBy: "\n") {
      guard let start = line.range(of: "call ")?.upperBound else { continue }
      let call = line[start...].split(separator: " ", maxSplits: 1).map(String.init)
      guard !call.isEmpty else { continue }
      let answer = self.call(call[0], call.count > 1 ? call[1] : "{}")
      note(["tool": call[0], "answer": answer ?? "none"], in: "answers")
    }
    report("Stop", ["background_tasks": [Any]()])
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
