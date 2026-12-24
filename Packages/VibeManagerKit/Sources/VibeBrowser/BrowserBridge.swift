import Foundation
import VibeProcess
import VibeTerminal

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// The program an agent starts as its `vibe-browser` tool server, and the `vibe` command: the
/// application's own binary, given `--browser-bridge` or `--browser-cli` (#69).
///
/// Neither creates an `NSApplication`: they are pipes to the application's socket, and die with
/// their input. The bridge outlives the application — it is the agent's child — so when the
/// application is not there it answers for itself: its tools are listed, and calling one says the
/// application is closed. It connects again at the next call, which is how the tools come back
/// after a relaunch, the agent having run on in the terminal host (ADR 0017).
public enum BrowserBridge {
  public static let bridgeFlag = "--browser-bridge"
  /// After the socket: which of the application's tool servers the bridge stands for (#352).
  /// Absent, the web view's.
  public static let serverFlag = "--server"
  public static let commandLineFlag = "--browser-cli"
  /// Named in a session's terminal, for the `vibe` command.
  public static let socketEnvironmentKey = "VIBE_BROWSER_SOCKET"

  static let closedMessage =
    "Polyvibe is not open: the web view is only there while the application is. "
    + "Ask the user to open Polyvibe, then try again."

  /// Why the application could not be reached. Each says what happened: only the first means that
  /// Polyvibe is not open (#847).
  enum ConnectionFailure: Error, Equatable {
    /// Nothing listens.
    case closed
    /// What listens could not be recognized as this application.
    case notRecognized
    /// The connection ended before the application had answered the hello.
    case noAnswer
    /// The application is open, and does not let this process in.
    case refused(String)

    /// What a call to a tool of `server` answers.
    func message(for server: AgentToolServerDefinition) -> String {
      switch self {
      case .closed:
        server.closedMessage
      case .notRecognized:
        "Polyvibe seems to be open, but it could not be recognized as the application these tools "
          + "belong to. Try again; if it still fails, ask the user to restart this session."
      case .noAnswer:
        "Polyvibe ended the connection before it answered. Try again in a few seconds; if it "
          + "still fails, ask the user whether Polyvibe is still open."
      case .refused(let reason):
        "Polyvibe is open, but refused this call. \(reason) If this session, or Polyvibe "
          + "itself, has just started, try again in a few seconds."
      }
    }
  }

  /// Written for whoever reads the program's errors. Nobody may: a pipe closed at the other end is
  /// not a reason to stop.
  static func report(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data("vibe: \(message)\n".utf8))
  }

  /// What a call answers when the application goes away before it has answered it: it may have been
  /// done.
  static let interruptedMessage =
    "Polyvibe ended the connection before it answered this call, which may have been carried out: "
    + "check before you make it again."

  /// Runs the bridge or the command if the arguments ask for one, and never returns then.
  public static func runIfRequested(
    arguments: [String] = CommandLine.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    guard arguments.count >= 2 else { return }
    switch arguments[1] {
    case bridgeFlag:
      guard arguments.count >= 3, let server = server(in: Array(arguments.dropFirst(3))) else {
        exit(64)
      }
      ignoreClosedPipes()
      BridgeProcess(
        socketPath: arguments[2], server: server, verifier: TerminalHost.defaultVerifier()
      ).run()
      exit(0)
    case commandLineFlag:
      ignoreClosedPipes()
      let status = BrowserCommandLine.run(
        Array(arguments.dropFirst(2)), environment: environment,
        verifier: TerminalHost.defaultVerifier())
      exit(status)
    default:
      return
    }
  }

  /// Windows has no such signal: a write to a closed pipe only fails.
  private static func ignoreClosedPipes() {
    #if !os(Windows)
      signal(SIGPIPE, SIG_IGN)
    #endif
  }

  /// The server the arguments after the socket name, the web view's when they name none; `nil` for
  /// a server this build does not know.
  public static func server(in arguments: [String]) -> AgentToolServerDefinition? {
    guard let index = arguments.firstIndex(of: serverFlag) else { return .browser }
    guard index + 1 < arguments.count else { return nil }
    return AgentToolServerDefinition.named(arguments[index + 1])
  }

  /// The arguments an agent starts the bridge of `server` with.
  public static func arguments(socketPath: String, server: AgentToolServerDefinition) -> [String] {
    server.name == AgentToolServerDefinition.browser.name
      ? [bridgeFlag, socketPath] : [bridgeFlag, socketPath, serverFlag, server.name]
  }

  /// The bridge, with a verifier of the caller's choosing: the tests' fixture accepts any process
  /// of the same user, as the application's binary and the test binary are signed differently.
  public static func runBridge(
    socketPath: String, server: AgentToolServerDefinition = .browser,
    verifier: any TerminalHostPeerVerifier
  ) {
    BridgeProcess(socketPath: socketPath, server: server, verifier: verifier).run()
  }

  /// Connects to the application and says hello.
  static func connect(
    to socketPath: String, server: AgentToolServerDefinition = .browser,
    verifier: any TerminalHostPeerVerifier
  ) throws(ConnectionFailure) -> (channel: ToolChannelConnection, reader: LineReader) {
    guard let channel = ToolChannelConnection.connect(to: socketPath) else { throw .closed }
    guard channel.isAccepted(by: verifier) else {
      channel.close()
      throw .notRecognized
    }
    guard channel.write(BrowserChannelHandshake.hello(server: server.name)) else {
      channel.close()
      throw .noAnswer
    }
    let reader = LineReader(channel)
    guard let answer = reader.next(),
      let value = try? JSONDecoder().decode(JSONValue.self, from: answer)
    else {
      channel.close()
      throw .noAnswer
    }
    guard value["vibe"]?.stringValue == "welcome" else {
      channel.close()
      throw .refused(value["reason"]?.stringValue ?? server.refusal)
    }
    return (channel, reader)
  }
}

/// The bridge itself: standard input to the socket, the socket to standard output.
final class BridgeProcess: @unchecked Sendable {
  private let socketPath: String
  private let server: AgentToolServerDefinition
  private let verifier: any TerminalHostPeerVerifier
  private let lock = NSLock()
  private var channel: ToolChannelConnection?
  /// Requests sent to the application and not answered yet: answered here if it goes away.
  private var pending: [JSONValue] = []
  /// The failure last reported, said once until it changes: an agent may never read the errors, and
  /// a full pipe would stop the bridge. The thread that reads the agent's lines alone uses it.
  private var reported: BrowserBridge.ConnectionFailure?

  init(
    socketPath: String, server: AgentToolServerDefinition, verifier: any TerminalHostPeerVerifier
  ) {
    self.socketPath = socketPath
    self.server = server
    self.verifier = verifier
  }

  func run() {
    let input = LineReader { StandardStreams.read(into: $0) }
    while let line = input.next() {
      guard !line.isEmpty else { continue }
      handle(line)
    }
    lock.withLock { channel?.close() }
  }

  private func handle(_ line: Data) {
    let message = try? JSONDecoder().decode(JSONValue.self, from: line)
    let id = message?["id"]
    let method = message?["method"]?.stringValue
    let failure: BrowserBridge.ConnectionFailure
    do {
      let connected = try connect()
      reported = nil
      let isSent = lock.withLock {
        guard channel === connected else { return false }
        let request = method == nil ? nil : id
        if let request { pending.append(request) }
        if connected.write(line + Data([0x0A])) { return true }
        // The application never had it: it is answered below, not as a call cut short.
        if request != nil { pending.removeLast() }
        return false
      }
      if isSent { return }
      disconnected(from: connected)
      failure = .noAnswer
    } catch {
      failure = error
      if reported != error { BrowserBridge.report(error.message(for: server)) }
      reported = error
    }
    answerAlone(id: id, method: method, parameters: message?["params"], failure: failure)
  }

  /// Reaches the application, unless it is already.
  private func connect() throws(BrowserBridge.ConnectionFailure) -> ToolChannelConnection {
    if let channel = lock.withLock({ channel }) { return channel }
    let (connected, reader) = try BrowserBridge.connect(
      to: socketPath, server: server, verifier: verifier)
    lock.withLock { channel = connected }
    Thread.detachNewThread { [self] in
      while let answer = reader.next() {
        if let value = try? JSONDecoder().decode(JSONValue.self, from: answer),
          let id = value["id"], id != .null
        {
          let isAwaited = lock.withLock {
            guard let index = pending.firstIndex(of: id) else { return false }
            pending.remove(at: index)
            return true
          }
          // Already answered here, the connection having failed meanwhile.
          guard isAwaited else { continue }
        }
        emit(answer)
      }
      disconnected(from: connected)
    }
    return connected
  }

  /// The application went away: what it had not answered is answered here. Nothing for a connection
  /// another has replaced since.
  private func disconnected(from connected: ToolChannelConnection) {
    let unanswered: [JSONValue] = lock.withLock {
      guard channel === connected else { return [] }
      connected.close()
      channel = nil
      defer { pending = [] }
      return pending
    }
    for id in unanswered {
      emit(errorResult(BrowserBridge.interruptedMessage, id: id))
    }
  }

  private func answerAlone(
    id: JSONValue?, method: String?, parameters: JSONValue?,
    failure: BrowserBridge.ConnectionFailure
  ) {
    guard let id, let method else { return }
    switch method {
    case "initialize":
      let requested = parameters?["protocolVersion"]?.stringValue
      let version =
        requested.flatMap { BrowserMCPServer.supportedProtocolVersions.contains($0) ? $0 : nil }
        ?? BrowserMCPServer.supportedProtocolVersions[0]
      emit(
        BrowserMCPServer.encode(
          result: BrowserMCPServer.initializeResult(version: version, server: server), id: id))
    case "ping":
      emit(BrowserMCPServer.encode(result: [:], id: id))
    case "tools/list":
      emit(BrowserMCPServer.encode(result: server.listResult, id: id))
    case "tools/call":
      emit(errorResult(failure.message(for: server), id: id))
    default:
      emit(BrowserMCPServer.encode(error: -32601, message: "Method not found: \(method)", id: id))
    }
  }

  private func errorResult(_ message: String, id: JSONValue) -> Data {
    BrowserMCPServer.encode(result: BrowserToolResult.error(message).json, id: id)
  }

  private func emit(_ line: Data) {
    var data = line
    if data.last != 0x0A { data.append(0x0A) }
    _ = lock.withLock { StandardStreams.write(data) }
  }
}

/// `vibe browser …`, typed in a session's terminal: the same tools as the agent's, one at a time.
public enum BrowserCommandLine {
  static let usage = """
    usage: vibe browser open <url> [--background]
           vibe browser list
           vibe browser reload [<tab>]
           vibe browser read [<tab>] [--text]
           vibe browser screenshot [<tab>] -o <file.png>
           vibe browser close <tab>

    Drives the web view of the Polyvibe session this terminal belongs to.

    """

  /// The exit status: 0 done, 2 the application is not open, 3 not in a session's terminal,
  /// 4 the user refused, 64 misuse, 1 anything else.
  public static func run(
    _ arguments: [String], environment: [String: String],
    verifier: any TerminalHostPeerVerifier
  ) -> Int32 {
    guard arguments.first == "browser", arguments.count >= 2 else {
      FileHandle.standardError.write(Data(usage.utf8))
      return arguments.first == "help" || arguments.first == "--help" ? 0 : 64
    }
    let verb = arguments[1]
    var rest = Array(arguments.dropFirst(2))
    var output: String?
    if let index = rest.firstIndex(of: "-o"), index + 1 < rest.count {
      output = rest[index + 1]
      rest.removeSubrange(index...(index + 1))
    }
    let flags = Set(rest.filter { $0.hasPrefix("--") })
    let positional = rest.filter { !$0.hasPrefix("--") }
    var call: (tool: String, arguments: [String: JSONValue])
    switch verb {
    case "open":
      guard let url = positional.first else { return misuse() }
      call = (
        "tab_open", ["url": .string(url), "activate": .bool(!flags.contains("--background"))]
      )
    case "list":
      call = ("tabs_list", [:])
    case "reload":
      call = ("tab_reload", [:])
    case "read":
      call = ("page_read", ["mode": flags.contains("--text") ? "text" : "snapshot"])
    case "screenshot":
      guard output != nil else { return misuse() }
      call = ("page_screenshot", [:])
    case "close":
      guard positional.first != nil else { return misuse() }
      call = ("tab_close", [:])
    default:
      return misuse()
    }
    if verb != "open", let tab = positional.first { call.arguments["tab"] = .string(tab) }

    guard let socketPath = environment[BrowserBridge.socketEnvironmentKey], !socketPath.isEmpty
    else {
      FileHandle.standardError.write(
        Data("vibe: run this in the terminal of a Polyvibe session.\n".utf8))
      return 3
    }
    #if !os(Windows)
      guard FileManager.default.fileExists(atPath: socketPath) else {
        FileHandle.standardError.write(Data(("vibe: " + BrowserBridge.closedMessage + "\n").utf8))
        return 2
      }
    #endif
    let connection: (channel: ToolChannelConnection, reader: LineReader)
    do {
      connection = try BrowserBridge.connect(to: socketPath, verifier: verifier)
    } catch {
      BrowserBridge.report(error.message(for: .browser))
      switch error {
      case .closed: return 2
      case .refused: return 3
      case .notRecognized, .noAnswer: return 1
      }
    }
    let (channel, reader) = connection
    defer { channel.close() }
    let request: JSONValue = [
      "jsonrpc": "2.0", "id": 1, "method": "tools/call",
      "params": ["name": .string(call.tool), "arguments": .object(call.arguments)],
    ]
    guard channel.write(BrowserMCPServer.line(request)), let line = reader.next(),
      let answer = try? JSONDecoder().decode(JSONValue.self, from: line)
    else {
      FileHandle.standardError.write(Data("vibe: Polyvibe did not answer.\n".utf8))
      return 1
    }
    if let error = answer["error"]?["message"]?.stringValue {
      FileHandle.standardError.write(Data("vibe: \(error)\n".utf8))
      return 1
    }
    let result = answer["result"]
    let isError = result?["isError"]?.boolValue ?? false
    guard case .array(let content) = result?["content"] ?? .array([]) else { return 1 }
    for item in content {
      if let text = item["text"]?.stringValue {
        let handle = isError ? FileHandle.standardError : FileHandle.standardOutput
        handle.write(Data(((isError ? "vibe: " : "") + text + "\n").utf8))
      } else if let encoded = item["data"]?.stringValue, let data = Data(base64Encoded: encoded),
        let output
      {
        do {
          try data.write(to: URL(fileURLWithPath: output))
          FileHandle.standardOutput.write(Data("\(output)\n".utf8))
        } catch {
          FileHandle.standardError.write(Data("vibe: \(error.localizedDescription)\n".utf8))
          return 1
        }
      }
    }
    if isError {
      let text = content.compactMap { $0["text"]?.stringValue }.joined()
      if text.hasPrefix("The user refused") || text.hasPrefix("Nobody answered") { return 4 }
      return text == BrowserBridge.closedMessage ? 2 : 1
    }
    return 0
  }

  private static func misuse() -> Int32 {
    FileHandle.standardError.write(Data(usage.utf8))
    return 64
  }
}
