import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeUI

/// A session the phone asks for is answered once it is listed, not once its agent runs (#697): the
/// phone gives up after thirty seconds, and a launch can wait longer than that on the user.
@MainActor
@Suite("A session created from the phone", .timeLimit(.minutes(1)))
struct CompanionCreationTests {
  @Test("Answered while its launch still waits, and listed by then; the launch goes on")
  func answeredBeforeLaunch() async throws {
    let path = NSTemporaryDirectory().appending("vibe-companion-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let gate = ProbeGate()
    var provider = WorkspaceProvider()
    provider.launchGate = gate
    let repository = WorkspaceRepository(sessions: [])
    let registry = WorkspaceRegistry(providers: [provider])
    let launcher = SessionLauncher(
      supervisor: WorkspaceSupervisor(), repository: repository, agents: registry,
      prepareLaunch: PrepareAgentLaunch(agents: registry), viewportTimeout: .zero)
    let model = AppModel(repository: repository, agents: registry, launcher: launcher)
    await model.load()

    // The gate stays closed: were the answer to wait for the launch, this would never return.
    let id = try await model.createCompanionSession(
      name: "From the phone", folder: path, providerID: "stub", modelID: nil, prompt: "Bonjour",
      start: true, coordinates: false)
    #expect(model.sessions.map(\.id).contains(id))
    #expect(launcher.pane(for: id) == nil)

    await gate.open()
    // A state is waited for, not a deadline: the bound only stops a test that would hang.
    for _ in 0..<2000 where launcher.pane(for: id) == nil {
      try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(launcher.pane(for: id) != nil)
  }
}
