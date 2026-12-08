import Foundation
import VibeApplication

/// Finds the Claude Code and Codex conversations started outside Polyvibe that a session can take
/// up (#693). agy is left out: it cannot resume a conversation on a copy, and resuming one in
/// place would change it in the tool it was started in.
///
/// Read only, and never a whole transcript: the start of each file says where and how it was
/// started, its end what was said last. Nothing in the agents' folders is written, moved or
/// removed.
public struct ConversationImportScanner: ConversationImportScanning {
  /// Where the conversations are, and which agent a session made from each runs.
  public struct Source: Sendable, Equatable {
    public enum Format: Sendable, Equatable {
      /// `projects/<folder>/<id>.jsonl`.
      case claudeCode
      /// `sessions/YYYY/MM/DD/rollout-…-<id>.jsonl`, with `session_index.jsonl` beside `sessions`.
      case codex
    }

    public var format: Format
    public var folder: URL
    public var providerID: String
    /// The CLI, for an extra account (#478).
    public var harnessID: String?

    public init(format: Format, folder: URL, providerID: String, harnessID: String? = nil) {
      self.format = format
      self.folder = folder
      self.providerID = providerID
      self.harnessID = harnessID
    }
  }

  static let headByteCount = 128 * 1024
  static let tailByteCount = 256 * 1024
  static let titleLength = 80
  static let messageLength = 160

  private let sources: @Sendable () -> [Source]
  private let processes: any RunningAgentListing

  public init(
    sources: @escaping @Sendable () -> [Source],
    processes: any RunningAgentListing = DarwinRunningAgents()
  ) {
    self.sources = sources
    self.processes = processes
  }

  /// The agents' own folders, then their extra accounts'.
  public init(
    locator: AgentTranscriptLocator, processes: any RunningAgentListing = DarwinRunningAgents()
  ) {
    self.init(
      sources: {
        let claude = ClaudeCodeAgentProvider.id.rawValue
        let codex = CodexAgentProvider.id.rawValue
        var result = [
          Source(format: .claudeCode, folder: locator.claudeProjects, providerID: claude),
          Source(format: .codex, folder: locator.codexSessions, providerID: codex),
        ]
        for (provider, folder) in (locator.homes?.claudeProjects ?? [:]).sorted(by: {
          $0.key < $1.key
        }) {
          result.append(
            Source(format: .claudeCode, folder: folder, providerID: provider, harnessID: claude))
        }
        for (provider, folder) in (locator.homes?.codexSessions ?? [:]).sorted(by: {
          $0.key < $1.key
        }) {
          result.append(
            Source(format: .codex, folder: folder, providerID: provider, harnessID: codex))
        }
        return result
      },
      processes: processes)
  }

  public func conversations(since: Date, excluding: Set<String>) async -> [ImportableConversation] {
    var found: [String: ImportableConversation] = [:]
    for source in sources() {
      let candidates: [ImportableConversation]
      switch source.format {
      case .claudeCode: candidates = Self.claudeConversations(in: source, since: since)
      case .codex: candidates = Self.codexConversations(in: source, since: since)
      }
      for conversation in candidates where !excluding.contains(conversation.identifier) {
        // A folder copied to start an account holds the agent's conversations too (#478): the
        // same conversation is offered once, from the folder written to last, the agent's own
        // on a tie.
        if let known = found[conversation.identifier],
          known.lastActivity >= conversation.lastActivity
        {
          continue
        }
        found[conversation.identifier] = conversation
      }
    }
    var result = Array(found.values)
    Self.markOpenElsewhere(&result, running: processes.runningAgents())
    return result.sorted { $0.lastActivity > $1.lastActivity }
  }

  // MARK: - Processes

  /// A conversation named on a running CLI's command line is open there. A CLI started without
  /// one works on the conversation of its kind written to last in its folder; one that names a
  /// conversation not listed has none of those.
  static func markOpenElsewhere(
    _ conversations: inout [ImportableConversation], running: [RunningAgent]
  ) {
    for agent in running {
      let candidates = conversations.indices.filter {
        conversations[$0].transcriptProviderID == agent.providerID
      }
      if let named = candidates.first(where: {
        names(conversations[$0].identifier, in: agent.arguments)
      }) {
        conversations[named].isOpenElsewhere = true
        continue
      }
      guard !namesAConversation(agent.arguments),
        let folder = agent.workingDirectory.map(Self.standardized) else { continue }
      let inFolder = candidates.filter {
        Self.standardized(conversations[$0].folderPath) == folder
      }
      if let latest = inFolder.max(by: {
        conversations[$0].lastActivity < conversations[$1].lastActivity
      }) {
        conversations[latest].isOpenElsewhere = true
      }
    }
  }

  /// Whether a command line names this conversation, as an argument or a flag's `=` value.
  static func names(_ identifier: String, in arguments: [String]) -> Bool {
    arguments.contains { $0 == identifier || $0.hasSuffix("=" + identifier) }
  }

  /// Whether a command line names a conversation of its own: `claude --resume <id>`,
  /// `claude --session-id <id>`, `codex resume <id>`, `codex fork <id>`.
  static func namesAConversation(_ arguments: [String]) -> Bool {
    let flags: Set<String> = ["--resume", "-r", "--session-id"]
    let subcommands: Set<String> = ["resume", "fork"]
    for (index, argument) in arguments.enumerated() {
      if flags.contains(where: { argument.hasPrefix($0 + "=") }) { return true }
      guard flags.contains(argument) || subcommands.contains(argument),
        index + 1 < arguments.count
      else { continue }
      let next = arguments[index + 1]
      // `codex resume --last` picks one by itself, as `claude --resume` alone opens a picker.
      if !next.hasPrefix("-") { return true }
    }
    return false
  }

  static func standardized(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
  }

  // MARK: - Claude Code

  static func claudeConversations(in source: Source, since: Date) -> [ImportableConversation] {
    let manager = FileManager.default
    guard
      let projects = try? manager.contentsOfDirectory(
        at: source.folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return [] }
    var result: [ImportableConversation] = []
    for project in projects {
      // Only the conversations themselves: a sub-agent's transcript is under `<id>/subagents/`.
      guard
        let files = try? manager.contentsOfDirectory(
          at: project,
          includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
          options: [.skipsHiddenFiles])
      else { continue }
      for file in files where file.pathExtension == "jsonl" {
        guard let modified = modificationDate(of: file), modified >= since,
          UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
          let conversation = claudeConversation(at: file, modified: modified, source: source)
        else { continue }
        result.append(conversation)
      }
    }
    return result
  }

  static func claudeConversation(at file: URL, modified: Date, source: Source)
    -> ImportableConversation?
  {
    guard let (head, tail) = TranscriptSample.read(file, head: headByteCount, tail: tailByteCount)
    else { return nil }
    let identifier = file.deletingPathExtension().lastPathComponent.lowercased()
    var folder: String?
    var firstPrompt: String?
    var title: String?
    var customTitle: String?
    var last: ImportableConversationMessage?
    var lastDate: Date?
    var hasPrompt = false
    var startedHeadless: Bool?

    func read(_ object: [String: Any]) {
      switch object["type"] as? String {
      case "ai-title":
        if let text = object["aiTitle"] as? String, !text.isEmpty { title = text }
      case "custom-title":
        if let text = object["customTitle"] as? String, !text.isEmpty { customTitle = text }
      case "summary":
        if title == nil, let text = object["summary"] as? String, !text.isEmpty { title = text }
      case "user", "assistant":
        // A conversation started headless (`claude -p`) is none to take up; one started in the
        // terminal still is, even if a script went on with it since.
        if startedHeadless == nil, let entry = object["entrypoint"] as? String {
          startedHeadless = entry.hasPrefix("sdk")
        }
        if object["isSidechain"] as? Bool == true || object["isMeta"] as? Bool == true
          || object["isCompactSummary"] as? Bool == true
        {
          break
        }
        if folder == nil, let cwd = object["cwd"] as? String, !cwd.isEmpty { folder = cwd }
        if let date = (object["timestamp"] as? String).flatMap(TranscriptDates.parse) {
          lastDate = date
        }
        let message = object["message"] as? [String: Any]
        let isUser = object["type"] as? String == "user"
        let text = claudeText(message?["content"], isUser: isUser)
        guard let text else { break }
        if isUser {
          hasPrompt = true
          if firstPrompt == nil { firstPrompt = text }
        }
        last = ImportableConversationMessage(author: isUser ? .user : .agent, text: text)
      default:
        break
      }
    }

    head.forEach(read)
    tail.forEach(read)
    guard startedHeadless != true, hasPrompt, let folder, FileManager.default.fileExists(atPath: folder) else { return nil }
    return ImportableConversation(
      providerID: source.providerID, harnessID: source.harnessID, identifier: identifier,
      folderPath: folder,
      title: oneLine(customTitle ?? title ?? firstPrompt ?? "", limit: titleLength),
      lastMessage: last.map {
        .init(author: $0.author, text: oneLine($0.text, limit: messageLength))
      },
      lastActivity: max(lastDate ?? modified, modified))
  }

  /// What a message says, if it is one a person would read: not a tool's result, not the CLI's
  /// own plumbing.
  static func claudeText(_ content: Any?, isUser: Bool) -> String? {
    let texts: [String]
    if let text = content as? String {
      texts = [text]
    } else if let blocks = content as? [[String: Any]] {
      texts = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
    } else {
      return nil
    }
    let text = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if isUser {
      if ClaudeCodeConversationDecoder.isPlumbing(text) || text.hasPrefix("<command-name>")
        || text.hasPrefix("<command-message>") || text.hasPrefix("Caveat:")
      {
        return nil
      }
      if ClaudeCodeConversationDecoder.isImagePlaceholder(text) { return nil }
    }
    return text
  }

  // MARK: - Codex

  static func codexConversations(in source: Source, since: Date) -> [ImportableConversation] {
    let manager = FileManager.default
    guard
      let enumerator = manager.enumerator(
        at: source.folder, includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles])
    else { return [] }
    let titles = codexTitles(
      index: source.folder.deletingLastPathComponent()
        .appendingPathComponent("session_index.jsonl"))
    var result: [ImportableConversation] = []
    for case let file as URL in enumerator
    where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("rollout-") {
      guard let modified = modificationDate(of: file), modified >= since,
        let conversation = codexConversation(
          at: file, modified: modified, source: source, titles: titles)
      else { continue }
      result.append(conversation)
    }
    return result
  }

  static func codexConversation(
    at file: URL, modified: Date, source: Source, titles: [String: String]
  ) -> ImportableConversation? {
    guard let (head, tail) = TranscriptSample.read(file, head: headByteCount, tail: tailByteCount),
      let meta = head.first, meta["type"] as? String == "session_meta",
      let payload = meta["payload"] as? [String: Any],
      let identifier = payload["id"] as? String, !identifier.isEmpty,
      let folder = payload["cwd"] as? String, FileManager.default.fileExists(atPath: folder)
    else { return nil }
    // `codex exec`, a sub-agent, a review: none is a conversation the user had.
    if let originator = payload["originator"] as? String, originator.contains("exec") { return nil }
    if let origin = payload["source"],
      !(origin is String) || !["cli", "vscode"].contains(origin as? String ?? "")
    {
      return nil
    }
    var firstPrompt: String?
    var last: ImportableConversationMessage?
    var lastDate: Date?
    func read(_ object: [String: Any]) {
      guard object["type"] as? String == "response_item",
        let item = object["payload"] as? [String: Any], item["type"] as? String == "message"
      else { return }
      let role = item["role"] as? String
      guard role == "user" || role == "assistant" else { return }
      let texts = CodexConversationDecoder.texts(item["content"])
        .filter { role != "user" || !CodexConversationDecoder.isContext($0) }
      let text = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return }
      if let date = (object["timestamp"] as? String).flatMap(TranscriptDates.parse) {
        lastDate = date
      }
      if role == "user", firstPrompt == nil { firstPrompt = text }
      last = ImportableConversationMessage(author: role == "user" ? .user : .agent, text: text)
    }
    head.forEach(read)
    tail.forEach(read)
    guard let firstPrompt else { return nil }
    return ImportableConversation(
      providerID: source.providerID, harnessID: source.harnessID, identifier: identifier,
      folderPath: folder,
      title: oneLine(titles[identifier] ?? firstPrompt, limit: titleLength),
      lastMessage: last.map {
        .init(author: $0.author, text: oneLine($0.text, limit: messageLength))
      },
      lastActivity: max(lastDate ?? modified, modified))
  }

  /// The names Codex gave its conversations, the last one written for each.
  static func codexTitles(index: URL) -> [String: String] {
    guard let data = try? Data(contentsOf: index) else { return [:] }
    var result: [String: String] = [:]
    for line in data.split(separator: UInt8(ascii: "\n")) {
      guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
        let identifier = object["id"] as? String,
        let name = object["thread_name"] as? String, !name.isEmpty
      else { continue }
      result[identifier] = name
    }
    return result
  }

  // MARK: - Helpers

  static func modificationDate(of file: URL) -> Date? {
    try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }

  /// One line, at most `limit` characters, cut on a word with an ellipsis.
  static func oneLine(_ text: String, limit: Int) -> String {
    let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard collapsed.count > limit else { return collapsed }
    let cut = collapsed.prefix(limit)
    let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
    return word.trimmingCharacters(in: .whitespaces) + "…"
  }
}

/// The first and last lines of a transcript, decoded, without reading what is between.
enum TranscriptSample {
  /// How far the first line is followed before the file is given up.
  static let maxFirstLine = 8 * 1024 * 1024

  static func read(_ file: URL, head: Int, tail: Int) -> ([[String: Any]], [[String: Any]])? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    try? handle.seek(toOffset: 0)
    if size <= UInt64(head + tail) {
      guard let data = try? handle.readToEnd() else { return nil }
      return (lines(data, dropsFirst: false, dropsLast: false), [])
    }
    guard var start = try? handle.read(upToCount: head) else { return nil }
    // The first line is read whole, however long: it may be what says what the file is (a Codex
    // rollout's `session_meta`, which can carry long instructions).
    while !start.contains(UInt8(ascii: "\n")), start.count < maxFirstLine,
      let more = try? handle.read(upToCount: head), !more.isEmpty
    {
      start.append(more)
    }
    try? handle.seek(toOffset: size - UInt64(tail))
    guard let end = try? handle.readToEnd() else { return nil }
    // A line cut by either edge is left out: it would not decode.
    return (
      lines(start, dropsFirst: false, dropsLast: true),
      lines(end, dropsFirst: true, dropsLast: false)
    )
  }

  static func lines(_ data: Data, dropsFirst: Bool, dropsLast: Bool) -> [[String: Any]] {
    var parts = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    if dropsFirst, !parts.isEmpty { parts.removeFirst() }
    if dropsLast, !parts.isEmpty { parts.removeLast() }
    return parts.compactMap {
      $0.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: Data($0))) as? [String: Any]
    }
  }
}
