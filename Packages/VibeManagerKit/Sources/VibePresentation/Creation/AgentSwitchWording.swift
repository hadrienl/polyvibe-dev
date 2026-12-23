import Foundation

/// The words of the switch of agent on Windows and Linux (#497), the Mac's own.
public enum AgentSwitchWording {
  static func title(_ session: String) -> String {
    String(
      localized: "Switch Agent — \(session)", bundle: .module,
      comment: "Title of the Switch Agent sheet: the session's name.")
  }

  static func running(_ agent: String) -> String {
    String(
      localized: "\(agent) — running", bundle: .module,
      comment: "The session's current agent and model, which is running.")
  }

  public static var now: String {
    String(localized: "Now", bundle: .module, comment: "The agent the session runs now.")
  }

  public static var switchTo: String {
    String(
      localized: "Switch to", bundle: .module, comment: "Heads the list of agents to switch to.")
  }

  public static var conversation: String { String(localized: "Conversation", bundle: .module) }

  static func name(of choice: AgentSwitchModel.ContextChoice) -> String {
    switch choice {
    case .resume: String(localized: "Continue the conversation", bundle: .module)
    case .history: String(localized: "New conversation with history", bundle: .module)
    case .summary: String(localized: "New conversation with summary", bundle: .module)
    }
  }

  static var retry: String {
    String(localized: "Try resuming the conversation anyway", bundle: .module)
  }

  static func summary(_ agent: String) -> String {
    String(
      localized: "Summary handed to \(agent)", bundle: .module,
      comment: "Heads the summary the new agent is started with: its name.")
  }

  static func size(_ used: String, of limit: String) -> String {
    String(
      localized: "\(used) of \(limit)", bundle: .module,
      comment: "The summary's size, then the most an agent accepts.")
  }

  static func overflow(_ size: String) -> String {
    String(
      localized: "\(size) over what an agent can be started with. Shorten the summary.",
      bundle: .module, comment: "A size, formatted: “120 bytes”, “1.5 KiB”.")
  }

  static var shortened: String {
    String(
      localized: "This summary was shortened to fit what the agent accepts.", bundle: .module)
  }

  public static var regenerate: String {
    String(localized: "Regenerate the summary", bundle: .module)
  }

  public static var cancel: String { String(localized: "Cancel", bundle: .module) }

  static var tryAgain: String { String(localized: "Try Again", bundle: .module) }

  static var dismiss: String { String(localized: "Dismiss", bundle: .module) }

  static func switchBack(_ agent: String) -> String {
    String(localized: "Switch Back to \(agent)…", bundle: .module)
  }
}
