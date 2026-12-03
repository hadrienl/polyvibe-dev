import Foundation
import VibeDomain

/// Asks an aside's questions (#677), from the session as it is now.
@MainActor
public struct AskAside {
  public struct Question: Sendable {
    public let text: String
    public let quote: ReplyQuote?
    /// This aside's exchanges so far.
    public let earlier: [AsidePrompt.Exchange]

    public init(text: String, quote: ReplyQuote?, earlier: [AsidePrompt.Exchange]) {
      self.text = text
      self.quote = quote
      self.earlier = earlier
    }
  }

  private let agents: any AgentProviderResolving
  private let toolServers: () -> [AgentToolServer]
  /// A folder per session, for what its asides write: kept while the session is, since the web
  /// view still shows it once the aside is erased.
  private let directory: URL

  public init(
    agents: any AgentProviderResolving, directory: URL,
    toolServers: @escaping @MainActor () -> [AgentToolServer] = { [] }
  ) {
    self.agents = agents
    self.directory = directory
    self.toolServers = toolServers
  }

  /// The agents whose sessions offer an aside.
  public func offeringProviderIDs() async -> Set<String> {
    var identifiers: Set<String> = []
    for descriptor in await agents.descriptors()
    where await agents.provider(id: descriptor.id) is any AsideProviding {
      identifiers.insert(descriptor.id.rawValue)
    }
    return identifiers
  }

  /// - Parameter pending: what the session's agent waits on the user for.
  public func callAsFunction(
    _ question: Question, about session: WorkSession, pending: [AgentRequestContent]
  ) async throws -> AsyncThrowingStream<AsideEvent, any Error> {
    guard let agent = session.agent, let conversationID = agent.resumeIdentifier,
      !conversationID.isEmpty,
      let workingDirectoryPath = RestartSession.workingDirectoryPath(of: session),
      let provider = await agents.provider(id: AgentProviderID(agent.providerID))
        as? any AsideProviding
    else { throw AsideError.couldNotStart }
    let artifacts = folder(of: session.id)
    do {
      try FileManager.default.createDirectory(
        at: artifacts, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw AsideError.couldNotStart
    }
    let servers = toolServers()
    return provider.asideAnswerer().answer(
      AsideRequest(
        conversationID: conversationID, workingDirectoryPath: workingDirectoryPath,
        modelID: agent.modelID, effort: agent.effort,
        prompt: AsidePrompt.text(
          question: question.text, quote: question.quote, pending: pending,
          earlier: question.earlier, workingDirectoryPath: workingDirectoryPath,
          artifactsDirectory: artifacts, hasWebView: !servers.isEmpty),
        artifactsDirectory: artifacts, toolServers: servers))
  }

  /// What the session's asides wrote goes with its web view.
  public func removeFiles(of id: SessionID) {
    try? FileManager.default.removeItem(at: folder(of: id))
  }

  private func folder(of id: SessionID) -> URL {
    directory.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
  }
}
