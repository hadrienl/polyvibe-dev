import Foundation
import VibeApplication

/// `claude -p` on a fork of the session's conversation (#677): the fork reads the transcript as it
/// is and, kept nowhere, writes none. No shell; the project can be read, the aside's folder alone
/// written — whatever the user's settings allow, which are not loaded —, and what would ask is
/// refused, there being nobody to answer.
struct ClaudeCodeAsideCommand: AsideCommand {
  func arguments(for request: AsideRequest) -> [String] {
    var arguments = [
      "-p", "--resume", request.conversationID, "--fork-session", "--no-session-persistence",
      "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#,
      "--permission-mode", "dontAsk",
      "--tools", "Read,Grep,Glob,Write,Edit,WebSearch", "--strict-mcp-config",
      "--output-format", "stream-json", "--include-partial-messages", "--verbose",
    ]
    let folder = request.artifactsDirectory.path
    // The folder it runs in — the project — is read without a rule.
    for rule in [
      "WebSearch", ClaudeCodeArgumentBuilder.readRule(for: folder),
      ClaudeCodeArgumentBuilder.rule("Edit", for: folder),
    ] {
      arguments += ["--allowedTools", rule]
    }
    if !request.toolServers.isEmpty {
      arguments += ClaudeCodeToolOptions.options(for: request.toolServers)
    }
    if let model = request.modelID { arguments += ["--model", model] }
    if let effort = request.effort.flatMap(AgentEffortLevel.argument) {
      arguments += ["--effort", effort]
    }
    return arguments
  }

  /// The session's: Claude Code files its conversations by folder.
  func workingDirectoryPath(for request: AsideRequest) -> String { request.workingDirectoryPath }

  var additionalEnvironment: [String: String] { StructuredAnswerCommand.claudeEnvironment }

  func makeReader() -> any AsideOutputReading { ClaudeCodeAsideReader() }
}

/// The answer as it is streamed: the text of every message, those before a tool call included.
struct ClaudeCodeAsideReader: AsideOutputReading {
  private var said: [String] = []
  private var current = ""

  private var answer: String {
    (said + [current]).filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  /// A sub-agent's words are not the answer.
  private static func isSubagents(_ record: [String: Any]) -> Bool {
    record["parent_tool_use_id"] is String
  }

  mutating func read(_ line: Data) -> AsideOutput? {
    guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
      return nil
    }
    switch record["type"] as? String {
    case "stream_event":
      guard !Self.isSubagents(record), let event = record["event"] as? [String: Any],
        event["type"] as? String == "content_block_delta",
        let delta = event["delta"] as? [String: Any],
        delta["type"] as? String == "text_delta", let text = delta["text"] as? String
      else { return nil }
      current += text
      return .answer(answer)
    case "assistant":
      guard !Self.isSubagents(record), let message = record["message"] as? [String: Any],
        let content = message["content"] as? [[String: Any]]
      else { return nil }
      let text = content.compactMap {
        $0["type"] as? String == "text" ? $0["text"] as? String : nil
      }
      .joined()
      guard !text.isEmpty else { return nil }
      said.append(text)
      current = ""
      return .answer(answer)
    case "result":
      // A background task the session left unfinished is told first, in a turn of its own that
      // says nothing: the answer follows it.
      if (record["origin"] as? [String: Any])?["kind"] as? String == "task-notification" {
        return nil
      }
      let result = record["result"] as? String
      if record["is_error"] as? Bool == true || record["subtype"] as? String != "success" {
        let errors = (record["errors"] as? [String])?.joined(separator: "\n")
        return .failed([result, errors].compactMap(\.self).first { !$0.isEmpty })
      }
      return .finished
    default:
      return nil
    }
  }
}

extension ClaudeCodeAgentProvider: AsideProviding {
  public func asideAnswerer() -> any AsideAnswering {
    CommandLineAsideAnswerer(provider: self, command: ClaudeCodeAsideCommand())
  }

  /// The CLI's own name for its smallest model, which no price list has to know. It reads as much
  /// as the larger ones: a fork of a long conversation fits.
  public func leastExpensiveAsideModelID(
    prices _: ModelPriceList?, sessionModelID _: String?
  ) async -> String? { "haiku" }
}
