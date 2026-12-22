import Foundation
import VibeApplication
import VibeDomain

/// A line of the sidebar, as a list of Windows or Linux holds it (#494): a string it can store and
/// give back, whatever the line is.
public enum SidebarLineID: Hashable, Sendable {
  case session(SessionID)
  /// A group's header, by what its fold is stored under (`SessionGroup.foldKey`).
  case group(SessionFolderKey)
  /// “Show Done Sessions” under a coordinator's children (#352).
  case doneChildren(SessionID)

  public var token: String {
    switch self {
    case .session(let id): "s:" + id.description
    case .group(let key): "g:" + key.path
    case .doneChildren(let id): "d:" + id.description
    }
  }

  public init?(token: String) {
    let rest = String(token.dropFirst(2))
    switch token.prefix(2) {
    case "s:":
      guard let uuid = UUID(uuidString: rest) else { return nil }
      self = .session(SessionID(rawValue: uuid))
    case "g:":
      self = .group(SessionFolderKey(path: rest))
    case "d:":
      guard let uuid = UUID(uuidString: rest) else { return nil }
      self = .doneChildren(SessionID(rawValue: uuid))
    default:
      return nil
    }
  }

  public var sessionID: SessionID? {
    if case .session(let id) = self { return id }
    return nil
  }
}

/// How a word of a line is set apart: by its colour, after its symbol and its words (the Mac's
/// rule: the state survives a colour nobody can tell apart).
public enum SidebarTone: Equatable, Sendable {
  case secondary
  case active
  case attention
  case error

  init(_ severity: SessionStatusSeverity) {
    switch severity {
    case .normal: self = .secondary
    case .active: self = .active
    case .attention: self = .attention
    case .error: self = .error
    }
  }
}

/// What a session's line shows: what the Mac's `SessionRow` shows, as words.
public struct SidebarSessionRow: Equatable, Sendable {
  public let id: SessionID
  public let name: String
  /// The agent's name; for a child listed in its coordinator's column, its own status after it.
  public let detail: String
  /// The state, as the Mac's row says it.
  public let status: String
  public let tone: SidebarTone
  /// What waits for the user is set apart by more than its colour.
  public let needsAttention: Bool
  /// The badge: the session's colour, and the first letter of its name where the Mac draws a
  /// symbol of SF Symbols, which Windows and Linux do not have.
  public let colorHex: String
  public let iconID: SessionIconID?
  public let monogram: String
  /// The shortcut that selects it, when the window has one.
  public let shortcut: String?
  /// A child is set in under its coordinator (#352).
  public let isChild: Bool
  public let accessibilityLabel: String
}

/// A group's header (#27): its folder, how many sessions it holds and the most pressing of their
/// states, readable with the group folded.
public struct SidebarGroupRow: Equatable, Sendable {
  public let key: SessionFolderKey
  public let title: String
  public let count: Int
  public let isExpanded: Bool
  /// A search unfolds every group, which then cannot be folded.
  public let canFold: Bool
  public let isMissing: Bool
  public let headline: String?
  public let headlineTone: SidebarTone?
  /// The project's icon, worn by one of its sessions (#509); drawn when its file is there.
  public let iconID: SessionIconID?
  public let accessibilityLabel: String
}

/// “Show Done Sessions (3)”, or “Hide Done Sessions” once shown (#352).
public struct SidebarDoneChildrenRow: Equatable, Sendable {
  public let coordinator: SessionID
  public let title: String
  public let isShown: Bool
}

public struct SidebarLine: Identifiable, Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case session(SidebarSessionRow)
    case group(SidebarGroupRow)
    case doneChildren(SidebarDoneChildrenRow)
  }

  public let id: SidebarLineID
  public let content: Content

  /// Only a session is selected; a header or a fold is activated.
  public var isSelectable: Bool {
    if case .session = content { return true }
    return false
  }
}

/// A tab of the four columns (#80): its name, how many sessions it holds, and whether one of them
/// waits for the user, which the column hides when it is not on screen.
public struct SidebarColumnTab: Identifiable, Equatable, Sendable {
  public let column: SessionTaskStatus
  public let title: String
  public let count: Int
  public let needsAttention: Bool
  public let isSelected: Bool
  public let accessibilityLabel: String

  public var id: SessionTaskStatus { column }
}

/// The foot of the sidebar: the sort, the grouping, the filter, the archived sessions.
public struct SidebarFooter: Equatable, Sendable {
  public let sortTitle: String
  public let isGrouped: Bool
  public let isNarrowing: Bool
  public let groupingTitle: String
  public let clearFilterTitle: String
  public let archivedTitle: String
}

/// What the column says when it lists nothing: "nothing here" and "nothing matched", told apart.
public struct SidebarEmptyState: Equatable, Sendable {
  public let title: String
  public let message: String
  /// Only a filter has a way out.
  public let clearFilterTitle: String?
}

/// The name being edited: a session's (#183) or a group's (#27).
public struct SidebarRename: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    case session(SessionID)
    case group(SessionFolderKey)
  }

  public let target: Target
  /// The name it has now, which the field starts from.
  public let name: String
  public let placeholder: String
  public let confirmTitle: String
  public let cancelTitle: String
}

/// The question a command on several sessions asks (#77), as the model words it.
public struct SidebarQuestion: Equatable, Sendable {
  public struct Answer: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
      case confirm
      case withoutRestart
      case keepOpen
      case summarize
      case cancel
    }

    public let kind: Kind
    public let title: String
    public var id: Kind { kind }
  }

  public let title: String
  public let message: String
  public let answers: [Answer]
}

/// What a command could not do, told once it is over until the user dismisses it: a group that
/// kept its name, or the sessions of a batch left as they were (#77) — the Mac's alert and toast.
public struct SidebarNotice: Equatable, Sendable {
  public let title: String
  public let message: String
  public let dismissTitle: String
}

/// An item of a menu of the sidebar: a row's, a header's, the foot's.
public struct SidebarMenuItem: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case action(SidebarCommand)
    case toggle(SidebarCommand, isOn: Bool)
    case separator
    case submenu([SidebarMenuItem])
  }

  public let title: String
  public let kind: Kind
  public let isEnabled: Bool

  public init(title: String, kind: Kind, isEnabled: Bool = true) {
    self.title = title
    self.kind = kind
    self.isEnabled = isEnabled
  }

  public static let separator = SidebarMenuItem(title: "", kind: .separator)

  public var command: SidebarCommand? {
    switch kind {
    case .action(let command), .toggle(let command, _): return command
    case .separator, .submenu: return nil
    }
  }

  public var children: [SidebarMenuItem] {
    if case .submenu(let children) = kind { return children }
    return []
  }
}

/// What an item of a menu of the sidebar does, on the lines it was opened for.
public enum SidebarCommand: Hashable, Sendable {
  case rename
  case renameGroup
  case useFolderName
  case toggleGroup
  case toggleChildren
  case moveUp
  case moveDown
  case moveGroupUp
  case moveGroupDown
  /// The usage of the group's folder (#498).
  case folderUsage
  /// The group's folder in the file manager.
  case reveal
  case changeIcon
  case changeTheme
  case restart
  /// The automatic archive's page of the settings (#405).
  case archiveRules
  case setStatus(SessionTaskStatus)
  case close
  case archive
  case unarchive
  case batch(SessionBatchAction)
  case sort(SessionSort)
  case agentFacet(String)
  /// `nil`: any folder.
  case folderFacet(String?)
  case clearFilter
  case toggleGrouping
}
