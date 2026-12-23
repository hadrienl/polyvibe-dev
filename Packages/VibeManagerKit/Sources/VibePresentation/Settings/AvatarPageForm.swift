import Foundation
import VibeApplication

/// What a button of the page of the avatars does (#510).
public enum AvatarPageCommand: Hashable, Sendable {
  case showAvatar(AvatarID)
  case showJob(UUID)
  case toggleCreation
  case generate
  /// Asks the system for a file: the window's to do, then `AvatarPagePresentation.importArchive`.
  case importArchive
  case use(AvatarID)
  case rename(AvatarID)
  case duplicate(AvatarID)
  /// Asks the system where to write: the window's to do, with `AvatarPagePresentation.archive`.
  case export(AvatarID, includingDescription: Bool)
  case delete(AvatarID)
  case complete(AvatarID)
  case keep(AvatarID)
  case redrawAll(AvatarID)
  case redraw(AvatarExpression)
  case cancelGeneration
  case retry(UUID)
  case saveAgain(UUID)
  case removeJob(UUID)
  case reviseDescription(UUID)
}

/// The page Settings › Notifications › Avatars of Windows and Linux (#510), in the user's words:
/// the Mac's (#154), as lines and buttons its window draws. Compared to know what to draw again.
public struct AvatarPageForm<Image: Equatable>: Equatable {
  public struct Button: Identifiable, Equatable {
    public let id: AvatarPageCommand
    public let title: String
    /// What a screen reader says, and the pointer shows, when the title is a sign.
    public var help: String?
    public var isEnabled = true
  }

  /// A line of the list: an avatar, or a generation that is not one yet.
  public struct Row: Identifiable, Equatable {
    public let id: AvatarPageCommand
    public let name: String
    public let detail: String
    public let badges: [String]
    public let image: Image?
    public let isSelected: Bool
  }

  public struct Agent: Identifiable, Equatable {
    public let id: String
    /// Its name, and why it cannot draw when it cannot.
    public let title: String
    public let isEnabled: Bool
  }

  /// The card that makes a new avatar.
  public struct Creation: Equatable {
    /// Why nothing can be made now, or what the card is for.
    public let detail: String
    public let isEnabled: Bool
    public let isOpen: Bool
    public let agents: [Agent]
    public let selectedAgent: String?
    public let canGenerate: Bool
  }

  public struct Note: Equatable {
    public let text: String
    public let isWarning: Bool
  }

  public struct Tile: Identifiable, Equatable {
    public let id: AvatarExpression
    public let name: String
    public let image: Image?
    /// Read, and without this expression.
    public let isMissing: Bool
    public let button: Button?
  }

  /// The avatar, or the generation, selected.
  public struct Preview: Equatable {
    public let id: AvatarPageCommand
    public let name: String
    public let detail: String
    public let badges: [String]
    public let description: String?
    public let notes: [Note]
    /// What an agent is drawing now, and for how long.
    public let progress: String?
    public let buttons: [[Button]]
    /// Whether keeping this draft puts it in the floating panel; `nil` for what is not a draft.
    public let usesKeptDraft: Bool?
    /// Whether it has images to animate.
    public let isAnimated: Bool
    /// "2 expressions missing", or how to draw one again.
    public let expressionsDetail: String?
    public let tiles: [Tile]
  }

  /// Asked before what loses something.
  public struct Question: Identifiable, Equatable {
    /// Another one each time it is asked.
    public let id: UUID
    public let title: String
    public let message: String
    public let confirm: String
  }

  public let summary: String
  public let rows: [Row]
  public let isImporting: Bool
  public let creation: Creation
  public let preview: Preview?
  public let renaming: AvatarID?
  public let question: Question?
  /// Changed when the page itself writes the description: what is typed is the field's.
  public let descriptionRevision: Int
}
