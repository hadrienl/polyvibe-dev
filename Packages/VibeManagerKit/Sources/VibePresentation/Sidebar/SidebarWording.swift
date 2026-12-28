import Foundation
import VibeDomain

/// The sidebar's words outside the Mac (#494): the Mac's own sentences, which its views say from
/// `VibeUI`'s catalog, said here from this module's, in the same languages. Two are new: the Mac's
/// empty In Progress and Done columns speak of ⌘N and of a swipe, which Windows and Linux do not
/// have.
enum SidebarWording {
  static var cancel: String {
    String(localized: "Cancel", bundle: .module)
  }

  static var rename: String {
    String(localized: "Rename", bundle: .module, comment: "Renames a session.")
  }

  static var changeIcon: String { String(localized: "Change Icon…", bundle: .module) }
  static var changeTheme: String {
    String(localized: "Change Conversation Theme…", bundle: .module)
  }
  static var showInFolder: String { String(localized: "Show in Folder", bundle: .module) }
  static var automaticArchive: String {
    String(
      localized: "Automatic Archive…", bundle: .module,
      comment: "A button at the head of the Done column.")
  }

  static var newSession: String {
    String(localized: "New Session in This Folder", bundle: .module)
  }

  static var switchAgent: String {
    String(localized: "Switch Agent…", bundle: .module)
  }

  static var renameGroup: String {
    String(localized: "Rename Group…", bundle: .module)
  }

  static var groupName: String {
    String(localized: "Group name", bundle: .module, comment: "The field that renames a group.")
  }

  static var name: String {
    String(localized: "Name", bundle: .module)
  }

  static var ok: String {
    String(localized: "OK", bundle: .module)
  }

  static var groupNotRenamed: String {
    String(localized: "The group could not be renamed.", bundle: .module)
  }

  static var useFolderName: String {
    String(localized: "Use Folder Name", bundle: .module)
  }

  static func toggleGroup(isExpanded: Bool) -> String {
    isExpanded
      ? String(localized: "Collapse Group", bundle: .module)
      : String(localized: "Expand Group", bundle: .module)
  }

  static func toggleChildren(isExpanded: Bool) -> String {
    isExpanded
      ? String(
        localized: "Hide Children", bundle: .module,
        comment: "Folds a coordinator session's children.")
      : String(
        localized: "Show Children", bundle: .module,
        comment: "Unfolds a coordinator session's children.")
  }

  static var callingYou: String {
    String(
      localized: "Calling you", bundle: .module,
      comment: "A coordinator session asked for the user.")
  }

  static func needYou(_ count: Int) -> String {
    String(
      localized: "\(count) need you", bundle: .module,
      comment: "How many child sessions of a coordinator wait for the user.")
  }

  static var coordinator: String {
    String(
      localized: "Coordinator", bundle: .module,
      comment: "A session that coordinates child sessions.")
  }

  static func children(_ count: Int) -> String {
    String(
      localized: "\(count) children", bundle: .module,
      comment: "How many child sessions a coordinator has.")
  }

  static func running(_ count: Int) -> String {
    String(
      localized: "\(count) running", bundle: .module,
      comment: "How many child sessions of a coordinator have their agent running.")
  }

  static func folding(isExpanded: Bool) -> String {
    isExpanded
      ? String(localized: "Expanded", bundle: .module)
      : String(localized: "Collapsed", bundle: .module)
  }

  static var moveUp: String { String(localized: "Move Up", bundle: .module) }
  static var moveDown: String { String(localized: "Move Down", bundle: .module) }
  static var moveGroupUp: String { String(localized: "Move Group Up", bundle: .module) }
  static var moveGroupDown: String { String(localized: "Move Group Down", bundle: .module) }

  static var status: String {
    String(
      localized: "Status", bundle: .module,
      comment: "The submenu that moves a session between columns.")
  }

  static var closeSession: String { String(localized: "Close Session", bundle: .module) }

  static func archive(asks: Bool) -> String {
    asks
      ? String(localized: "Archive…", bundle: .module)
      : String(localized: "Archive", bundle: .module)
  }

  static var unarchive: String { String(localized: "Unarchive", bundle: .module) }

  static var searchSessions: String { String(localized: "Search sessions", bundle: .module) }
  static var sortBy: String { String(localized: "Sort By", bundle: .module) }
  static var agent: String { String(localized: "Agent", bundle: .module) }
  static var folder: String { String(localized: "Folder", bundle: .module) }
  static var anyFolder: String { String(localized: "Any folder", bundle: .module) }
  static var clearFilter: String { String(localized: "Clear Filter", bundle: .module) }
  static var groupByFolder: String {
    String(localized: "Group Sessions by Folder", bundle: .module)
  }
  static var sessions: String { String(localized: "Sessions", bundle: .module) }

  static var noFolder: String {
    String(
      localized: "No Folder", bundle: .module,
      comment: "The group of the sessions that have no working folder.")
  }

  static func archived(_ count: Int) -> String {
    String(
      localized: "Archived (\(count))", bundle: .module,
      comment: "The line at the foot of the sidebar that opens the archived sessions.")
  }

  static var noArchivedSession: String {
    String(localized: "No archived session", bundle: .module)
  }

  static func doneChildren(_ count: Int, isShown: Bool) -> String {
    isShown
      ? String(localized: "Hide Done Sessions", bundle: .module)
      : String(localized: "Show Done Sessions (\(count))", bundle: .module)
  }

  static func tab(_ name: String, count: Int, needsAttention: Bool) -> String {
    needsAttention
      ? String(
        localized: "\(name), \(count) sessions, one waits for you", bundle: .module,
        comment: "A column tab: its name, how many sessions it holds.")
      : String(
        localized: "\(name), \(count) sessions", bundle: .module,
        comment: "A column tab: its name, how many sessions it holds.")
  }

  static var noMatchingSession: String {
    String(localized: "No matching session", bundle: .module)
  }

  static func noMatch(in column: String) -> String {
    String(
      localized: "No session in \(column) matches this filter.", bundle: .module,
      comment: "A task status, the name of a column of the sidebar.")
  }

  static func empty(_ column: SessionTaskStatus) -> String {
    switch column {
    case .todo:
      return String(
        localized: "Nothing planned. A session added to To Do waits here until you start it.",
        bundle: .module)
    case .doing:
      return String(
        localized: "Nothing in progress.", bundle: .module,
        comment: "The In Progress column of the sidebar, empty, on Windows and Linux.")
    case .waiting:
      return String(
        localized: "Nothing is waiting on a review, a build or someone else.", bundle: .module)
    case .done, .archived:
      return String(
        localized: "Nothing done yet.", bundle: .module,
        comment: "The Done column of the sidebar, empty, on Windows and Linux.")
    }
  }
}
