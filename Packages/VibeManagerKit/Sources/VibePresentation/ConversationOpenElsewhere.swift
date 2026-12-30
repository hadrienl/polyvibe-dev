import Foundation

/// A resumed conversation its agent refused because another program holds it open (#943).
///
/// Codex lets one process at a time write a conversation, and keeps a lock on it for as long as that
/// process runs: the ChatGPT application, whose own Codex outlives its window, or a `codex` in
/// another terminal. The conversation is whole, and resumes once that program is gone.
enum ConversationOpenElsewhere {
  /// The end of what the agent printed that is read: its error comes last.
  static let lineCount = 12

  /// Whether `lines`, the last the agent printed, say so: "thread … already has an active writer".
  ///
  /// Compared without white space or case: the terminal breaks the sentence where its width falls,
  /// and what precedes these words has changed from one version of Codex to another.
  static func isSaid(in lines: [String]) -> Bool {
    let text = lines.joined().filter { !$0.isWhitespace }.lowercased()
    return text.contains("alreadyhasanactivewriter")
  }

  static func message(sessionName name: String) -> String {
    String(
      localized: "The conversation of “\(name)” is open in another program.", bundle: .module,
      comment: "A session's name. Its agent refused to resume the conversation.")
  }

  static var suggestion: String {
    String(
      localized:
        "Quit that program completely, for example the ChatGPT app, which can stay in the notification area. Then restart the session: its conversation is intact.",
      bundle: .module,
      comment: "Under: The conversation of “%@” is open in another program.")
  }
}
