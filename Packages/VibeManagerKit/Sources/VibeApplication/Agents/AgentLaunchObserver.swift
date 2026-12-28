import Foundation
import VibeDomain

/// Whether an observer still reads the terminal after a piece of its output (#248).
public enum AgentOutputDemand: Sendable {
  case more
  /// It found what it was reading for: the launcher stops handing it the output.
  case enough
}

/// What watches one launch long enough to keep what makes it resumable.
///
/// The two CLIs reveal their session identifier in ways that have nothing in common — one is
/// told which identifier to use, the other has to be discovered — so the knowledge stays inside
/// each provider and only this shape crosses into the application.
public protocol AgentLaunchObserver: Sendable {
  /// Whether this observer reads the terminal at all. One that does not is never handed the
  /// output, which spares a decode of every block the agent writes (#248).
  var readsOutput: Bool { get }
  func launched(plan: AgentLaunchPlan) async
  /// The same, knowing whether the CLI will really run the hooks the plan carries: approved, or
  /// not needing an approval (#144). A plan whose hooks may still be refused in the terminal is
  /// launched with `false`.
  func launched(plan: AgentLaunchPlan, hooksApproved: Bool) async
  /// Reads a piece of the terminal's output, decoded, and says whether it wants the rest.
  func observe(output: String) async -> AgentOutputDemand
  func finished() async
  /// The identifier this launch gave its conversation and has not yet seen written down, if any:
  /// asked when the application lets go of a process the terminal host keeps, so that the next
  /// instance can keep watching for it (#141).
  func awaitedResumeIdentifier() async -> String?
  /// Takes up the watch of a process another instance of the application launched and the
  /// terminal host kept: `identifier` is the one it was still waiting for (#141). There is no plan
  /// to read it from, only what that instance wrote down.
  func adopted(awaitedResumeIdentifier identifier: String) async
  /// The agent named its conversation itself, through the hooks of this very process (#144): the
  /// one report that cannot belong to another launch. Given to the observer of a launch, and to
  /// the observer of a process adopted from the terminal host.
  func conversationNamed(_ identifier: String) async
}

extension AgentLaunchObserver {
  /// Observers read the terminal unless they say otherwise.
  public var readsOutput: Bool { true }

  public func launched(plan: AgentLaunchPlan, hooksApproved: Bool) async {
    await launched(plan: plan)
  }

  /// A CLI that is not told its identifier has none to wait for: it is discovered or it is not.
  public func awaitedResumeIdentifier() async -> String? { nil }

  public func adopted(awaitedResumeIdentifier identifier: String) async {
    // Nothing was waited for, so there is nothing to take up.
  }

  public func conversationNamed(_ identifier: String) async {
    // A CLI told its identifier up front has nothing to learn from the report.
  }
}

/// Implemented by the providers that have something to watch. A provider without it simply has
/// no identifier to keep, which is not a failure.
public protocol AgentLaunchObserverProviding: Sendable {
  func launchObserver(
    for sessionID: SessionID,
    repository: any SessionRepository
  ) -> any AgentLaunchObserver
}

/// Under which agent a launch's conversation is recorded: its own, or — for an endpoint (#107) —
/// the endpoint's, with the command line agent that ran it.
public struct AgentResumeRecording: Hashable, Sendable {
  public var providerID: String
  public var harnessID: String?

  public init(providerID: String, harnessID: String? = nil) {
    self.providerID = providerID
    self.harnessID = harnessID
  }
}

/// Implemented by the providers that must do something just before their process starts, and not
/// before: an endpoint starts its gateway and gives the session its token (#107). A plan is also
/// built to validate a form, many times; a launch is prepared once, when it happens.
public protocol AgentLaunchPreparing: Sendable {
  /// The plan as it will run, or an error the session shows instead of starting.
  func preparingLaunch(_ plan: AgentLaunchPlan, session: SessionID) async throws -> AgentLaunchPlan
}

/// Implemented by the providers whose options may not fit the command line of the program that was
/// found: npm's `claude.cmd` and `codex.cmd` on Windows, which `cmd.exe` runs (#505).
public protocol AgentLaunchFitting: Sendable {
  /// The same launch, the options the program could not be handed written to files in `directory`,
  /// or the plan as it is when they all fit.
  func fittingLaunch(_ plan: AgentLaunchPlan, filesIn directory: URL) throws -> AgentLaunchPlan
}

/// Prepares a launch with its provider, when the provider has something to prepare.
public struct PrepareAgentLaunch: Sendable {
  private let agents: any AgentProviderResolving
  /// Where a launch's files go, in a folder for each session; `nil` where no launch needs any.
  private let files: URL?

  public init(agents: any AgentProviderResolving, files: URL? = nil) {
    self.agents = agents
    self.files = files
  }

  public func callAsFunction(_ plan: AgentLaunchPlan, session: SessionID) async throws
    -> AgentLaunchPlan
  {
    let provider = await agents.provider(id: plan.providerID)
    var plan = plan
    if let preparing = provider as? any AgentLaunchPreparing {
      plan = try await preparing.preparingLaunch(plan, session: session)
    }
    // Last: whatever was added to the plan is on it by now.
    if let files, let fitting = provider as? any AgentLaunchFitting {
      plan = try fitting.fittingLaunch(
        plan, filesIn: files.appendingPathComponent(session.rawValue.uuidString, isDirectory: true))
    }
    return plan
  }
}

/// The first messages still to be typed into their agents (#505), in the folder of their session's
/// launch files, for the user alone.
public struct FirstMessageStore: Sendable {
  private let directory: URL

  /// - Parameter directory: the launches' files, as given to `PrepareAgentLaunch`.
  public init(directory: URL) {
    self.directory = directory
  }

  private func file(of id: SessionID) -> URL {
    directory.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
      .appendingPathComponent("first-message.txt", isDirectory: false)
  }

  /// Opens the file of a message typed already, which its agent's prompt has not shown: in the same
  /// file, for the two to be written at once. No message typed holds it.
  private static let typedMark: UInt8 = 0

  private static func content(_ message: String, typed: Bool) -> Data {
    Data((typed ? [typedMark] : []) + Array(message.utf8))
  }

  /// Asked once, for the main thread: `saveAgain` when another program holds the file (#855).
  public func save(_ message: String, for id: SessionID, typed: Bool = false) throws {
    let file = file(of: id)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Self.content(message, typed: typed).write(to: file, options: .atomic)
  }

  /// Written with the waits Windows may need, away from the main thread.
  package func saveAgain(_ message: String, for id: SessionID, typed: Bool = false) async throws {
    let file = file(of: id)
    let content = Self.content(message, typed: typed)
    try await Task.detached { try FileReplacement.write(content, to: file) }.value
  }

  public func message(for id: SessionID) -> String? {
    (try? Data(contentsOf: file(of: id))).map {
      String(decoding: $0.first == Self.typedMark ? $0.dropFirst() : $0, as: UTF8.self)
    }
  }

  /// Whether the message kept was typed already: it is followed, not typed again.
  public func isTyped(for id: SessionID) -> Bool {
    (try? Data(contentsOf: file(of: id)))?.first == Self.typedMark
  }

  /// Asked once, for the main thread, as `save`. Nothing to remove is no error.
  public func remove(for id: SessionID) throws {
    try Self.remove(file(of: id))
  }

  /// Removed with the waits Windows may need, away from the main thread.
  package func removeAgain(for id: SessionID) async throws {
    let file = file(of: id)
    try await Task.detached {
      try FileReplacement.retryingWhileHeld { try Self.remove(file) }
    }.value
  }

  private static func remove(_ file: URL) throws {
    do {
      try FileManager.default.removeItem(at: file)
    } catch {
      if FileManager.default.fileExists(atPath: file.path) { throw error }
    }
  }
}

/// The files the launches left (#826), a folder for each session: what its agent was started with
/// and its first message still to be typed. Which are of no more use is the launcher's to say.
public struct AgentLaunchFiles: Sendable {
  private let directory: URL

  /// - Parameter directory: the launches' files, as given to `PrepareAgentLaunch`.
  public init(directory: URL) {
    self.directory = directory
  }

  /// The sessions that have some. Only the folders `PrepareAgentLaunch` names: anything else found
  /// there is not ours to delete.
  public func sessions() -> [SessionID] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.compactMap { name in
      UUID(uuidString: name).flatMap { $0.uuidString == name ? SessionID(rawValue: $0) : nil }
    }
  }

  /// Remembers the process that would not stop, for the next launches: nobody will hold its terminal
  /// any more, and it may still read these files.
  /// Not on the main thread: Windows may have it wait for the file (#855).
  public func hold(for id: SessionID, by processIdentifier: Int32) async {
    let started = SystemProcessLivenessProbe().startTime(of: processIdentifier)
    let text = "\(processIdentifier) \(started.map { "\($0.timeIntervalSince1970)" } ?? "")"
    // Fails, and is not needed, where the session has no files.
    try? FileReplacement.write(Data(text.utf8), to: holder(of: id))
  }

  /// Whether the process that would not stop is still there, or may be.
  public func isHeld(_ id: SessionID) -> Bool {
    guard let data = try? Data(contentsOf: holder(of: id)) else { return false }
    let words = String(decoding: data, as: UTF8.self).split(separator: " ")
    guard let process = words.first.flatMap({ Int32($0) }) else { return false }
    let started = words.dropFirst().first.flatMap { Double($0) }
      .map { Date(timeIntervalSince1970: $0) }
    switch SystemProcessLivenessProbe().identify(processGroup: process, startedAt: started) {
    case .matches, .unknown: return true
    case .differs, .gone: return false
    }
  }

  private func holder(of id: SessionID) -> URL {
    directory.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
      .appendingPathComponent("held-by.txt", isDirectory: false)
  }

  /// A file still open cannot be deleted on Windows: the next launch tries again.
  public func remove(for id: SessionID) {
    try? FileManager.default.removeItem(
      at: directory.appendingPathComponent(id.rawValue.uuidString, isDirectory: true))
  }
}
