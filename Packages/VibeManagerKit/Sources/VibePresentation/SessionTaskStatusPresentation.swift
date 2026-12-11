import Foundation
import VibeDomain

/// What a task status looks like: its words and its symbol (#80). Its colour is the views', in
/// `VibeUI`.
///
/// The symbol sets each status apart by its shape, so that the colour is never the only thing
/// telling two columns apart.
extension SessionTaskStatus {
  public var label: LocalizedStringResource {
    switch self {
    case .todo:
      return LocalizedStringResource(
        "To Do", bundle: .module, comment: "A task status: the session is planned, not started.")
    case .doing:
      return LocalizedStringResource(
        "In Progress", bundle: .module, comment: "A task status: the session is being worked on.")
    case .waiting:
      return LocalizedStringResource(
        "Waiting", bundle: .module,
        comment: "A task status: the session waits on something else, a review or a build.")
    case .done:
      return LocalizedStringResource(
        "Done", bundle: .module, comment: "A task status: the session's work is finished.")
    case .archived:
      return LocalizedStringResource(
        "Archived", bundle: .module, comment: "A task status: the session is archived.")
    }
  }

  /// The command that moves a session to this status, in a menu or a swipe button.
  public var moveTitle: LocalizedStringResource {
    switch self {
    case .todo:
      return LocalizedStringResource(
        "Move to To Do", bundle: .module, comment: "Changes a session's task status.")
    case .doing:
      return LocalizedStringResource(
        "Move to In Progress", bundle: .module, comment: "Changes a session's task status.")
    case .waiting:
      return LocalizedStringResource(
        "Move to Waiting", bundle: .module, comment: "Changes a session's task status.")
    case .done:
      return LocalizedStringResource(
        "Move to Done", bundle: .module, comment: "Changes a session's task status.")
    case .archived:
      // No ellipsis: archiving asks only when it stops work in progress (#115).
      return LocalizedStringResource(
        "Archive", bundle: .module, comment: "A swipe button that archives a session.")
    }
  }

  /// The word on a swipe button, which has room for one.
  public var buttonTitle: LocalizedStringResource {
    self == .archived
      ? LocalizedStringResource(
        "Archive", bundle: .module, comment: "A swipe button that archives a session.")
      : label
  }

  public var symbolName: String {
    switch self {
    case .todo: return "circle.dashed"
    case .doing: return "circle.lefthalf.filled"
    case .waiting: return "pause.circle"
    case .done: return "checkmark.circle.fill"
    case .archived: return "archivebox"
    }
  }
}
