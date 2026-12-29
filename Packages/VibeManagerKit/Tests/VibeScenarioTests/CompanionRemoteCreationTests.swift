import CompanionCore
import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeComposition
@testable import VibeUI

private actor Sessions: SessionRepository {
  private var stored: [WorkSession] = []
  func sessions() -> [WorkSession] { stored }
  func session(id: SessionID) -> WorkSession? { stored.first { $0.id == id } }
  func save(_ session: WorkSession) {
    stored.removeAll { $0.id == session.id }
    stored.append(session)
  }
}

private struct Agent: AgentProvider {
  var descriptor: AgentDescriptor {
    AgentDescriptor(
      id: AgentProviderID("stub"), displayName: "Stub",
      capabilities: AgentCapabilities(
        supportsModelSelection: false, supportsInitialPrompt: true, supportsResume: false))
  }

  func availability(forceRefresh _: Bool) async -> AgentAvailability {
    AgentAvailability(
      state: .available, installation: nil,
      diagnostic: AgentDiagnostic(
        providerID: descriptor.id, providerName: descriptor.displayName, state: .available,
        summary: "Ready.", probedAt: Date(timeIntervalSince1970: 0), remediations: []))
  }

  func models() async -> [AgentModel] { [] }

  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: descriptor.id, executablePath: "/usr/bin/true", arguments: [],
      environment: [:], workingDirectoryPath: request.workingDirectoryPath, promptDelivery: .none)
  }
}

private struct Agents: AgentProviderResolving {
  func descriptors() async -> [AgentDescriptor] { [Agent().descriptor] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    id == Agent().descriptor.id ? Agent() : nil
  }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] {
    [Agent().descriptor.id: await Agent().availability(forceRefresh: forceRefresh)]
  }
}

/// What the phone is sent when it creates a session (#697): the list holding the session before
/// the answer that names it, which the phone opens at once.
@MainActor
@Suite("A session created from the phone, as the phone is told", .timeLimit(.minutes(1)))
struct CompanionRemoteCreationTests {
  @Test("The list with the session goes before the answer", arguments: [true, false])
  func listedBeforeAnswered(start: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("vibe-remote-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = AppModel(repository: Sessions(), agents: Agents())
    await model.load()

    let (messages, sent) = AsyncStream.makeStream(of: RemoteMessage.self)
    let server = CompanionRemoteServer(
      appModel: model, macName: "Mac", attachmentsFolder: folder,
      incomingFolder: folder.appendingPathComponent("Incoming", isDirectory: true),
      send: { _, message in sent.yield(message) })
    // As the link hands it over: to the feed first, then to the main actor.
    let hello = RemoteMessage.hello(
      protocolVersion: CompanionRemote.protocolVersion, deviceName: "iPhone")
    await server.feed.receive(hello, from: "P")
    server.receive(hello, from: "P")
    server.receive(
      .createSession(
        RemoteNewSession(
          name: "From the phone", folder: folder.path, agentID: "stub", modelID: nil,
          prompt: "Bonjour", start: start, coordinates: false)),
      from: "P")

    var listed: Set<String> = []
    var answered: String?
    for await message in messages {
      switch message {
      case .sessions(let sessions): listed = Set(sessions.map(\.id))
      case .created(let id):
        answered = id
      case .failure(let failure):
        Issue.record("The creation failed: \(failure)")
        return
      default: break
      }
      if answered != nil { break }
    }
    let id = try #require(answered)
    #expect(listed.contains(id))
  }

  @Test("The sessions are read while a phone is there, and no longer once the last one left (#919)")
  func observedWhileConnected() async throws {
    let model = AppModel(repository: Sessions(), agents: Agents())
    await model.load()
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("vibe-remote-\(UUID().uuidString)", isDirectory: true)
    let server = CompanionRemoteServer(
      appModel: model, macName: "Mac", attachmentsFolder: folder,
      incomingFolder: folder.appendingPathComponent("Incoming", isDirectory: true),
      send: { _, _ in /* Nobody listens. */ })
    #expect(!server.observesSessions)
    let hello = RemoteMessage.hello(
      protocolVersion: CompanionRemote.protocolVersion, deviceName: "iPhone")
    server.receive(hello, from: "A")
    server.receive(hello, from: "B")
    #expect(server.observesSessions)
    server.closed("A")
    #expect(server.observesSessions)
    server.closed("B")
    #expect(!server.observesSessions)
    server.receive(hello, from: "C")
    #expect(server.observesSessions)
    server.linkLost()
    #expect(!server.observesSessions)
  }
}
