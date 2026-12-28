import CompanionCore
import CompanionWire
import Foundation
import Testing
import VibeApplication
import VibeCompanionLink

/// What the link says of the phones when the companion's agent goes (#919): each one gone, as if
/// it had left, for the feed and the main actor to let go of what they kept for it.
@Suite("The phones of an agent that went", .timeLimit(.minutes(1)))
struct CompanionLinkPeersTests {
  @Test("An agent that disconnects takes its phones with it, each said gone")
  func agentGone() async throws {
    // Short: a socket's path holds 103 bytes.
    let folder = URL(fileURLWithPath: "/tmp/vl-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let socket = folder.appendingPathComponent("l").path
    let link = CompanionLink(
      configuration: CompanionLink.Configuration(
        socketPath: socket, prepare: {},
        // Nothing there: no agent is launched, the test plays its part.
        agentBundle: folder.appendingPathComponent("None.app", isDirectory: true),
        stateDirectory: folder, installationID: "I", version: "1", buildLabel: "",
        verifier: SameUserCompanionPeerVerifier()),
      diagnostics: Diagnostics(log: NullDiagnosticLog(), pseudonym: .ephemeral()))
    let (said, saying) = AsyncStream.makeStream(of: String.self)
    await link.start(
      onTest: { _ in /* No tests here. */ },
      onRemote: { peer, message in saying.yield(message == nil ? "gone \(peer)" : "said \(peer)") })
    defer { Task { await link.stop() } }

    let descriptor = try #require(CompanionSocket.connect(to: socket))
    let agent = CompanionLinkConnection(descriptor: descriptor)
    agent.send(.remoteOpened(peer: "a-1", endpointID: "A"))
    agent.send(.remoteOpened(peer: "b-2", endpointID: "B"))
    agent.send(.remoteReceived(peer: "b-2", .show(sessionID: nil)))
    agent.send(.remoteClosed(peer: "a-1"))
    var heard: [String] = []
    var iterator = said.makeAsyncIterator()
    while heard.count < 2, let line = await iterator.next() { heard.append(line) }
    #expect(heard == ["said b-2", "gone a-1"])
    agent.close()
    // The one still connected, and it alone.
    #expect(await iterator.next() == "gone b-2")
  }
}
