import Foundation
import VibeApplication
import VibeDomain
import VibeProcess
import VibeTerminal

/// The first words on the channel, before any MCP message (#69).
enum BrowserChannelHandshake {
  static let protocolVersion = 1
  /// A line longer than this closes the connection: a screenshot is well under it.
  static let lineLimit = 16 * 1024 * 1024

  /// - Parameter server: the tool server the bridge stands for (#352). The web view's is not named,
  ///   as no bridge named it before.
  static func hello(server: String? = nil) -> Data {
    var hello: [String: JSONValue] = [
      "vibe": "hello", "protocol": .number(Double(protocolVersion)),
    ]
    if let server, server != AgentToolServerDefinition.browser.name {
      hello["server"] = .string(server)
    }
    return BrowserMCPServer.line(.object(hello))
  }

  static func welcome() -> Data {
    BrowserMCPServer.line(["vibe": "welcome", "protocol": .number(Double(protocolVersion))])
  }

  static func refused(_ reason: String) -> Data {
    BrowserMCPServer.line(["vibe": "refused", "reason": .string(reason)])
  }
}

/// Reads line by line, on the calling thread.
/// Handed from the thread that connects to the one that reads, never used by two at once.
final class LineReader: @unchecked Sendable {
  /// Fills a buffer, waiting for something to read: the count, 0 at the end.
  private let read: (UnsafeMutableRawBufferPointer) -> Int
  private var buffer = Data()
  private var isAtEnd = false

  init(read: @escaping (UnsafeMutableRawBufferPointer) -> Int) {
    self.read = read
  }

  convenience init(_ connection: ToolChannelConnection) {
    self.init { connection.read(into: $0) }
  }

  /// The next line without its newline, or `nil` at the end or past the limit.
  func next() -> Data? {
    while true {
      if let newline = buffer.firstIndex(of: 0x0A) {
        let line = buffer[buffer.startIndex..<newline]
        buffer = Data(buffer[(newline + 1)...])
        return Data(line)
      }
      guard !isAtEnd, buffer.count < BrowserChannelHandshake.lineLimit else { return nil }
      var chunk = [UInt8](repeating: 0, count: 64 * 1024)
      let count = chunk.withUnsafeMutableBytes { read($0) }
      if count <= 0 {
        isAtEnd = true
        if buffer.isEmpty { return nil }
        let line = buffer
        buffer = Data()
        return line
      }
      buffer.append(contentsOf: chunk[0..<count])
    }
  }
}

/// The application's end of the channel: a socket the agents' bridges and the `vibe` command
/// connect to, in the terminal host's private directory (#69) — on Windows, a named pipe (#505).
///
/// A connection is accepted for one session: the one whose terminal the connecting process
/// descends from (`BrowserChannelAuthorizer`). Nothing else is asked of it — no secret, no
/// signature: whatever runs in a session's terminal speaks for that session's agent, and nothing
/// else can.
///
/// The channel serves several tool servers (#352): the bridge names its own in its hello, and is
/// let in only for the sessions that server serves.
@MainActor
public final class BrowserChannelListener {
  /// A tool server the channel answers for.
  public struct Server {
    public let definition: AgentToolServerDefinition
    public let runner: any BrowserToolRunning
    /// The processes of the sessions this server serves: any other is refused.
    public let sessions: @MainActor () async -> [SessionProcess]

    public init(
      definition: AgentToolServerDefinition, runner: any BrowserToolRunning,
      sessions: @escaping @MainActor () async -> [SessionProcess]
    ) {
      self.definition = definition
      self.runner = runner
      self.sessions = sessions
    }
  }

  private let socketPath: String
  private let prepare: () throws -> Void
  private var servers: [String: Server]
  private var listener: ToolChannelListener?

  public init(
    socketPath: String,
    prepare: @escaping () throws -> Void,
    servers: [Server]
  ) {
    self.socketPath = socketPath
    self.prepare = prepare
    self.servers = Dictionary(servers.map { ($0.definition.name, $0) }) { first, _ in first }
  }

  /// The web view's server alone.
  public convenience init(
    socketPath: String,
    prepare: @escaping () throws -> Void,
    runner: any BrowserToolRunning,
    sessions: @escaping @MainActor () async -> [SessionProcess]
  ) {
    self.init(
      socketPath: socketPath, prepare: prepare,
      servers: [Server(definition: .browser, runner: runner, sessions: sessions)])
  }

  /// Adds a server, or replaces the one of the same name: its runner may only exist once the
  /// channel does.
  public func serve(_ server: Server) {
    servers[server.definition.name] = server
  }

  public func start() throws {
    guard listener == nil else { return }
    try prepare()
    let listener = try ToolChannelListener(address: socketPath)
    self.listener = listener
    Self.accept(on: listener) { [weak self] client in
      guard let self else {
        client.close()
        return
      }
      await self.admit(client)
    }
  }

  /// Accepts on a queue of its own. Built outside the main actor on purpose: a closure written in
  /// an isolated method is isolated too, and would trap when the queue runs it.
  private nonisolated static func accept(
    on listener: ToolChannelListener,
    admit: @escaping @MainActor @Sendable (ToolChannelConnection) async -> Void
  ) {
    listener.start { client in
      Task { @MainActor in await admit(client) }
    }
  }

  public func stop() {
    // A copy that found the socket taken never listened: the file is the other copy's, and
    // removing it would leave that copy's agents unable to reach it.
    listener?.stop()
    listener = nil
  }

  private func admit(_ client: ToolChannelConnection) async {
    guard let processIdentifier = client.ownPeerProcessIdentifier() else {
      client.close()
      return
    }
    let lineage = ProcessAncestry.lineage(of: processIdentifier).map {
      ProcessLineageEntry(
        processIdentifier: $0.processIdentifier,
        parentProcessIdentifier: $0.parentProcessIdentifier,
        startedAt: ProcessStartTime(seconds: $0.startSeconds, microseconds: $0.startMicroseconds))
    }
    let connection = BrowserChannelConnection(client)
    // Whom the connection speaks for is settled at its hello, which names the server; a line
    // before it is the web view's, as it was before servers were named.
    let admission = Admission()
    connection.serve { [weak self, weak connection] line in
      guard let self else { return nil }
      let hello = try? JSONDecoder().decode(JSONValue.self, from: line)
      let isHello = hello?["vibe"] != nil
      if admission.current == nil || isHello {
        let name = isHello ? hello?["server"]?.stringValue : nil
        guard let server = AgentToolServerDefinition.named(name).flatMap({ self.servers[$0.name] }),
          let process = BrowserChannelAuthorizer.process(
            of: lineage, among: await server.sessions())
        else {
          let refusal =
            AgentToolServerDefinition.named(name)?.refusal
            ?? "Polyvibe has no tool server of that name."
          connection?.refuse(refusal)
          return nil
        }
        admission.current = (process, server)
        if isHello { return BrowserChannelHandshake.welcome() }
      }
      guard let admitted = admission.current else { return nil }
      // An aside's process is let in while it is the aside's: one erased meanwhile, or answered,
      // does nothing more (#677).
      if admitted.process.caller == .aside {
        guard await admitted.server.sessions().contains(admitted.process) else { return nil }
      }
      return await BrowserCaller.$current.withValue(admitted.process.caller) {
        await BrowserMCPServer.respond(
          to: line, session: admitted.process.sessionID, runner: admitted.server.runner,
          server: admitted.server.definition)
      }
    }
  }
}

/// Whom one connection speaks for, once its hello has said which server it wants.
@MainActor
private final class Admission {
  var current: (process: SessionProcess, server: BrowserChannelListener.Server)?
}

/// One accepted connection: lines in on a thread of their own, each answered on the main actor,
/// answers out in the order they are ready.
final class BrowserChannelConnection: @unchecked Sendable {
  private let channel: ToolChannelConnection
  private let writes = DispatchQueue(label: "vibe.browser.connection.write")

  init(_ channel: ToolChannelConnection) {
    self.channel = channel
  }

  func refuse(_ reason: String) {
    // The hello, if it came, is not waited for: the answer is the same.
    channel.write(BrowserChannelHandshake.refused(reason))
    close()
  }

  func serve(_ respond: @escaping @MainActor @Sendable (Data) async -> Data?) {
    Thread.detachNewThread { [self] in
      let reader = LineReader(channel)
      while let line = reader.next() {
        guard !line.isEmpty else { continue }
        Task { @MainActor in
          guard let answer = await respond(line) else { return }
          self.write(answer)
        }
      }
      close()
    }
  }

  private func write(_ data: Data) {
    writes.async { [self] in _ = channel.write(data) }
  }

  /// Once every answer already queued has left.
  private func close() {
    writes.async { [self] in channel.close() }
  }
}
