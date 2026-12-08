import Foundation
import VibeDomain

/// A conversation started in an agent's own CLI, outside Polyvibe, that a session can take up
/// (#693).
///
/// Only read: the conversation stays the CLI's. A session made from it resumes it on a copy, and
/// the user finds it unchanged if they go back to that CLI.
public struct ImportableConversation: Identifiable, Hashable, Sendable {
  /// The agent a session made from it runs: the agent's own, or an extra account (#478).
  public var providerID: String
  /// The CLI that wrote it, when `providerID` is an extra account rather than the CLI itself.
  public var harnessID: String?
  /// The CLI's own identifier for it.
  public var identifier: String
  /// The folder it was started in.
  public var folderPath: String
  /// Its title, as the CLI named it, or its first message.
  public var title: String
  /// The last message exchanged, on one line.
  public var lastMessage: ImportableConversationMessage?
  /// When it was last written to.
  public var lastActivity: Date
  /// Whether a process of its CLI still seems to work on it, in a terminal: resumed here as well,
  /// the conversation would go on in two places.
  public var isOpenElsewhere: Bool

  public init(
    providerID: String, harnessID: String? = nil, identifier: String, folderPath: String,
    title: String, lastMessage: ImportableConversationMessage? = nil, lastActivity: Date,
    isOpenElsewhere: Bool = false
  ) {
    self.providerID = providerID
    self.harnessID = harnessID
    self.identifier = identifier
    self.folderPath = folderPath
    self.title = title
    self.lastMessage = lastMessage
    self.lastActivity = lastActivity
    self.isOpenElsewhere = isOpenElsewhere
  }

  public var id: String { "\(providerID)/\(identifier)" }

  /// The CLI that wrote it, whichever account it belongs to.
  public var transcriptProviderID: String { harnessID ?? providerID }
}

public struct ImportableConversationMessage: Hashable, Sendable {
  public enum Author: Hashable, Sendable {
    case user
    case agent
  }

  public var author: Author
  public var text: String

  public init(author: Author, text: String) {
    self.author = author
    self.text = text
  }
}

/// Finds the conversations worth offering (#693).
public protocol ConversationImportScanning: Sendable {
  /// The conversations written to since `since`, newest first, but those `excluding` names: the
  /// identifiers sessions already hold.
  func conversations(since: Date, excluding: Set<String>) async -> [ImportableConversation]
}

extension WorkSession {
  /// Every conversation identifier the session holds or came from, which an import leaves out.
  public var conversationIdentifiers: Set<String> {
    var result = Set<String>()
    for agent in agentHistory.flatMap({ [$0.previous, $0.next] }) + [agent].compactMap({ $0 }) {
      if let identifier = agent.resumeIdentifier { result.insert(identifier) }
      if let identifier = agent.copiedFromIdentifier { result.insert(identifier) }
      result.formUnion(agent.formerResumeIdentifiers)
    }
    return result
  }
}

/// Makes a session of each conversation chosen (#693).
///
/// Each one waits for the user (Waiting), its agent stopped: the first message sent starts the
/// agent on a copy of the conversation, which the tool it came from keeps as it was.
public struct ImportConversations: Sendable {
  private let repository: any SessionRepository
  private let now: @Sendable () -> Date
  private let worktreeRepository: @Sendable (String) -> String?

  public init(
    repository: any SessionRepository,
    now: @escaping @Sendable () -> Date = { Date() },
    worktreeRepository: @escaping @Sendable (String) -> String? = WorktreeRepository.onDisk(of:)
  ) {
    self.repository = repository
    self.now = now
    self.worktreeRepository = worktreeRepository
  }

  /// The sessions made, in the order given. One that cannot be stored stops the others.
  @discardableResult
  public func callAsFunction(_ conversations: [ImportableConversation]) async throws
    -> [WorkSession]
  {
    var made: [WorkSession] = []
    // Oldest first: a session enters at the top, so the most recent ends up first.
    for conversation in conversations.sorted(by: { $0.lastActivity < $1.lastActivity }) {
      let session = session(for: conversation)
      try await repository.save(session)
      made.append(session)
    }
    return made
  }

  func session(for conversation: ImportableConversation) -> WorkSession {
    let date = now()
    var repository = RepositoryContext(path: conversation.folderPath)
    repository.mainRepositoryPath = worktreeRepository(conversation.folderPath)
    let name = conversation.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return WorkSession(
      name: name.isEmpty ? URL(fileURLWithPath: conversation.folderPath).lastPathComponent : name,
      agent: SessionAgentConfiguration(
        providerID: conversation.providerID,
        resumeIdentifier: conversation.identifier,
        harnessID: conversation.harnessID,
        copiedFromIdentifier: conversation.identifier),
      status: .closed,
      createdAt: date,
      updatedAt: date,
      closedAt: date,
      // It has run, in another tool: what it is owed is its conversation, not a first prompt.
      startedAt: date,
      repositories: [repository],
      taskStatus: .waiting,
      infersStartedAt: false
    )
  }
}
