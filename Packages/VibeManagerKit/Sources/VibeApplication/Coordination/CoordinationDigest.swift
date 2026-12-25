import Foundation
import VibeDomain

/// What a coordinator reads of its children (#352): their requests and conversations, as bounded
/// text. Pure. Everything here came from a child's agent — and through it from whatever it read —
/// so its control characters are named, never passed on.
public enum CoordinationDigest {
  /// The longest a request is told.
  static let requestLimit = 400
  /// The longest one entry of a conversation is told.
  static let entryLimit = 1_500
  public static let readLimit = 12_000
  public static let defaultEntryCount = 20
  /// The longest a child's last message is told with the event of its turn's end (#690). Long
  /// enough for a report: one cut short is read again, a call that costs far more than its end.
  public static let lastMessageLimit = 2_000
  public static let maximumEntryCount = 100

  /// What a child waits for, in a line.
  public static func summary(of request: AgentRequest) -> String {
    let text: String
    switch request.content {
    case .permission(let permission):
      let subject = permission.subject.map { ": \($0)" } ?? ""
      text = "permission to use \(permission.toolName)\(subject)"
    case .questions(let questions):
      let asked = questions.map(\.text).joined(separator: " / ")
      text =
        questions.count == 1 ? "a question: \(asked)" : "\(questions.count) questions: \(asked)"
    case .plan(let excerpt, _):
      text = "approval of its plan: \(excerpt)"
    case .elicitation:
      text = "a form of an MCP server, to fill in in its terminal"
    case .unreadable(let tool):
      text = "a permission\(tool.map { " for \($0)" } ?? "") that only its terminal shows"
    case .inTerminal:
      text = "an answer in its terminal"
    }
    return cut(DisplaySafeText.visible(oneLine(text)), to: requestLimit)
  }

  /// The last `count` entries of a conversation, one paragraph each, the whole cut at `limit`
  /// characters from its start: the most recent entries are the ones kept.
  public static func transcript(
    _ entries: [ConversationEntry], last count: Int = defaultEntryCount, limit: Int = readLimit
  ) -> String {
    let count = min(max(count, 1), maximumEntryCount)
    var paragraphs: [String] = []
    var total = 0
    for entry in entries.suffix(count).reversed() {
      guard let line = line(for: entry) else { continue }
      let text = cut(DisplaySafeText.visible(line), to: entryLimit)
      guard total + text.count + 2 <= limit else { break }
      total += text.count + 2
      paragraphs.append(text)
    }
    return paragraphs.reversed().joined(separator: "\n\n")
  }

  /// What the agent last said in its last turn, on one line (#690): told with the event of the
  /// turn's end, so that its coordinator need not read the child to know what it concluded. `nil`
  /// when the turn said nothing — a prompt met first, going back —, rather than an older turn's
  /// words passed for this one's.
  ///
  /// A child often goes on at once: the message kept for it is typed as soon as it rests, before
  /// its coordinator is told. What it was asked after `endedAt` is then left out, so that the turn
  /// read is the one that ended, not the one under way. Words older than `since` — when this run
  /// of the application started the child's agent — are those of no turn it saw end.
  public static func lastAgentMessage(
    _ entries: [ConversationEntry], endedAt: Date? = nil, since: Date? = nil,
    limit: Int = lastMessageLimit
  ) -> String? {
    var turn = entries[...]
    if let endedAt, let next = promptOfTheNextTurn(in: entries, endedAt: endedAt) {
      turn = entries[..<next]
    }
    for entry in turn.reversed() {
      switch entry.content {
      case .agentText(let text):
        let line = oneLine(text).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { continue }
        if let since, let date = entry.date, date < since { return nil }
        return cut(DisplaySafeText.visible(line), to: limit)
      case .userPrompt:
        return nil
      default:
        continue
      }
    }
    return nil
  }

  /// How long before a turn's end, as the application dates it, a prompt may be dated and still
  /// open the next turn: the CLI submits a prompt kept during a turn within milliseconds of its
  /// end, before the application has heard of it.
  static let promptTolerance: TimeInterval = 5

  /// The prompt that opened the turn after the one that ended at `endedAt`: the first dated
  /// around that end or after it that the agent had not answered by then. A prompt answered
  /// before the end, however short the turn, is the ended turn's own.
  private static func promptOfTheNextTurn(in entries: [ConversationEntry], endedAt: Date) -> Int? {
    entries.indices.first { index in
      guard case .userPrompt = entries[index].content, let date = entries[index].date,
        date > endedAt.addingTimeInterval(-promptTolerance)
      else { return false }
      let answer = entries[(index + 1)...].prefix {
        if case .userPrompt = $0.content { return false }
        return true
      }
      return !answer.contains { ($0.date ?? .distantFuture) <= endedAt }
    }
  }

  static func line(for entry: ConversationEntry) -> String? {
    switch entry.content {
    case .userPrompt(let text, _):
      return "User: \(text)"
    case .agentText(let text):
      return "Agent: \(text)"
    case .reasoning:
      return nil
    case .tool(let call):
      let parameter = call.parameters.first.map { " \(oneLine($0.value))" } ?? ""
      let title = call.summary.map(oneLine) ?? "\(call.kind.family)\(parameter)"
      return "Tool (\(state(of: call.state))): \(title)"
    case .notice(let notice):
      switch notice {
      case .interrupted: return "The user stopped the turn."
      case .compacted: return "The agent compacted its context."
      case .command(let command): return "Command: \(command)"
      case .shell(let run): return "Shell: \(run.command)"
      case .error(let text): return "Error: \(text)"
      case .information(let text): return "Information: \(text)"
      case .chapter(let provider, _): return "— A new conversation with \(provider) starts here."
      case .accountLimit(let previous, let provider, _, _):
        return "— \(previous) reached its account limit: the session goes on with \(provider)."
      case .olderFormat: return nil
      }
    }
  }

  private static func state(of state: ToolCallState) -> String {
    switch state {
    case .running: return "running"
    case .awaitingPermission: return "waiting for the user's permission"
    case .succeeded: return "done"
    case .failed: return "failed"
    case .refused: return "refused"
    default: return "stopped"
    }
  }

  static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ")
  }

  public static func cut(_ text: String, to limit: Int) -> String {
    text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
  }
}
