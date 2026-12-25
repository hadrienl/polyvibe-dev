import Foundation
import Observation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeUI

/// A session the phone asks for is answered once it is listed, not once its agent runs (#697): the
/// phone gives up after thirty seconds, and a launch can wait longer than that on the user.
@MainActor
@Suite("A session created from the phone", .timeLimit(.minutes(1)))
struct CompanionCreationTests {
  private struct Fixture {
    let model: AppModel
    let launcher: SessionLauncher
    let gate: LaunchGate
    let folder: String
  }

  private func fixture(
    folder: String = NSTemporaryDirectory().appending("vibe-companion-\(UUID().uuidString)"),
    sessions: [WorkSession] = []
  ) async throws -> Fixture {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let gate = LaunchGate()
    var provider = WorkspaceProvider()
    provider.launchGate = gate
    let repository = WorkspaceRepository(sessions: sessions)
    let registry = WorkspaceRegistry(providers: [provider])
    let launcher = SessionLauncher(
      supervisor: WorkspaceSupervisor(), repository: repository, agents: registry,
      prepareLaunch: PrepareAgentLaunch(agents: registry), viewportTimeout: .zero)
    let model = AppModel(repository: repository, agents: registry, launcher: launcher)
    await model.load()
    return Fixture(model: model, launcher: launcher, gate: gate, folder: folder)
  }

  private func create(in fixture: Fixture, start: Bool) async throws -> SessionID {
    try await fixture.model.createCompanionSession(
      name: "From the phone", folder: fixture.folder, providerID: "stub", modelID: nil,
      prompt: "Bonjour", start: start, coordinates: false)
  }

  @Test("Answered while its launch waits at the gate, listed by then; the launch goes on")
  func answeredBeforeLaunch() async throws {
    let fixture = try await fixture()
    defer { try? FileManager.default.removeItem(atPath: fixture.folder) }
    let creating = Task { try await create(in: fixture, start: true) }
    await fixture.gate.reached()
    // The launch is held at the gate, which stays closed: an answer that waited for the launch
    // would never come, and the time limit would fail the test.
    let id = try await creating.value
    #expect(fixture.model.sessions.map(\.id).contains(id))
    #expect(fixture.launcher.pane(for: id) == nil)
    // Under way: the phone is told it is starting, and a Start meanwhile starts nothing.
    #expect(fixture.model.companionAgentRuns(id))
    #expect(fixture.model.sessions.first { $0.id == id }?.status != .active)

    await fixture.gate.open()
    await observed { !fixture.launcher.launchesInFlight.contains(id) }
    #expect(fixture.launcher.pane(for: id) != nil)
    #expect(await fixture.gate.entries == 1)
  }

  @Test("A session to wait in To Do is answered too, and nothing is launched")
  func answeredWithoutLaunch() async throws {
    let fixture = try await fixture()
    defer { try? FileManager.default.removeItem(atPath: fixture.folder) }
    let id = try await create(in: fixture, start: false)
    #expect(fixture.model.sessions.map(\.id).contains(id))
    #expect(!fixture.model.companionAgentRuns(id))
    #expect(fixture.launcher.pane(for: id) == nil)
    #expect(await fixture.gate.entries == 0)
  }

  @Test("A second start while the first waits starts nothing: one consent, one terminal")
  func noConcurrentStart() async throws {
    let folder = NSTemporaryDirectory().appending("vibe-companion-\(UUID().uuidString)")
    let session = WorkSession(
      name: "Twice", agent: SessionAgentConfiguration(providerID: "stub"), status: .closed,
      createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1),
      repositories: [RepositoryContext(path: folder)])
    let fixture = try await fixture(folder: folder, sessions: [session])
    defer { try? FileManager.default.removeItem(atPath: fixture.folder) }
    let plan = try await WorkspaceProvider().launchPlan(
      for: AgentLaunchRequest(workingDirectoryPath: fixture.folder))
    let first = Task { await fixture.launcher.launch(session: session, plan: plan) }
    await fixture.gate.reached()
    #expect(fixture.launcher.isRunning(session.id))

    // Returns at once, the gate still closed: it found the first under way.
    #expect(await fixture.launcher.launch(session: session, plan: plan))
    #expect(await fixture.gate.entries == 1)

    await fixture.gate.open()
    #expect(await first.value)
    #expect(await fixture.gate.entries == 1)
    #expect(fixture.launcher.pane(for: session.id) != nil)
    #expect(!fixture.launcher.launchesInFlight.contains(session.id))
  }
}

/// Returns once `condition` holds, woken by the observation of what it reads rather than by a
/// clock.
@MainActor
private func observed(_ condition: @escaping () -> Bool) async {
  while !condition() {
    await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
      withObservationTracking {
        _ = condition()
      } onChange: {
        changed.resume()
      }
    }
  }
}
