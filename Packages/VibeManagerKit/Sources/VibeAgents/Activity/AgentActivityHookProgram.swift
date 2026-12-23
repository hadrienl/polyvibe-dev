import Foundation
import VibeProcess

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// The application's own binary as an activity hook (#505), where there is no `/bin/sh` to run
/// `AgentActivityHookCommand`'s scripts: Windows.
///
/// Given `--agent-hook <agent> <event>`, it does what the scripts do and nothing else: it reads its
/// input to the end, appends one line to the file `VIBE_AGENT_ACTIVITY_LOG` names, writes nothing on
/// its output — which a CLI could read as a decision taken in the user's place — and always
/// succeeds. What of the input is kept is not on the command line: it is looked up in the same
/// tables the scripts are written from, by the agent and the event.
public enum AgentActivityHookProgram {
  public static let flag = "--agent-hook"
  /// Holds the application, by `pathKey`, and `flag`: what Codex's commands start with, so that
  /// they never change — its approval is kept by their fingerprint — wherever the application is.
  public static let environmentKey = "VIBE_AGENT_HOOK"
  /// Holds the application's path.
  public static let pathKey = "VIBE_AGENT_HOOK_PATH"

  /// The program the agents' hooks run on Windows, set once by the application's composition; this
  /// process's own file until then.
  public static var executablePath: String? {
    get { path.lock.withLock { path.value } }
    set { path.lock.withLock { path.value = newValue } }
  }

  private final class Path: @unchecked Sendable {
    let lock = NSLock()
    var value = Bundle.main.executablePath
  }
  private static let path = Path()

  /// The agents whose hooks this program knows, by the name their commands give.
  enum Agent: String {
    case claude
    case codex

    func payload(of event: String) -> AgentActivityHookCommand.Payload? {
      switch self {
      case .claude: ClaudeCodeActivityHooks.hooks.first { $0.event == event }?.payload
      case .codex: CodexActivityHooks.hooks.first { $0.event == event }?.payload
      }
    }
  }

  /// Runs the hook if the arguments ask for one, and never returns then.
  public static func runIfRequested(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    guard arguments.count >= 2, arguments[1] == flag else { return }
    let agent = arguments.count > 2 ? Agent(rawValue: arguments[2]) : nil
    let event = arguments.count > 3 ? arguments[3] : ""
    let payload = agent?.payload(of: event)
    let input = readInput(for: payload ?? .drop)
    if payload != nil, let log = environment[AgentActivityHookCommand.environmentKey], !log.isEmpty,
      let payload
    {
      append(line(event: event, payload: payload, input: input, date: Date()), to: log)
    }
    exit(0)
  }

  /// The most of an input read whole, for `Payload.captures`: past it, the rest is let go.
  static let captureByteLimit = 16 * 1024 * 1024

  /// Reads the input to its end, so that the CLI writing it never meets a closed pipe, and keeps
  /// what `payload` reads.
  private static func readInput(for payload: AgentActivityHookCommand.Payload) -> Data {
    let limit =
      switch payload {
      case .drop: 0
      case .keep, .match, .fields: AgentActivityHookCommand.payloadByteLimit
      case .captures: captureByteLimit
      }
    var input = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { StandardStreams.read(into: $0) }
      guard count > 0 else { return input }
      if input.count < limit {
        input.append(contentsOf: buffer[0..<min(count, limit - input.count)])
      }
    }
  }

  /// The line the scripts would write: `event ⇥ seconds since 1970 ⇥ payload`.
  static func line(
    event: String, payload: AgentActivityHookCommand.Payload, input: Data, date: Date
  ) -> Data {
    Data("\(event)\t\(Int(date.timeIntervalSince1970))\t".utf8)
      + kept(of: input, payload: payload) + Data([0x0A])
  }

  /// What `payload` keeps of `input`, on one line.
  static func kept(of input: Data, payload: AgentActivityHookCommand.Payload) -> Data {
    let limited: () -> [UInt8] = {
      input.prefix(AgentActivityHookCommand.payloadByteLimit).filter { $0 != 0x0D && $0 != 0x0A }
    }
    switch payload {
    case .drop:
      return Data()
    case .keep:
      return Data(limited())
    case .match(let text):
      return Data(limited()).range(of: Data(text.utf8)) == nil ? Data() : Data(text.utf8)
    case .fields(let keys):
      let bytes = limited()
      let fields = keys.compactMap { stringField($0, in: bytes) }
      guard !fields.isEmpty else { return Data() }
      return Data("{".utf8) + Data(fields.joined(separator: [0x2C])) + Data("}".utf8)
    case .captures(let key, let pattern):
      let text = String(
        decoding: input.filter { $0 != 0x0D && $0 != 0x0A }, as: UTF8.self)
      return Data(captures(of: pattern, key: key, in: text).utf8)
    }
  }

  /// The first string field named `key`, as it is written — `"key":"…"`, a space allowed after the
  /// colon —, or `nil`: none, or one cut before its closing quote.
  private static func stringField(_ key: String, in bytes: [UInt8]) -> [UInt8]? {
    let name = Array("\"\(key)\":".utf8)
    var start = 0
    while start + name.count < bytes.count {
      guard bytes[start] == name[0], bytes[start..<(start + name.count)].elementsEqual(name) else {
        start += 1
        continue
      }
      var index = start + name.count
      if index < bytes.count, bytes[index] == 0x20 { index += 1 }
      guard index < bytes.count, bytes[index] == 0x22 else {
        start += 1
        continue
      }
      index += 1
      while index < bytes.count, bytes[index] != 0x22 {
        index += bytes[index] == 0x5C ? 2 : 1
      }
      if index < bytes.count { return Array(bytes[start...index]) }
      start += 1
    }
    return nil
  }

  private static func captures(of pattern: String, key: String, in text: String) -> String {
    let field = "\"\(NSRegularExpression.escapedPattern(for: key))\": ?\\["
    guard text.range(of: field, options: .regularExpression) != nil,
      let expression = try? NSRegularExpression(pattern: pattern)
    else { return "" }
    let found = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .compactMap { match in
        Range(match.range(at: 1), in: text).map { "\"\(text[$0])\"" }
      }
    return "{\"\(key)\":[\(found.joined(separator: ","))]}"
  }

  /// Appends `line` in one write, creating the log if it is not there: two hooks ending together
  /// each leave a line of their own.
  static func append(_ line: Data, to path: String) {
    #if os(Windows)
      // Everything shared, deletion included: the application renames and removes a log a hook may
      // hold open. Opened to append only, which Windows then does as one operation.
      let handle = path.withCString(encodedAs: UTF16.self) {
        CreateFileW(
          $0, DWORD(FILE_APPEND_DATA),
          DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE), nil,
          DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return }
      defer { CloseHandle(handle) }
      line.withUnsafeBytes { buffer in
        var written: DWORD = 0
        _ = WriteFile(handle, buffer.baseAddress, DWORD(buffer.count), &written, nil)
      }
    #else
      let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else { return }
      defer { close(descriptor) }
      line.withUnsafeBytes { buffer in
        _ = write(descriptor, buffer.baseAddress, buffer.count)
      }
    #endif
  }
}

/// How a CLI is told to run the activity hooks: the scripts, or the application's own binary.
enum AgentActivityHookForm: Hashable, Sendable {
  /// `/bin/sh`, on the Mac and Linux.
  case shell
  /// The program at this path, on Windows.
  case program(String)

  static var current: AgentActivityHookForm {
    #if os(Windows)
      .program(
        (AgentActivityHookProgram.executablePath ?? CommandLine.arguments[0])
          .replacingOccurrences(of: "/", with: "\\"))
    #else
      .shell
    #endif
  }

  /// What the hooks' commands need in the agent's environment.
  var environment: [String: String] {
    switch self {
    case .shell: [:]
    case .program(let path):
      [
        AgentActivityHookProgram.environmentKey:
          "\"%\(AgentActivityHookProgram.pathKey)%\" \(AgentActivityHookProgram.flag)",
        AgentActivityHookProgram.pathKey: path,
      ]
    }
  }

  /// The hook as one command line.
  ///
  /// For the program, one that reads the same to the two shells Codex may hand it to — `cmd.exe`,
  /// or PowerShell when that is the session's shell (0.174, `core/src/session/mod.rs`): a quoted
  /// path alone would be a mere string to PowerShell, and `&` before it an error to `cmd.exe`.
  /// Both start a `cmd.exe` here, which `/s` has drop the outer quotes and nothing else.
  ///
  /// The path is named by a variable of its own, and read last: written in the command by the first
  /// `cmd.exe`, it would be outside quotes there, where the `&` of `C:\R&D` ends a command. `call`
  /// reads the line once more, for PowerShell, which leaves both variables to the one `cmd.exe`.
  func command(
    agent: AgentActivityHookProgram.Agent, event: String,
    payload: AgentActivityHookCommand.Payload
  ) -> String {
    switch self {
    case .shell:
      AgentActivityHookCommand.command(event: event, payload: payload)
    case .program:
      "cmd.exe /d /s /c \"call %\(AgentActivityHookProgram.environmentKey)% \(agent.rawValue) \(event)\""
    }
  }
}
