import Foundation

/// The new session's words outside the Mac (#497): the Mac's own sentences (`NewSessionDraftView`),
/// said from this module's catalog. Two are new: the sentence that names the Mac, and the line of
/// keys, whose Option is Alt on Windows and Linux.
public enum CreationWording {
  // MARK: - The draft

  public static var newSession: String {
    String(localized: "New Session", bundle: .module, comment: "An unnamed new session.")
  }
  /// In the place of a conversation, before the first session.
  public static var noSessionTitle: String {
    String(localized: "No session yet", bundle: .module)
  }
  public static var noSessionMessage: String {
    String(localized: "Create one to start a terminal and its coding agent.", bundle: .module)
  }
  public static var nothingStarts: String {
    String(localized: "Nothing starts before you send.", bundle: .module)
  }
  public static var discard: String {
    String(localized: "Discard", bundle: .module, comment: "Discards the new session's draft.")
  }
  public static var sessionName: String {
    String(
      localized: "Session name", bundle: .module,
      comment: "The name of a session, as the label or placeholder of the field that sets it.")
  }
  public static var required: String {
    String(
      localized: "Required", bundle: .module, comment: "An option of a new session to fill.")
  }
  static var draft: String {
    String(localized: "Draft", bundle: .module, comment: "Under a new session not created yet.")
  }
  public static func progress(_ phase: SessionInCreation.Phase) -> String {
    switch phase {
    case .saving: String(localized: "Creating the session…", bundle: .module)
    case .starting: String(localized: "Starting the agent…", bundle: .module)
    }
  }

  // MARK: - Template

  public static var template: String {
    String(
      localized: "Prompt template", bundle: .module,
      comment: "The template the session starts from.")
  }
  static var noTemplate: String {
    String(localized: "None — free prompt", bundle: .module, comment: "No prompt template.")
  }
  static var noTemplateYet: String {
    String(
      localized: "No templates yet — Manage… to write one, or add the examples.",
      bundle: .module, comment: "Manage… is the button next to the template picker.")
  }
  static var templateHelp: String {
    String(
      localized: "A template can propose the folder, the name and the appearance.",
      bundle: .module)
  }
  public static var manageTemplates: String {
    String(
      localized: "Manage…", bundle: .module, comment: "Opens the prompt templates window.")
  }
  public static var templateChanged: String {
    String(localized: "This template changed since you picked it.", bundle: .module)
  }
  public static var reload: String {
    String(
      localized: "Reload", bundle: .module,
      comment: "Reloads the changed template into the form.")
  }
  public static var editAsText: String {
    String(localized: "Edit as Text", bundle: .module)
  }
  static func rendered(size: String, limit: String, template: String, revision: String) -> String {
    String(
      localized: "\(size) of \(limit) · From “\(template)”, revision \(revision)",
      bundle: .module,
      comment: "The prompt's size, the most an agent accepts, the template's name and revision.")
  }

  // MARK: - Folder

  public static var workingFolder: String {
    String(localized: "Working folder", bundle: .module)
  }
  public static var chooseFolder: String {
    String(localized: "Choose a folder", bundle: .module)
  }
  public static var choose: String {
    String(
      localized: "Choose…", bundle: .module, comment: "Opens a panel to choose the working folder.")
  }
  public static var chooseButton: String {
    String(localized: "Choose", bundle: .module, comment: "The button of the folder panel.")
  }
  static var folderNotFound: String {
    String(
      localized: "Folder not found", bundle: .module, comment: "A recent folder that has gone.")
  }
  static var folderFromTemplate: String {
    String(localized: "Proposed by the template — change it if needed.", bundle: .module)
  }
  public static var removeFromRecents: String {
    String(
      localized: "Remove from Recents", bundle: .module, comment: "Forgets a recent folder.")
  }
  static var showFewer: String {
    String(
      localized: "Show Fewer", bundle: .module,
      comment: "Folds the recent folders back to three.")
  }
  static func showMore(_ count: Int) -> String {
    String(
      localized: "Show \(count) More", bundle: .module,
      comment: "Shows the other recent folders. The number of them.")
  }

  // MARK: - Agent

  public static var agent: String {
    String(
      localized: "Agent", bundle: .module, comment: "The coding agent the session runs.")
  }
  static var lookingForAgents: String {
    String(localized: "Looking for coding agents…", bundle: .module)
  }
  static var noAgent: String {
    // Both compiled everywhere, so that Xcode keeps both in the catalog.
    if UsagePresentation.isMac {
      return String(localized: "No coding agent was detected on this Mac.", bundle: .module)
    }
    return String(
      localized: "No coding agent was detected on this computer.", bundle: .module,
      comment: "On Windows and Linux.")
  }
  public static var detectAgain: String {
    String(localized: "Detect again", bundle: .module)
  }
  static var signsInItself: String {
    String(localized: "The agent will ask you to sign in inside the terminal.", bundle: .module)
  }
  static func install(_ name: String, updates: Bool) -> String {
    updates
      ? String(localized: "Update \(name)…", bundle: .module, comment: "An agent's name.")
      : String(localized: "Install \(name)…", bundle: .module, comment: "An agent's name.")
  }
  static func copy(_ command: String) -> String {
    String(
      localized: "Copy \(command)", bundle: .module,
      comment: "A command line to paste in a terminal: claude auth login.")
  }
  public static var model: String {
    String(localized: "Model", bundle: .module, comment: "The model of a coding agent.")
  }
  static var defaultModel: String {
    String(localized: "Default model of the agent", bundle: .module)
  }
  static func modelHelp(isEmpty: Bool) -> String {
    isEmpty
      ? String(
        localized: "This agent published no model list, so it keeps its own default.",
        bundle: .module)
      : String(localized: "Read from the list the CLI caches for itself.", bundle: .module)
  }
  public static var effort: String {
    String(
      localized: "Reasoning effort", bundle: .module,
      comment: "The status bar's menu, for VoiceOver.")
  }

  // MARK: - More options

  public static var moreOptions: String {
    String(localized: "More Options", bundle: .module, comment: "Unfolds the ticket.")
  }
  public static var ticket: String {
    String(
      localized: "Ticket", bundle: .module, comment: "The ticket the new session works on.")
  }
  public static var ticketHelp: String {
    String(
      localized:
        "Optional. An address, or #12 in the working folder’s repository. Left empty, a branch named after a ticket gives one.",
      bundle: .module)
  }
  public static var theme: String {
    String(localized: "Conversation Theme", bundle: .module)
  }
  static var followSettings: String {
    String(
      localized: "Follow Settings", bundle: .module,
      comment: "A session's conversation theme: none of its own.")
  }

  // MARK: - Prompt

  public static var initialPrompt: String {
    String(localized: "Initial prompt", bundle: .module)
  }
  public static var promptPlaceholder: String {
    String(
      localized: "Describe the task: it will be the agent’s first message…", bundle: .module)
  }
  public static var attachFiles: String {
    String(localized: "Attach Files…", bundle: .module, comment: "Joins files to the prompt.")
  }
  public static var coordinate: String {
    String(
      localized: "Coordinate", bundle: .module,
      comment: "The composer's button letting the agent create and follow sessions.")
  }
  public static var addToToDo: String {
    String(
      localized: "Add to To Do", bundle: .module,
      comment: "Creates a session without launching it.")
  }
  public static var createAndLaunch: String {
    String(localized: "Create & Launch", bundle: .module)
  }
  static var emptyPrompt: String {
    String(localized: "Without a prompt, the agent starts with nothing to do.", bundle: .module)
  }
  static func problems(_ count: Int) -> String {
    String(localized: "\(count) problems to fix", bundle: .module)
  }
  public static var keys: String {
    String(
      localized:
        "Enter creates and launches · Shift+Enter starts a new line · Alt+Enter adds to To Do · Escape discards the draft",
      bundle: .module,
      comment: "Under the new session's prompt, on Windows and Linux: the keys as they name them.")
  }

  // MARK: - The hooks of an agent

  public static func hooksTitle(_ agent: String) -> String {
    String(
      localized: "Track \(agent) activity?", bundle: .module,
      comment:
        "Title of the sheet asking to approve an agent's hooks; the argument is the agent's name.")
  }
  public static func hooksReason(_ agent: String) -> String {
    String(
      localized: """
        To show in the sidebar when \(agent) is working, asks a question or has \
        finished an answer, Polyvibe adds hooks to its sessions. They only note these moments \
        in a file of Polyvibe's; they never answer in your place.
        """,
      bundle: .module, comment: "Why the hooks are added; the argument is the agent's name.")
  }
  public static func hooksApproval(_ agent: String) -> String {
    String(
      localized: """
        \(agent) asks for new hooks to be approved once. Polyvibe approves these \
        ones, and no other.
        """,
      bundle: .module, comment: "What approving does; the argument is the agent's name.")
  }
  public static var hooksCommands: String {
    String(localized: "Commands the hooks run", bundle: .module)
  }
  public static var hooksLater: String {
    String(
      localized: "You can change this later in Settings.", bundle: .module,
      comment: "Under the question about an agent's hooks.")
  }
  public static var notNow: String {
    String(
      localized: "Not Now", bundle: .module, comment: "Declines to approve an agent's hooks.")
  }
  public static var trackActivity: String {
    String(localized: "Track Activity", bundle: .module, comment: "Approves an agent's hooks.")
  }
}
