import Foundation

/// What an aside's agent is asked (#677). It is written in the prompt rather than in the system
/// prompt, which a fork takes from the conversation it comes from.
public enum AsidePrompt {
  /// A question already asked in this aside, and what was answered.
  public struct Exchange: Hashable, Sendable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
      self.question = question
      self.answer = answer
    }
  }

  /// - Parameter requests: what the session's agent waits on the user for, the one the aside was
  ///   opened from first. The fork does not hold it: a CLI leaves out a question not answered yet.
  /// - Parameter earlier: this aside's exchanges, which the next fork has not seen.
  public static func text(
    question: String, quote: ReplyQuote?, pending requests: [AgentRequestContent],
    earlier: [Exchange], workingDirectoryPath: String, artifactsDirectory: URL, hasWebView: Bool
  ) -> String {
    var parts = [
      """
      This is an aside: the user steps out of the work above to ask you something, in a \
      conversation of its own that nothing of goes back to it. Use everything above as context. \
      Do not go on with the work, do not answer on the user's behalf what the agent asked them, \
      and change nothing in the project: you can read it, not write it. Help the user understand \
      and decide, in their language, briefly.

      The project is in \(ConversationHandover.quoted(workingDirectoryPath)). The only folder you \
      can write in is \(ConversationHandover.quoted(artifactsDirectory.path)).
      """
    ]
    if hasWebView {
      parts.append(
        """
        When showing helps more than telling, write an HTML file in that folder and open it with \
        the vibe-browser tool tab_open: the user sees it beside the session.
        """)
    }
    let asked = requests.compactMap { describe($0) }
    if let first = asked.first {
      parts.append("The user is being asked this, and has not answered yet:\n\n" + first)
    }
    if asked.count > 1 {
      parts.append("Also waiting for them:\n\n" + asked.dropFirst().joined(separator: "\n\n"))
    }
    if !earlier.isEmpty {
      parts.append(
        "What was already said in this aside:\n\n"
          + earlier.map { "User: \($0.question)\n\nYou: \($0.answer)" }.joined(separator: "\n\n"))
    }
    let text = quote.map { ReplyQuote.compose($0, message: question) } ?? question
    parts.append("The user's question:\n\n" + text)
    return parts.joined(separator: "\n\n---\n\n")
  }

  /// A pending request as the agent of the aside reads it.
  static func describe(_ content: AgentRequestContent) -> String? {
    switch content {
    case .questions(let questions):
      return questions.enumerated().map { index, question in
        var lines = ["Question \(index + 1): \(question.text)"]
        for option in question.options {
          lines.append("- \(option.label)" + (option.description.map { ": \($0)" } ?? ""))
          if let preview = option.preview { lines.append(preview) }
        }
        return lines.joined(separator: "\n")
      }.joined(separator: "\n\n")
    case .permission(let permission):
      return [
        "Permission to use \(permission.toolName)", permission.subject, permission.purpose,
      ].compactMap(\.self).joined(separator: "\n")
    case .plan(let excerpt, _):
      return "A plan to approve:\n" + excerpt
    case .elicitation(let elicitation):
      return elicitation.message
    case .inTerminal(let prompt):
      return prompt.message
    case .unreadable:
      return nil
    }
  }
}
