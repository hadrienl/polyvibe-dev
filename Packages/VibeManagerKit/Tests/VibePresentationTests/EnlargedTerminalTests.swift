import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation

/// A terminal made taller while an answer is typed to a dialog too tall for it (#915).
@MainActor
@Suite("A terminal held taller for an answer", .timeLimit(.minutes(1)))
struct EnlargedTerminalTests {
  private let session = WorkSession(
    name: "Tall", agent: SessionAgentConfiguration(providerID: "stub"), status: .closed,
    repositories: [RepositoryContext(path: "/workspace")])
  private let terminal = SizedTerminal()

  private func launched() async throws -> (SessionLauncher, TerminalPaneModel) {
    let launcher = SessionLauncher(
      supervisor: OneTerminal(terminal: terminal), repository: OneSession(session),
      agents: NoAgent(), viewportTimeout: .zero,
      screenReading: TerminalScreenReading(
        screen: { _, size, _ in "\(size.columns)x\(size.rows)" },
        screens: { _, _, _ in fatalError("Not read here") }, lastLines: { _, _ in [] },
        follower: { fatalError("Not read here") }),
      refuseLink: {})
    let plan = AgentLaunchPlan(
      providerID: AgentProviderID("stub"), executablePath: "/usr/bin/true", arguments: [],
      environment: [:], workingDirectoryPath: "/workspace", promptDelivery: .none)
    #expect(await launcher.launch(session: session, plan: plan))
    let pane = try #require(launcher.pane(for: session.id))
    while pane.status != .running, !Task.isCancelled { await Task.yield() }
    await pane.reportViewportSize(TerminalSize(columns: 100, rows: 20))
    return (launcher, pane)
  }

  @Test("Made taller, read at that size, then given its size back")
  func heldAndRestored() async throws {
    let (launcher, _) = try await launched()
    #expect(await launcher.enlargeTerminal(of: session.id, toRows: 60))
    #expect(await terminal.size == TerminalSize(columns: 100, rows: 60))
    #expect(await launcher.screen(of: session.id) == "100x60")
    await launcher.restoreTerminal(of: session.id)
    #expect(await terminal.size == TerminalSize(columns: 100, rows: 20))
    #expect(await launcher.screen(of: session.id) == "100x20")
  }

  @Test("A terminal as tall already is left alone")
  func tallEnough() async throws {
    let (launcher, _) = try await launched()
    #expect(await !launcher.enlargeTerminal(of: session.id, toRows: 20))
    #expect(await terminal.size == TerminalSize(columns: 100, rows: 20))
  }

  @Test("A view that measures itself meanwhile does not cut the dialog; its size comes back")
  func measuredMeanwhile() async throws {
    let (launcher, pane) = try await launched()
    #expect(await launcher.enlargeTerminal(of: session.id, toRows: 60))
    await pane.reportViewportSize(TerminalSize(columns: 90, rows: 25))
    #expect(await terminal.size == TerminalSize(columns: 90, rows: 60))
    #expect(await launcher.screen(of: session.id) == "90x60")
    await launcher.restoreTerminal(of: session.id)
    #expect(await terminal.size == TerminalSize(columns: 90, rows: 25))
  }

  @Test("Held by two answers at once, it is given back by the last")
  func twoAnswers() async throws {
    let (launcher, _) = try await launched()
    #expect(await launcher.enlargeTerminal(of: session.id, toRows: 60))
    #expect(await launcher.enlargeTerminal(of: session.id, toRows: 80))
    await launcher.restoreTerminal(of: session.id)
    #expect(await terminal.size == TerminalSize(columns: 100, rows: 80))
    await launcher.restoreTerminal(of: session.id)
    #expect(await terminal.size == TerminalSize(columns: 100, rows: 20))
  }
}

private actor SizedTerminal: TerminalSession {
  nonisolated let id = TerminalID()
  private(set) var size: TerminalSize?
  /// Held: a stream whose end is let go of is over.
  private var listeners: [AsyncStream<TerminalEvent>.Continuation] = []

  func attach() -> TerminalAttachment {
    let (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
    listeners.append(continuation)
    return TerminalAttachment(state: state(), history: history(), events: events)
  }

  func state() -> TerminalProcessState { .running(processIdentifier: 4_242) }
  func history() -> TerminalHistorySnapshot {
    TerminalHistorySnapshot(bytes: [], droppedByteCount: 0)
  }
  func write(_ bytes: [UInt8]) {}
  func resize(to size: TerminalSize) { self.size = size }
  func stop(gracePeriod: Duration) {}
  func kill() {}
}

private actor OneTerminal: TerminalSupervisor {
  private let terminal: SizedTerminal
  private var isStarted = false

  init(terminal: SizedTerminal) { self.terminal = terminal }

  func start(_ spec: TerminalSpec, for id: TerminalID) throws -> any TerminalSession {
    isStarted = true
    return terminal
  }
  func session(for id: TerminalID) -> (any TerminalSession)? { isStarted ? terminal : nil }
  func stop(id: TerminalID, gracePeriod: Duration) {}
  func stopAll(gracePeriod: Duration) {}
}

private actor OneSession: SessionRepository {
  private var stored: WorkSession

  init(_ session: WorkSession) { stored = session }
  func sessions() -> [WorkSession] { [stored] }
  func session(id: SessionID) -> WorkSession? { stored.id == id ? stored : nil }
  func save(_ session: WorkSession) { stored = session }
}

private struct NoAgent: AgentProviderResolving {
  func descriptors() async -> [AgentDescriptor] { [] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? { nil }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] { [:] }
}
