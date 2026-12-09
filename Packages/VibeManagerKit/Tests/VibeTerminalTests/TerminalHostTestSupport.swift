import Foundation
import VibeApplication
import VibeDomain

@testable import VibeTerminal

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// The host, the client and the transport between them, for real: the server runs in the test,
// listening on a socket — a named pipe on Windows — of its own. Shared by the Mac's and Linux's
// suites (TerminalHostTests) and by Windows' (#502).

/// A host served from inside the test process.
final class InProcessTerminalHost: @unchecked Sendable {
  let location: TerminalHostLocation
  let server: TerminalHostServer
  private let listener: TerminalHostListener
  private let idle = IdleFlag()

  init(
    idleGracePeriod: Duration = .seconds(60),
    maximumRunningSessions: Int = TerminalHostServer.defaultMaximumRunningSessions,
    fullDiskAccess: (any FullDiskAccessProbe)? = nil,
    build: String = TerminalHostServer.currentBuild,
    offeredCapabilities: Set<String>? = nil,
    verifier: any TerminalHostPeerVerifier = SameUserPeerVerifier(),
    diagnostics: Diagnostics = .disabled,
    directory: URL? = nil
  ) throws {
    location = TerminalHostLocation(
      directory: directory
        ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("vmh-\(UUID().uuidString.prefix(8))", isDirectory: true))
    try location.prepare()
    let idle = idle
    let socketPath = location.socketPath
    server = TerminalHostServer(
      configuration: TerminalHostServer.Configuration(
        verifier: verifier, idleGracePeriod: idleGracePeriod,
        build: build, maximumRunningSessions: maximumRunningSessions, diagnostics: diagnostics,
        fullDiskAccess: fullDiskAccess, offeredCapabilities: offeredCapabilities),
      // Gone from the socket, as the real host is when it leaves.
      onIdle: {
        removeFile(socketPath)
        idle.set()
      }
    )
    listener = try TerminalHost.listen(at: location, into: server)
  }

  /// Generous replies: on a loaded CI runner a handshake past the default deadline falls back to
  /// a terminal in the test process, and every test about the host would then test nothing.
  func supervisor() -> HostedTerminalSupervisor {
    HostedTerminalSupervisor(
      configuration: HostedTerminalSupervisor.Configuration(
        location: location, launcher: nil, verifier: SameUserPeerVerifier(),
        replyTimeout: .seconds(30)))
  }

  var becameIdle: Bool { idle.isSet }

  func shutDown() async {
    listener.cancel()
    await server.stopEverything()
    try? FileManager.default.removeItem(at: location.directory)
  }
}

final class IdleFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool { lock.withLock { value } }

  func set() { lock.withLock { value = true } }
}

/// Everything a terminal said, from its history on, and how it ended.
actor Transcript {
  private var bytes: [UInt8] = []
  private(set) var state: TerminalProcessState
  private(set) var isFinished = false

  private init(history: [UInt8], state: TerminalProcessState) {
    bytes = history
    self.state = state
  }

  static func follow(_ session: any TerminalSession) async -> Transcript {
    let attachment = await session.attach()
    let transcript = Transcript(history: attachment.history.bytes, state: attachment.state)
    Task {
      for await event in attachment.events {
        await transcript.ingest(event)
      }
      await transcript.finish(await session.state())
    }
    return transcript
  }

  var text: String { String(decoding: bytes, as: UTF8.self) }

  // No deadline of their own: on a busy runner a terminal took more than ten seconds to print a
  // word and end. The time limit of the suites stops a wait that never comes.
  func waitFor(_ needle: String) async -> Bool {
    while !text.contains(needle), !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return text.contains(needle)
  }

  func waitForEnd() async -> Bool {
    while !isFinished, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return isFinished
  }

  private func ingest(_ event: TerminalEvent) {
    switch event {
    case .output(let chunk): bytes.append(contentsOf: chunk)
    case .stateChanged(let state): self.state = state
    case .historyTruncated, .outputDropped, .outputPulse: break
    }
  }

  private func finish(_ state: TerminalProcessState) {
    self.state = state
    isFinished = true
  }
}
