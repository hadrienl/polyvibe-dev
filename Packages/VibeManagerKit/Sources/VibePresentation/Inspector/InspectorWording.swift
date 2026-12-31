import Foundation
import VibeDomain

/// The words of the reasoning effort outside the Mac (#498): the Mac's own (`EffortStatusMenu`),
/// said from this module's catalog.
enum EffortWording {
  /// A level as the menu lists it; `nil` is the agent's own.
  static func name(of level: String?) -> String {
    switch level {
    case nil:
      String(
        localized: "Default", bundle: .module,
        comment: "The agent's own reasoning effort, in the status bar's menu.")
    case "minimal":
      String(localized: "Minimal", bundle: .module, comment: "A level of reasoning effort.")
    case "low": String(localized: "Low", bundle: .module, comment: "A level of reasoning effort.")
    case "medium":
      String(localized: "Medium", bundle: .module, comment: "A level of reasoning effort.")
    case "high": String(localized: "High", bundle: .module, comment: "A level of reasoning effort.")
    case "xhigh":
      String(localized: "Extra High", bundle: .module, comment: "A level of reasoning effort.")
    case "max":
      String(localized: "Maximum", bundle: .module, comment: "A level of reasoning effort.")
    case "ultra":
      String(localized: "Ultra", bundle: .module, comment: "A level of reasoning effort.")
    case let level?: level
    }
  }

  /// The menu's own label, the level in force: a sentence each, as the Mac's.
  static func title(of level: String?) -> String {
    switch level {
    case nil: String(localized: "Effort: Default", bundle: .module)
    case "minimal": String(localized: "Effort: Minimal", bundle: .module)
    case "low": String(localized: "Effort: Low", bundle: .module)
    case "medium": String(localized: "Effort: Medium", bundle: .module)
    case "high": String(localized: "Effort: High", bundle: .module)
    case "xhigh": String(localized: "Effort: Extra High", bundle: .module)
    case "max": String(localized: "Effort: Maximum", bundle: .module)
    case "ultra": String(localized: "Effort: Ultra", bundle: .module)
    case let level?: String(localized: "Effort: \(level)", bundle: .module)
    }
  }

  static var help: String {
    String(
      localized: "The agent's reasoning effort", bundle: .module,
      comment: "Help of the status bar's menu of reasoning effort.")
  }

  static var stoppedHelp: String {
    String(
      localized: "Start the agent to change its effort.", bundle: .module,
      comment: "A line of the status bar's menu of reasoning effort, while the agent does not run.")
  }

  static var workingHelp: String {
    String(
      localized: "The agent is working: its effort can be changed between two turns.",
      bundle: .module,
      comment: "Help of the status bar's menu of reasoning effort, greyed out during a turn.")
  }
}

/// The words of the usage popovers outside the Mac (#498), which `VibeUI` says from its own
/// catalog.
enum UsageWording {
  static var usage: String {
    String(localized: "Usage", bundle: .module, comment: "A session's usage, heading.")
  }

  static var reading: String { String(localized: "Reading transcripts…", bundle: .module) }

  static var runningTime: LocalizedStringResource {
    LocalizedStringResource(
      "Running time", bundle: .module, comment: "A session's usage: how long its agent ran.")
  }

  static var runs: LocalizedStringResource {
    LocalizedStringResource(
      "Runs", bundle: .module, comment: "A session's usage: how many times its agent was started.")
  }

  static var responses: LocalizedStringResource {
    LocalizedStringResource(
      "Responses", bundle: .module,
      comment: "A session's usage: how many answers the agent wrote.")
  }

  static var defaultModel: String {
    String(
      localized: "Default", bundle: .module,
      comment: "The model an agent uses when none is chosen.")
  }

  static func recorded(since date: Date) -> String {
    String(
      localized: "Recorded since \(date.interfaceText(date: .abbreviated, time: .omitted)).",
      bundle: .module, comment: "The day runs started to be recorded.")
  }

  static func transcriptMissing(since date: Date) -> String {
    String(
      localized:
        "A transcript is no longer found; what it reported until \(date.interfaceText(date: .abbreviated, time: .shortened)) is kept.",
      bundle: .module, comment: "A date and time.")
  }

  static var publicPrices: String {
    String(
      localized: "API equivalent, at public prices", bundle: .module,
      comment: "Under a session's cost: what the tokens would have cost paid by the token.")
  }

  static func prices(readOn date: Date) -> String {
    String(
      localized:
        "Public prices from LiteLLM, read on \(date.interfaceText(date: .abbreviated, time: .omitted)).",
      bundle: .module,
      comment: "Where the prices of the costs come from, and the day they were read.")
  }

  static var withChildren: String {
    String(
      localized: "With its child sessions", bundle: .module,
      comment:
        "A coordinator's usage popover: the line of what it and every session it created cost together; it opens the list of the children."
    )
  }

  static func quota(of account: String) -> String {
    String(
      localized: "Quota · \(account)", bundle: .module,
      comment: "A session's usage: the quota of the account it runs on, named after the dot.")
  }

  static var asking: String { String(localized: "Asking…", bundle: .module) }

  // MARK: A folder's

  static var folderUsage: String { String(localized: "Folder usage", bundle: .module) }

  static var noFolderUsage: String {
    String(localized: "No usage recorded for this folder.", bundle: .module)
  }

  static var missingUsage: String {
    String(
      localized: "Some sessions have no recorded usage. The total may be incomplete.",
      bundle: .module)
  }

  static var trackingGaps: String {
    String(
      localized: "Usage tracking was interrupted. Only recorded usage is included.",
      bundle: .module)
  }

  static var uncertainLinks: String {
    String(
      localized: "Some session links are missing or cyclic. Their own folders are used.",
      bundle: .module)
  }

  static var sessions: LocalizedStringResource {
    LocalizedStringResource("Sessions", bundle: .module)
  }

  static func archived(_ count: Int) -> String {
    String(
      localized: "\(count) archived", bundle: .module,
      comment: "Folder usage (#673): how many of the folder's sessions are archived.")
  }

  static var costByModel: String {
    String(
      localized: "Cost by model", bundle: .module,
      comment: "Folder usage (#673): a section listing what each model cost.")
  }

  static var total: LocalizedStringResource {
    LocalizedStringResource(
      "Total", bundle: .module, comment: "The last row of the Usage window's table.")
  }

  static var about: String {
    String(
      localized: "About these figures", bundle: .module,
      comment:
        "Folder usage (#673): a section saying what the figures include and where prices come from."
    )
  }

  static var allTime: String { String(localized: "All time", bundle: .module) }

  static var includes: String {
    String(
      localized: "Includes subfolders, worktrees, delegated and archived sessions.",
      bundle: .module)
  }

  static var currentProject: String {
    String(
      localized:
        "Usage follows the sessions’ current project. Deleted sessions cannot be attributed to a folder.",
      bundle: .module)
  }
}
