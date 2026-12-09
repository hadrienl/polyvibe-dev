import Foundation

/// The made-up content of the proof window: as many sessions and messages as the ticket asks,
/// with lengths that vary the way a conversation's do. Not translated: nobody reads it.
enum ProofContent {
  /// The ticket's counts; `POLYVIBE_PROOF_SESSIONS` and `POLYVIBE_PROOF_MESSAGES` change them, to
  /// see how the costs grow.
  static let sessionCount = count("POLYVIBE_PROOF_SESSIONS", default: 500)
  static let messageCount = count("POLYVIBE_PROOF_MESSAGES", default: 1_000)

  /// How the conversation is shown, for the measures.
  static let pagingDescription = "every message laid out"

  private static func count(_ variable: String, default value: Int) -> Int {
    ProcessInfo.processInfo.environment[variable].flatMap(Int.init) ?? value
  }

  struct Session: Identifiable, Sendable {
    let id: Int
    let title: String
    let project: String
    let state: String
  }

  struct Message: Identifiable, Sendable {
    let id: Int
    let fromUser: Bool
    let author: String
    let text: String
  }

  static let sessions: [Session] = (0..<sessionCount).map { index in
    Session(
      id: index,
      title: "\(topics[index % topics.count]) #\(index + 1)",
      project: projects[index % projects.count],
      state: states[index % states.count]
    )
  }

  static let messages: [Message] = (0..<messageCount).map { index in
    let fromUser = index % 3 == 0
    let sentences = 1 + (index * 7) % 5
    let text = (0..<sentences).map { sentence in
      lines[(index + sentence) % lines.count]
    }.joined(separator: " ")
    return Message(
      id: index,
      fromUser: fromUser,
      author: fromUser ? "You" : "Agent",
      text: "\(index + 1). \(text)"
    )
  }

  private static let topics = [
    "Fix the login redirect", "Port the gateway", "Review the release notes",
    "Speed up the sidebar", "Add dark mode to settings", "Write the migration",
    "Investigate the flaky test", "Rename the workspace model",
  ]
  private static let projects = ["polyvibe", "website", "companion", "tools", "docs"]
  private static let states = ["Working", "Waiting for you", "Done", "Idle"]
  private static let lines = [
    "I read the failing test and the fixture it loads.",
    "The window opens before the sessions are loaded, which is why the list flickers.",
    "Here is the change: the reader now keeps its offset when the file is replaced.",
    "Could you run the suite again on your side?",
    "Three files changed, 42 lines added and 17 removed.",
    "The build passes on the three platforms.",
    "I am not sure the old behaviour was intended; the ticket does not say.",
    "Done. The diff is ready for review.",
  ]
}

/// The window's size, in points: the Mac's main window opens at 1,180 × 760.
enum ProofLayout {
  static let windowWidth = 1_180
  static let windowHeight = 760
  static let sidebarWidth = 280
}

/// What the proof was built from, for its measures.
enum ProofBuild {
  /// SwiftCrossUI's commit, as `Package.swift` pins it.
  static let swiftCrossUICommit = "d624dcce32f7d9670d59cf87eb821fdc60c63a42"
}
