import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation

/// The files written for the agents' launches (#826): gone once no agent can read them, never
/// before.
@MainActor
@Suite("The files of the agents' launches")
struct LaunchFilesTests {
  @MainActor
  private final class Workspace {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("AgentLaunches-\(UUID().uuidString)", isDirectory: true)
    let store: SessionStore
    let supervisor = Supervisor()
    let runtime: RuntimeStore
    let recorder: SessionRuntimeRecorder
    let launcher: SessionLauncher

    init(_ sessions: [WorkSession], previous: SessionRuntimeState? = nil) {
      store = SessionStore(sessions)
      runtime = RuntimeStore(previous)
      recorder = SessionRuntimeRecorder(store: runtime)
      launcher = Self.launcher(supervisor, store, recorder)
      launcher.launchFiles = AgentLaunchFiles(directory: folder)
    }

    static func launcher(
      _ supervisor: Supervisor, _ store: SessionStore, _ recorder: SessionRuntimeRecorder
    ) -> SessionLauncher {
      SessionLauncher(
        supervisor: supervisor, repository: store, agents: NoAgents(), recorder: recorder,
        viewportTimeout: .zero,
        screenReading: TerminalScreenReading(
          screen: { _, _, _ in "" }, screens: { _, _, _ in fatalError("Not read here") },
          lastLines: { _, _ in [] }, follower: { fatalError("Not read here") }),
        refuseLink: {})
    }

    func write(_ name: String, named file: String = "settings.json") throws {
      let session = folder.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
      try Data("{}".utf8).write(to: session.appendingPathComponent(file))
    }

    func write(for id: SessionID) throws {
      try write(id.rawValue.uuidString)
      try write(id.rawValue.uuidString, named: "first-message.txt")
    }

    var names: Set<String> {
      Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    func hasFiles(_ id: SessionID) -> Bool { names.contains(id.rawValue.uuidString) }

    func archive(_ id: SessionID) async throws {
      _ = try await ArchiveSession(repository: store, runtime: launcher)(id: id)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
  }

  private static let plan = AgentLaunchPlan(
    providerID: AgentProviderID("stub"), executablePath: "/usr/bin/true", arguments: [],
    environment: [:], workingDirectoryPath: "/workspace", promptDelivery: .none)

  private static func session(_ name: String, _ status: SessionStatus = .closed) -> WorkSession {
    WorkSession(
      name: name, agent: SessionAgentConfiguration(providerID: "stub"), status: status,
      repositories: [RepositoryContext(path: "/workspace")])
  }

  @Test("Archived, a session leaves none; closed, it keeps its own, to be resumed")
  func archived() async throws {
    let archived = Self.session("Archived")
    let closed = Self.session("Closed")
    let workspace = Workspace([archived, closed])
    defer { workspace.remove() }
    for session in [archived, closed] {
      try workspace.write(for: session.id)
      #expect(await workspace.launcher.launch(session: session, plan: Self.plan))
    }
    _ = try await CloseSession(repository: workspace.store, runtime: workspace.launcher)(
      id: closed.id)
    #expect(workspace.hasFiles(closed.id))
    #expect(workspace.hasFiles(archived.id))
    try await workspace.archive(archived.id)
    #expect(!workspace.hasFiles(archived.id))
    #expect(workspace.hasFiles(closed.id))
  }

  @Test("An agent that would not stop keeps its files, its session archived")
  func unreachable() async throws {
    let session = Self.session("Stuck")
    let workspace = Workspace([session])
    defer { workspace.remove() }
    try workspace.write(for: session.id)
    await workspace.supervisor.setStopsInto(
      .failed(.processOutcomeUnknown(processIdentifier: 999_999)))
    #expect(await workspace.launcher.launch(session: session, plan: Self.plan))
    try await workspace.archive(session.id)
    #expect(workspace.hasFiles(session.id))
    // That process, gone by the next launch, holds nothing any more.
    let next = Self.relaunched(workspace)
    await next.sweepLaunchFiles()
    #expect(!workspace.hasFiles(session.id))
  }

  /// Another launcher on the same store and files, which knows of no terminal.
  private static func relaunched(_ workspace: Workspace) -> SessionLauncher {
    let launcher = Workspace.launcher(
      Supervisor(), workspace.store, SessionRuntimeRecorder(store: RuntimeStore(nil)))
    launcher.launchFiles = AgentLaunchFiles(directory: workspace.folder)
    return launcher
  }

  @Test("An agent that would not stop, still there at the next launch, keeps its files")
  func stillThere() async throws {
    let session = Self.session("Stuck")
    let workspace = Workspace([session])
    defer { workspace.remove() }
    try workspace.write(for: session.id)
    // This very process: one that is there, and whose start is known.
    await workspace.supervisor.setStopsInto(
      .failed(
        .processOutcomeUnknown(processIdentifier: ProcessInfo.processInfo.processIdentifier)))
    #expect(await workspace.launcher.launch(session: session, plan: Self.plan))
    try await workspace.archive(session.id)
    await Self.relaunched(workspace).sweepLaunchFiles()
    #expect(workspace.hasFiles(session.id))
  }

  @Test("An agent that would not stop as its session closed keeps its files, archived later")
  func closedThenArchived() async throws {
    let session = Self.session("Stuck")
    let workspace = Workspace([session])
    defer { workspace.remove() }
    try workspace.write(for: session.id)
    await workspace.supervisor.setStopsInto(
      .failed(
        .processOutcomeUnknown(processIdentifier: ProcessInfo.processInfo.processIdentifier)))
    #expect(await workspace.launcher.launch(session: session, plan: Self.plan))
    _ = try await CloseSession(repository: workspace.store, runtime: workspace.launcher)(
      id: session.id)
    let next = Self.relaunched(workspace)
    _ = try await ArchiveSession(repository: workspace.store, runtime: next)(id: session.id)
    #expect(workspace.hasFiles(session.id))
  }

  @Test("Archived after a crash, a session whose agent may still be there keeps its files")
  func survivor() async throws {
    let survivor = Self.session("Still there")
    let ended = Self.session("Ended")
    let now = Date()
    let own = ProcessInfo.processInfo.processIdentifier
    let previous = SessionRuntimeState(
      phase: .running, processIdentifier: 1, launchedAt: now, updatedAt: now,
      sessions: [
        SessionRuntimeRecord(
          sessionID: survivor.id, processGroup: own,
          processStartedAt: SystemProcessLivenessProbe().startTime(of: own)),
        SessionRuntimeRecord(sessionID: ended.id, processGroup: 999_999, processStartedAt: now),
      ])
    let workspace = Workspace([survivor, ended], previous: previous)
    defer { workspace.remove() }
    await workspace.recorder.claim()
    for session in [survivor, ended] {
      try workspace.write(for: session.id)
      try await workspace.archive(session.id)
    }
    #expect(workspace.hasFiles(survivor.id))
    #expect(!workspace.hasFiles(ended.id))
  }

  @Test("Archived while a host that did not answer may run its agent, a session keeps its files")
  func sealed() async throws {
    let session = Self.session("Out of reach")
    let workspace = Workspace([session])
    defer { workspace.remove() }
    try workspace.write(for: session.id)
    await workspace.recorder.seal()
    try await workspace.archive(session.id)
    #expect(workspace.hasFiles(session.id))
  }

  @Test("At launch, those of sessions archived or gone are taken away, and no others")
  func sweep() async throws {
    let running = Self.session("Running")
    let closed = Self.session("Closed")
    let archived = Self.session("Archived", .archived)
    let kept = Self.session("Archived, its agent still there", .archived)
    let gone = SessionID()
    let workspace = Workspace([running, closed, archived, kept])
    defer { workspace.remove() }
    for id in [running.id, closed.id, archived.id, kept.id, gone] {
      try workspace.write(for: id)
    }
    // Not named by a launch: not ours to delete.
    try workspace.write("Notes")
    try workspace.write(gone.rawValue.uuidString.lowercased() + "-copy")
    #expect(await workspace.launcher.launch(session: running, plan: Self.plan))
    _ = await workspace.supervisor.start(kept.id.agentTerminal)

    await workspace.launcher.sweepLaunchFiles()

    #expect(workspace.hasFiles(running.id))
    #expect(workspace.hasFiles(closed.id))
    #expect(workspace.hasFiles(kept.id))
    #expect(!workspace.hasFiles(archived.id))
    #expect(!workspace.hasFiles(gone))
    #expect(workspace.names.contains("Notes"))
    #expect(workspace.names.count == 5)
  }

  @Test("A store unread or empty, another copy at work: nothing is taken away")
  func sweepInDoubt() async throws {
    let archived = Self.session("Archived", .archived)
    let gone = SessionID()
    let unread = Workspace([archived])
    let empty = Workspace([])
    let sealed = Workspace([archived])
    await unread.store.fail()
    await sealed.recorder.seal()
    for workspace in [unread, empty, sealed] {
      defer { workspace.remove() }
      try workspace.write(for: archived.id)
      try workspace.write(for: gone)
      await workspace.launcher.sweepLaunchFiles()
      #expect(workspace.hasFiles(archived.id))
      #expect(workspace.hasFiles(gone))
    }
  }

  @Test("An agent the last run recorded, its session gone from the store, keeps its files")
  func recordedAgent() async throws {
    let gone = SessionID()
    let now = Date()
    let previous = SessionRuntimeState(
      phase: .running, processIdentifier: 1, launchedAt: now, updatedAt: now,
      sessions: [SessionRuntimeRecord(sessionID: gone, processGroup: 4_242)])
    let workspace = Workspace([Self.session("Other")], previous: previous)
    defer { workspace.remove() }
    try workspace.write(for: gone)
    await workspace.recorder.claim()
    await workspace.launcher.sweepLaunchFiles()
    #expect(workspace.hasFiles(gone))
  }

  @Test("Brought back and started while its files are about to go, a session keeps them")
  func startedMeanwhile() async throws {
    let session = Self.session("Back", .archived)
    let workspace = Workspace([session])
    defer { workspace.remove() }
    try workspace.write(for: session.id)
    // The store answered "archived"; the session is restored and started before the terminal is
    // asked about.
    let launcher = workspace.launcher
    let store = workspace.store
    await workspace.supervisor.setOnNextLookup { @MainActor in
      _ = try? await RestoreSession(repository: store)(id: session.id)
      if let restored = await store.session(id: session.id) {
        #expect(await launcher.launch(session: restored, plan: Self.plan))
      }
    }
    await launcher.sweepLaunchFiles()
    #expect(launcher.isRunning(session.id))
    #expect(workspace.hasFiles(session.id))
  }

  /// Refused until then, the agent's tools said the application was closed (#847).
  @Test("An agent's process is told of before the launch, or the adoption, writes to the disk")
  func processToldFirst() async throws {
    let started = Self.session("Started")
    let adopted = Self.session("Adopted", .active)
    let workspace = Workspace([started, adopted])
    defer { workspace.remove() }
    let log = Log()
    workspace.launcher.processDidStart = { id, pid in log.lines.append("\(id) runs as \(pid)") }
    let write: @MainActor @Sendable () -> Void = { log.lines.append("write") }
    await workspace.store.setOnSave(write)
    await workspace.runtime.setOnWrite(write)

    #expect(await workspace.launcher.launch(session: started, plan: Self.plan))
    #expect(log.lines.first == "\(started.id) runs as 4242")
    #expect(log.lines.contains("write"))

    log.lines = []
    _ = await workspace.supervisor.start(adopted.id.agentTerminal)
    #expect(await workspace.launcher.adopt(adopted))
    #expect(log.lines.first == "\(adopted.id) runs as 4242")
    #expect(log.lines.contains("write"))
  }
}

@MainActor
private final class Log {
  var lines: [String] = []
}

private struct Unreadable: Error {}

private actor SessionStore: SessionRepository {
  private var stored: [WorkSession]
  private var isUnreadable = false

  init(_ sessions: [WorkSession]) { stored = sessions }

  func fail() { isUnreadable = true }

  private var onSave: (@MainActor @Sendable () -> Void)?
  func setOnSave(_ action: @escaping @MainActor @Sendable () -> Void) { onSave = action }

  func sessions() throws -> [WorkSession] {
    if isUnreadable { throw Unreadable() }
    return stored
  }

  func session(id: SessionID) -> WorkSession? { stored.first { $0.id == id } }

  func save(_ session: WorkSession) async {
    await onSave?()
    stored.removeAll { $0.id == session.id }
    stored.append(session)
  }
}

private actor RuntimeStore: SessionRuntimeStateStore {
  private var state: SessionRuntimeState?
  init(_ state: SessionRuntimeState?) { self.state = state }
  func read() -> SessionRuntimeState? { state }
  private var onWrite: (@MainActor @Sendable () -> Void)?
  func setOnWrite(_ action: @escaping @MainActor @Sendable () -> Void) { onWrite = action }
  func write(_ state: SessionRuntimeState) async {
    await onWrite?()
    self.state = state
  }
  func clear() { state = nil }
}

private actor Supervisor: TerminalSupervisor {
  private var terminals: [TerminalID: Terminal] = [:]
  private var stopsInto = TerminalProcessState.terminated(signal: 15)
  private var onNextLookup: (@Sendable () async -> Void)?

  func setStopsInto(_ state: TerminalProcessState) { stopsInto = state }
  func setOnNextLookup(_ action: @escaping @Sendable () async -> Void) { onNextLookup = action }

  func start(_ id: TerminalID) -> Terminal {
    let terminal = Terminal(id: id, stopsInto: stopsInto)
    terminals[id] = terminal
    return terminal
  }

  func start(_ spec: TerminalSpec, for id: TerminalID) throws -> any TerminalSession { start(id) }

  func session(for id: TerminalID) async -> (any TerminalSession)? {
    let found = terminals[id]
    if let action = onNextLookup {
      onNextLookup = nil
      await action()
    }
    return found
  }

  func stop(id: TerminalID, gracePeriod: Duration) async {
    await terminals[id]?.stop(gracePeriod: gracePeriod)
  }

  func stopAll(gracePeriod: Duration) {}
}

private actor Terminal: TerminalSession {
  nonisolated let id: TerminalID
  private let stopsInto: TerminalProcessState
  private var current = TerminalProcessState.running(processIdentifier: 4_242)
  private var listeners: [AsyncStream<TerminalEvent>.Continuation] = []

  init(id: TerminalID, stopsInto: TerminalProcessState) {
    self.id = id
    self.stopsInto = stopsInto
  }

  func attach() -> TerminalAttachment {
    let (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
    listeners.append(continuation)
    return TerminalAttachment(state: current, history: history(), events: events)
  }

  func state() -> TerminalProcessState { current }
  func history() -> TerminalHistorySnapshot {
    TerminalHistorySnapshot(bytes: [], droppedByteCount: 0)
  }
  func write(_ bytes: [UInt8]) {}
  func resize(to size: TerminalSize) {}
  func stop(gracePeriod: Duration) {
    current = stopsInto
    for listener in listeners { listener.yield(.stateChanged(current)) }
  }
  func kill() { stop(gracePeriod: .zero) }
}

private struct NoAgents: AgentProviderResolving {
  func descriptors() async -> [AgentDescriptor] { [] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? { nil }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] { [:] }
}
