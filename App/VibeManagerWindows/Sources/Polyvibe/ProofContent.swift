import Foundation

/// The made-up content of the proof window: as many sessions and messages as the ticket asks,
/// with lengths that vary the way a conversation's do. Not translated: nobody reads it.
enum ProofContent {
  /// The ticket's counts; `POLYVIBE_PROOF_SESSIONS` and `POLYVIBE_PROOF_MESSAGES` change them, to
  /// see how the costs grow.
  static let sessionCount = count("POLYVIBE_PROOF_SESSIONS", default: 500)
  static let messageCount = count("POLYVIBE_PROOF_MESSAGES", default: 1_000)

  /// How many messages the conversation lays out at first, and adds at each request for older ones:
  /// `POLYVIBE_PROOF_PAGE_SIZE`, 50 by default; `all` (or 0) lays every message out, as the first
  /// proof did, to compare.
  static let pageSize: Int? = {
    let value = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_PAGE_SIZE"] ?? "50"
    guard let size = Int(value), size > 0 else { return nil }
    return size
  }()

  /// Whether the sidebar's and the conversation's layouts are kept from one update to the next
  /// (`LayoutMemo`): `POLYVIBE_PROOF_LAYOUT_MEMO=off` lays them out at every update, as before, to
  /// compare.
  static let layoutMemo = ProcessInfo.processInfo.environment["POLYVIBE_PROOF_LAYOUT_MEMO"] != "off"

  /// How the conversation is shown, for the measures.
  static var pagingDescription: String {
    pageSize.map { "the last \($0) messages, \($0) more at each request" }
      ?? "every message laid out"
  }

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

  /// The message at `index` of a session's conversation: each session's differ, so that choosing
  /// another one changes every row.
  static func message(at index: Int, in session: Int) -> Message {
    let fromUser = index % 3 == 0
    let sentences = 1 + (index * 7 + session) % 5
    let text = (0..<sentences).map { sentence in
      lines[(index + session + sentence) % lines.count]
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
  static let panelWidth = 300
  /// 80 columns of an 11-point monospace font and the panel's margins (#503).
  static let terminalPanelWidth = 720

  /// The size the window opens at: the Mac's, made smaller where the screen's work area is. Asked
  /// for a window larger than the screen, Windows makes it smaller and SwiftCrossUI lays the window
  /// out again and again until it agrees: on the runner, asking for 1,400 × 900 on its 1,024 × 768
  /// screen held the window 10 to 11 s, every row laid out each time.
  static let defaultSize: (width: Int, height: Int) = {
    guard let area = NativeHooks.workAreaInPoints() else { return (windowWidth, windowHeight) }
    // Room for the title bar and the frame, which the size asked for leaves out.
    return (min(windowWidth, area.width - 32), min(windowHeight, area.height - 64))
  }()
}

/// What the proof was built from, for its measures.
enum ProofBuild {
  /// SwiftCrossUI's commit, as `Package.swift` pins it.
  static let swiftCrossUICommit = "d624dcce32f7d9670d59cf87eb821fdc60c63a42"
}
