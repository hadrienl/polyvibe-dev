import Foundation
import VibeDomain

/// Sets a launch up with the tools of the session's web view (#69): the tool server the agent loads,
/// and, in its terminal, the `vibe` command and where its socket is.
///
/// Applied to every launch — a start, a restart, a resume, a switch — so that whichever way an agent
/// comes back, it comes back with its tools. An agent adopted from the terminal host keeps the
/// command line it was started with.
@MainActor
public struct ProvideAgentTools {
  public struct Setup: Sendable {
    public let servers: [AgentToolServer]
    /// Put in front of the terminal's `PATH`: where the `vibe` command is.
    public let pathPrefix: String?
    public let environment: [String: String]

    public init(servers: [AgentToolServer], pathPrefix: String?, environment: [String: String]) {
      self.servers = servers
      self.pathPrefix = pathPrefix
      self.environment = environment
    }
  }

  private let agents: any AgentProviderResolving
  /// `nil` when the agents are not given the web view: Settings › Web View.
  private let setup: @MainActor () -> Setup?
  /// The coordination tool server (#352), given to every session but a child; `nil` when there is
  /// none.
  private let coordination: @MainActor () -> AgentToolServer?
  /// The voice's tool server (#777), given to every session, a child included; `nil` when there
  /// is none.
  private let voice: @MainActor () -> AgentToolServer?
  /// Where the agents create their worktrees (#432): Settings › Worktrees.
  private let worktrees: @MainActor () -> WorktreeLocationSettings?
  /// Whether every child publishes artifacts (#725): Settings › Coordination, read at each launch.
  private let everyChildPublishesArtifacts: @MainActor () -> Bool
  /// A coordinator's commitments (#796), given back at each launch with its instructions.
  private let obligations: @MainActor (SessionID) async throws -> [CoordinationObligation]

  public init(
    agents: any AgentProviderResolving, setup: @escaping @MainActor () -> Setup?,
    coordination: @escaping @MainActor () -> AgentToolServer? = { nil },
    voice: @escaping @MainActor () -> AgentToolServer? = { nil },
    worktrees: @escaping @MainActor () -> WorktreeLocationSettings? = { nil },
    everyChildPublishesArtifacts: @escaping @MainActor () -> Bool = { false },
    obligations: @escaping @MainActor (SessionID) async throws -> [CoordinationObligation] = {
      _ in []
    }
  ) {
    self.agents = agents
    self.setup = setup
    self.coordination = coordination
    self.voice = voice
    self.worktrees = worktrees
    self.everyChildPublishesArtifacts = everyChildPublishesArtifacts
    self.obligations = obligations
  }

  /// - Parameter session: the session launched. Every session gets the voice (#777), and every
  ///   one but a child the coordination tools, on top of the web view's (#352), whether or not agents are given the web view: they
  ///   serve once the user turns coordination on, without a restart. A session it is on for is
  ///   given the coordinator's instructions as well. Every session is told where to create its
  ///   worktrees (#432), in the same instructions: an agent takes them once. A session kept
  ///   without artifacts is started without the tool that publishes them (#725), unless the user
  ///   lets every child publish them: the setting is read here, so it reaches a child at its next
  ///   start. A coordinator is given its open commitments back with its instructions (#796):
  ///   whichever way it comes back — a restart after a quota, a switch of agent —, it is not left
  ///   to remember them.
  public func callAsFunction(_ plan: AgentLaunchPlan, for session: WorkSession? = nil) async
    -> AgentLaunchPlan
  {
    var plan = plan
    var instructions: [String] = []
    if let session, session.withoutArtifacts, !everyChildPublishesArtifacts(),
      let limiting = await agents.provider(id: plan.providerID) as? any AgentArtifactLimiting
    {
      plan = limiting.withoutArtifacts(plan)
    }
    var servers: [AgentToolServer] = []
    if let session, CoordinationPolicy.mayCoordinate(session), let server = coordination() {
      servers.append(server)
      if session.coordination?.isCoordinator == true {
        instructions.append(CoordinatorInstructions.text)
        do {
          if let open = CoordinatorInstructions.openObligations(try await obligations(session.id)) {
            instructions.append(open)
          }
        } catch {
          instructions.append(CoordinatorInstructions.unreadableObligations)
        }
      }
    }
    // The voice, for every session, a child included, whether or not agents are given the web
    // view (#777).
    if session != nil, let server = voice() { servers.append(server) }
    if !servers.isEmpty,
      let serving = await agents.provider(id: plan.providerID) as? any AgentToolServing
    {
      plan = serving.providingTools(servers, to: plan)
    }
    if let session, let settings = worktrees(),
      let text = WorktreeInstructions.text(
        for: session, agent: plan.providerID, settings: settings)
    {
      instructions.append(text)
    }
    if !instructions.isEmpty,
      let instructing = await agents.provider(id: plan.providerID) as? any AgentInstructing
    {
      plan = instructing.instructing(instructions.joined(separator: "\n\n"), to: plan)
    }
    guard let setup = setup() else { return plan }
    var environment = setup.environment
    if let prefix = setup.pathPrefix {
      #if os(Windows)
        // Windows ignores the case of a variable's name: its `PATH` is written `Path`.
        let separator: Character = ";"
        let key =
          plan.environment.keys.first { $0.caseInsensitiveCompare("PATH") == .orderedSame }
          ?? "PATH"
      #else
        let separator: Character = ":"
        let key = "PATH"
      #endif
      let path =
        plan.environment[key].flatMap { $0.isEmpty ? nil : $0 }
        ?? TerminalEnvironment.fallbackPath
      let parts = path.split(separator: separator).map(String.init)
      environment[key] = parts.contains(prefix) ? path : "\(prefix)\(separator)\(path)"
    }
    let serving = await agents.provider(id: plan.providerID) as? any AgentToolServing
    let withEnvironment = plan.adding(options: [], environment: environment)
    guard let serving else { return withEnvironment }
    return serving.providingTools(setup.servers, to: withEnvironment)
  }
}
