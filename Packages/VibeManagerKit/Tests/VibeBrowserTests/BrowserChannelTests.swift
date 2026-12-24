import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeProcess
import VibeTerminal

@testable import VibeBrowser

#if canImport(Darwin)
  import Darwin

  nonisolated(unsafe) private var fixtureAnchor = 0
#endif

@MainActor
private final class RecordingRunner: BrowserToolRunning {
  var sessions: [SessionID] = []

  func run(tool: String, arguments: JSONValue, session: SessionID) async -> BrowserToolResult {
    sessions.append(session)
    return .text("ran \(tool)")
  }
}

/// A bridge to end from another task, which a `Process` allows.
private struct Bridge: @unchecked Sendable {
  let process: Process
}

@MainActor
private final class Hellos {
  var count = 0
}

@Suite("The channel between an agent's bridge and the application", .serialized)
@MainActor
struct BrowserChannelTests {
  private static func fixtureURL() throws -> URL {
    #if canImport(Darwin)
      var info = Dl_info()
      let found = withUnsafeMutablePointer(to: &fixtureAnchor) { dladdr($0, &info) }
      try #require(found != 0 && info.dli_fname != nil)
      var url = URL(fileURLWithPath: String(cString: info.dli_fname))
      while url.pathComponents.count > 1, url.pathExtension != "xctest" {
        url.deleteLastPathComponent()
      }
      let name = "VibeBrowserBridgeFixture"
    #else
      let url = try #require(Bundle.main.executableURL)
      #if os(Windows)
        let name = "VibeBrowserBridgeFixture.exe"
      #else
        let name = "VibeBrowserBridgeFixture"
      #endif
    #endif
    let fixture = url.deletingLastPathComponent().appendingPathComponent(name)
    try #require(FileManager.default.isExecutableFile(atPath: fixture.path))
    return fixture
  }

  /// A short path: `sun_path` holds 104 bytes. A pipe of its own on Windows.
  private static func socketPath() -> String {
    #if os(Windows)
      #"\\.\pipe\vbb-"# + UUID().uuidString
    #else
      "/tmp/vbb-\(UUID().uuidString.prefix(8)).sock"
    #endif
  }

  /// This test process, as a session's terminal: the bridge it starts descends from it.
  private static func thisProcess(as session: SessionID) throws -> SessionProcess {
    let entry = try #require(ProcessAncestry.entry(of: ProcessInfo.processInfo.processIdentifier))
    return SessionProcess(
      sessionID: session, processIdentifier: entry.processIdentifier,
      startedAt: ProcessStartTime(
        seconds: entry.startSeconds, microseconds: entry.startMicroseconds))
  }

  /// Starts the bridge, writes `lines` to it, and reads back as many answers as there are requests.
  private func exchange(
    socket: String, server: String? = nil, lines: [String], answers: Int
  ) async throws -> [JSONValue] {
    let process = Process()
    process.executableURL = try Self.fixtureURL()
    process.arguments = [socket] + (server.map { [BrowserBridge.serverFlag, $0] } ?? [])
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    // A bridge that never answers ends the wait, with the answers it gave.
    let bridge = Bridge(process: process)
    let watchdog = Task.detached {
      try await Task.sleep(for: .seconds(120))
      bridge.process.terminate()
    }
    defer { watchdog.cancel() }
    for line in lines {
      try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }
    let reader = output.fileHandleForReading
    let collected = await Task.detached { () -> [JSONValue] in
      var values: [JSONValue] = []
      var buffer = Data()
      while values.count < answers {
        let chunk = reader.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
          let line = buffer[buffer.startIndex..<newline]
          buffer = Data(buffer[(newline + 1)...])
          if let value = try? JSONDecoder().decode(JSONValue.self, from: line) {
            values.append(value)
          }
        }
      }
      return values
    }.value
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    return collected
  }

  private static func text(_ answer: JSONValue?) -> String {
    guard case .array(let content) = answer?["result"]?["content"] ?? .null else { return "" }
    return content.compactMap { $0["text"]?.stringValue }.joined()
  }

  private let call =
    #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"tabs_list","arguments":{}}}"#

  @Test("A bridge started from a session's terminal reaches that session's tools")
  func accepted() async throws {
    let session = SessionID()
    let runner = RecordingRunner()
    let path = Self.socketPath()
    let process = try Self.thisProcess(as: session)
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      }, runner: runner,
      sessions: { [process] })
    try listener.start()
    defer { listener.stop() }

    let answers = try await exchange(
      socket: path,
      lines: [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#, call], answers: 2)
    #expect(answers.count == 2)
    #expect(
      answers.first { $0["id"] == 2 }?["result"]?["content"] == [
        ["type": "text", "text": "ran tabs_list"]
      ])
    #expect(runner.sessions == [session])
  }

  @Test("A copy that found the socket taken leaves it to the copy listening on it, as it quits")
  func secondCopyKeepsTheSocket() throws {
    let path = Self.socketPath()
    let make = {
      BrowserChannelListener(
        socketPath: path,
        prepare: {
          // Nothing to prepare in a test.
        }, runner: RecordingRunner(),
        sessions: { [] })
    }
    let first = make()
    try first.start()
    defer { first.stop() }
    let second = make()
    #if os(Windows)
      #expect(throws: (any Error).self) { try second.start() }
      second.stop()
      // The pipe is still the first one's.
      #expect(throws: (any Error).self) { try make().start() }
    #else
      #expect(throws: POSIXError.self) { try second.start() }
      second.stop()
      #expect(FileManager.default.fileExists(atPath: path))
    #endif
  }

  @Test("A process from nowhere is refused, and told so, not that the application is closed")
  func refused() async throws {
    let runner = RecordingRunner()
    let path = Self.socketPath()
    let stranger = SessionProcess(
      sessionID: SessionID(), processIdentifier: 1,
      startedAt: ProcessStartTime(seconds: 0, microseconds: 0))
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      }, runner: runner,
      sessions: { [stranger] })
    try listener.start()
    defer { listener.stop() }

    let answers = try await exchange(socket: path, lines: [call], answers: 1)
    #expect(answers.first?["result"]?["isError"] == true)
    let text = Self.text(answers.first)
    #expect(text.contains(AgentToolServerDefinition.browser.refusal), "\(text)")
    #expect(!text.contains("not open"), "\(text)")
    #expect(runner.sessions.isEmpty)
  }

  @Test(
    "A bridge that names the coordination server reaches it, and only for the sessions it serves")
  func namedServer() async throws {
    let coordinator = SessionID()
    let browserRunner = RecordingRunner()
    let coordinationRunner = RecordingRunner()
    let path = Self.socketPath()
    let process = try Self.thisProcess(as: coordinator)
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      },
      servers: [
        .init(definition: .browser, runner: browserRunner, sessions: { [process] }),
        .init(definition: .coordination, runner: coordinationRunner, sessions: { [process] }),
      ])
    try listener.start()
    defer { listener.stop() }

    let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
    let call =
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sessions_list","arguments":{}}}"#
    let answers = try await exchange(
      socket: path, server: AgentToolServerDefinition.coordination.name, lines: [list, call],
      answers: 2)

    guard case .array(let tools) = answers.first(where: { $0["id"] == 1 })?["result"]?["tools"]
    else {
      Issue.record("no tools")
      return
    }
    #expect(tools.count == AgentToolServerDefinition.coordination.tools.count)
    #expect(coordinationRunner.sessions == [coordinator])
    #expect(browserRunner.sessions.isEmpty)
  }

  @Test("A session the coordination server does not serve is refused there, web view or not")
  func namedServerRefuses() async throws {
    let session = SessionID()
    let runner = RecordingRunner()
    let path = Self.socketPath()
    let process = try Self.thisProcess(as: session)
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      },
      servers: [
        .init(definition: .browser, runner: runner, sessions: { [process] }),
        .init(definition: .coordination, runner: runner, sessions: { [] }),
      ])
    try listener.start()
    defer { listener.stop() }

    let call =
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sessions_list","arguments":{}}}"#
    let answers = try await exchange(
      socket: path, server: AgentToolServerDefinition.coordination.name, lines: [call], answers: 1)
    #expect(answers.first?["result"]?["isError"] == true)
    #expect(runner.sessions.isEmpty)
    let text = Self.text(answers.first)
    #expect(text.contains(AgentToolServerDefinition.coordination.refusal), "\(text)")
    #expect(!text.contains("not open"), "\(text)")
  }

  @Test("A session let in a moment later is served at its next call, by the same bridge")
  func servedOnceKnown() async throws {
    let session = SessionID()
    let runner = RecordingRunner()
    let path = Self.socketPath()
    let process = try Self.thisProcess(as: session)
    let hellos = Hellos()
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      }, runner: runner,
      sessions: {
        hellos.count += 1
        return hellos.count == 1 ? [] : [process]
      })
    try listener.start()
    defer { listener.stop() }

    let again = call.replacingOccurrences(of: #""id":2"#, with: #""id":3"#)
    let answers = try await exchange(socket: path, lines: [call, again], answers: 2)
    #expect(answers.first { $0["id"] == 2 }?["result"]?["isError"] == true)
    #expect(Self.text(answers.first { $0["id"] == 3 }) == "ran tabs_list")
    #expect(runner.sessions == [session])
  }

  @Test("A connection ended before the welcome, or during a call, is not an application closed")
  func connectionEnded() async throws {
    for isWelcomed in [false, true] {
      let path = Self.socketPath()
      let listener = try ToolChannelListener(address: path)
      listener.start { client in
        Thread.detachNewThread {
          let reader = LineReader(client)
          _ = reader.next()
          if isWelcomed {
            client.write(BrowserChannelHandshake.welcome())
            _ = reader.next()
          }
          client.close()
        }
      }
      defer { listener.stop() }
      let answers = try await exchange(socket: path, lines: [call], answers: 1)
      #expect(answers.first?["result"]?["isError"] == true)
      #expect(
        Self.text(answers.first)
          == (isWelcomed
            ? BrowserBridge.interruptedMessage
            : BrowserBridge.ConnectionFailure.noAnswer.message(for: .browser)))
    }
  }

  private struct NobodyVerifier: TerminalHostPeerVerifier {
    func accepts(peerOf descriptor: TerminalHostChannel) -> Bool { false }
  }

  @Test("What listens and is not this application is told apart from nothing listening")
  func notRecognized() async throws {
    let path = Self.socketPath()
    let connect = { @Sendable () -> BrowserBridge.ConnectionFailure? in
      do throws(BrowserBridge.ConnectionFailure) {
        try BrowserBridge.connect(to: path, verifier: NobodyVerifier()).channel.close()
        return nil
      } catch {
        return error
      }
    }
    #expect(await Task.detached { connect() }.value == .closed)
    let listener = BrowserChannelListener(
      socketPath: path,
      prepare: {
        // Nothing to prepare in a test.
      }, runner: RecordingRunner(), sessions: { [] })
    try listener.start()
    defer { listener.stop() }
    #expect(await Task.detached { connect() }.value == .notRecognized)
  }

  @Test("With the application closed, the bridge still lists its tools and says why a call fails")
  func applicationClosed() async throws {
    let answers = try await exchange(
      socket: Self.socketPath(),
      lines: [#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, call], answers: 2)
    let list = try #require(answers.first { $0["id"] == 1 })
    guard case .array(let tools) = list["result"]?["tools"] ?? .null else {
      Issue.record("no tools")
      return
    }
    #expect(tools.count == BrowserToolCatalog.tools.count)
    let failed = try #require(answers.first { $0["id"] == 2 })
    #expect(failed["result"]?["isError"] == true)
    #expect(
      failed["result"]?["content"]
        == [["type": "text", "text": .string(BrowserBridge.closedMessage)]])
  }
}
