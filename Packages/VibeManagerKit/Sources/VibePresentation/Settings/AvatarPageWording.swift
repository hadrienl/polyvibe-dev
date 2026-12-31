import Foundation
import VibeApplication
import VibeDomain

/// The words of the page of the avatars on Windows and Linux (#510): the Mac's own (#154).
public enum AvatarPageWording {
  public static var avatars: String { String(localized: "Avatars", bundle: .module) }
  public static var back: String { String(localized: "Back", bundle: .module) }
  public static var preview: String { String(localized: "Preview", bundle: .module) }
  public static var animatedPreview: String {
    String(localized: "Animated preview of the avatar", bundle: .module)
  }
  public static var expressions: String { String(localized: "Expressions", bundle: .module) }
  public static var readingArchive: String {
    String(localized: "Reading the archive…", bundle: .module)
  }
  public static var create: String { String(localized: "Create a New Avatar", bundle: .module) }
  public static var description: String { String(localized: "Description", bundle: .module) }
  public static var descriptionHelp: String {
    String(
      localized: "Its look only: the agent draws the same character in ten expressions.",
      bundle: .module)
  }
  public static var drawnBy: String { String(localized: "Drawn by", bundle: .module) }
  public static var quota: String {
    String(
      localized: "The generation uses the account and the quota of this agent.", bundle: .module)
  }
  public static var importArchive: String {
    String(localized: "Import an Archive…", bundle: .module)
  }
  public static var generate: String { String(localized: "Generate", bundle: .module) }
  public static var useKept: String {
    String(localized: "Use it in the floating panel", bundle: .module)
  }
  public static var name: String { String(localized: "Name", bundle: .module) }
  public static var rename: String { String(localized: "Rename", bundle: .module) }
  public static var nameLimit: String {
    String(localized: "\(AvatarManifest.maximumNameLength) characters at most.", bundle: .module)
  }
  public static var cancel: String { String(localized: "Cancel", bundle: .module) }
  public static var export: String { String(localized: "Export…", bundle: .module) }
  public static var save: String { String(localized: "Save", bundle: .module) }

  static var describeOrImport: String {
    String(localized: "Describe it to an agent, or import an archive", bundle: .module)
  }
  static var availableAfterGeneration: String {
    String(
      localized: "Available once the generation under way ends", bundle: .module,
      comment: "Why the card that makes an avatar is greyed out.")
  }
  static var availableAfterImport: String {
    String(
      localized: "Available once the archive is read", bundle: .module,
      comment: "Why the card that makes an avatar is greyed out.")
  }

  // MARK: - Badges

  static var inUse: String {
    String(localized: "In Use", bundle: .module, comment: "The avatar of the floating panel.")
  }
  static var toCheck: String {
    String(localized: "To Check", bundle: .module, comment: "An avatar made and not yet kept.")
  }
  static var underWay: String {
    String(localized: "Under Way", bundle: .module, comment: "An avatar being drawn.")
  }
  static var failed: String {
    String(localized: "Failed", bundle: .module, comment: "An avatar that could not be drawn.")
  }
  static var unreadable: String {
    String(localized: "Unreadable", bundle: .module, comment: "An avatar that cannot be read.")
  }
  static var incomplete: String {
    String(localized: "Incomplete", bundle: .module, comment: "An avatar that lacks expressions.")
  }

  // MARK: - Actions

  static var use: String { String(localized: "Use This Avatar", bundle: .module) }
  static var renameAsked: String { String(localized: "Rename…", bundle: .module) }
  static var duplicate: String { String(localized: "Duplicate", bundle: .module) }
  static var exportWithoutDescription: String {
    String(localized: "Export Without the Description…", bundle: .module)
  }
  static var deleteAsked: String { String(localized: "Delete…", bundle: .module) }
  static var discardAsked: String { String(localized: "Discard…", bundle: .module) }
  static var complete: String {
    String(
      localized: "Complete It", bundle: .module, comment: "Makes a draft to complete an avatar.")
  }
  static var keep: String {
    String(
      localized: "Keep", bundle: .module, comment: "Keeps an avatar just made in the library.")
  }
  static var drawAllAgain: String { String(localized: "Draw Everything Again", bundle: .module) }
  static var editDescription: String {
    String(localized: "Edit the Description…", bundle: .module)
  }
  static var remove: String { String(localized: "Remove", bundle: .module) }
  static var tryAgain: String { String(localized: "Try Again", bundle: .module) }
  static var saveAgain: String {
    String(localized: "Save Again", bundle: .module, comment: "Writes a generated avatar again.")
  }
  static func generate(_ expression: AvatarExpression) -> String {
    let name = AvatarPresentation.name(expression)
    return String(localized: "Generate \(name)", bundle: .module)
  }
  static func generateAgain(_ expression: AvatarExpression) -> String {
    let name = AvatarPresentation.name(expression)
    return String(localized: "Generate \(name) again", bundle: .module)
  }

  // MARK: - Lines

  static func summary(count: Int, byteCount: Int64) -> String {
    let size = byteCount.formatted(.byteCount(style: .file).locale(.interface))
    return String(
      localized: "\(count) avatars · \(size)", bundle: .module,
      comment: "Above the list of avatars: how many, and their size on disk.")
  }
  static var shipped: String {
    String(localized: "Shipped with the application", bundle: .module)
  }
  static var cannotBeRead: String {
    String(localized: "This avatar cannot be read.", bundle: .module)
  }
  static func drawn(by agent: String, on date: String) -> String {
    String(
      localized: "Drawn by \(agent) · \(date)", bundle: .module,
      comment: "Where an avatar comes from: the agent that drew it, and when.")
  }
  static func imported(on date: String) -> String {
    String(
      localized: "Imported · \(date)", bundle: .module,
      comment: "Where an avatar comes from: an archive, and when it was made.")
  }
  static var newAvatar: String { String(localized: "New Avatar", bundle: .module) }
  static func failed(at date: String) -> String {
    String(
      localized: "Failed · \(date)", bundle: .module,
      comment: "A generation that failed, and when.")
  }
  static var notWritten: String { String(localized: "Not written to disk yet", bundle: .module) }
  static var saving: String {
    String(
      localized: "Saving…", bundle: .module, comment: "A generated avatar being written to disk.")
  }
  static func drawing(_ agent: String, since elapsed: String) -> String {
    String(
      localized: "\(agent) is drawing… \(elapsed)", bundle: .module,
      comment: "While an agent draws an avatar: the agent, then the time since it started.")
  }
  static func drawing(
    _ agent: String, again expression: AvatarExpression, since elapsed: String
  ) -> String {
    let name = AvatarPresentation.name(expression)
    return String(
      localized: "\(agent) is drawing “\(name)” again… \(elapsed)", bundle: .module,
      comment:
        "While an agent draws one expression again: the agent, the expression, the time since it started."
    )
  }
  static func agent(_ name: String, cannotDraw reason: String) -> String {
    String(
      localized: "\(name) — \(reason)", bundle: .module,
      comment: "An agent that cannot draw now, and why.")
  }
  static var goesOn: String {
    String(
      localized: "Usually one to two minutes. You can close Settings: the generation goes on.",
      bundle: .module)
  }

  // MARK: - Notes

  static var unreadableHelp: String {
    String(localized: "This avatar cannot be read: delete it, or import it again.", bundle: .module)
  }
  static func incompleteHelp(_ count: Int) -> String {
    String(
      localized: "This avatar lacks \(count) expressions: complete it to use it.", bundle: .module)
  }
  static func isMissing(_ expression: AvatarExpression) -> String {
    let name = AvatarPresentation.name(expression)
    return String(
      localized: "“\(name)” is missing: draw it with + before keeping this avatar.",
      bundle: .module)
  }
  static func areMissing(_ count: Int) -> String {
    String(
      localized: "\(count) expressions are missing: draw them with + before keeping this avatar.",
      bundle: .module)
  }
  static func ignored(_ count: Int) -> String {
    String(
      localized: "\(count) files of the archive were ignored: they are no expression's.",
      bundle: .module)
  }
  static func missing(_ count: Int) -> String {
    String(localized: "\(count) expressions missing", bundle: .module)
  }
  static var drawOneAgain: String { String(localized: "↻ to draw one again", bundle: .module) }

  // MARK: - Questions

  static func deletes(_ name: String) -> String {
    String(localized: "Delete “\(name)”?", bundle: .module)
  }
  static func discards(_ name: String) -> String {
    String(localized: "Discard “\(name)”?", bundle: .module)
  }
  static var delete: String { String(localized: "Delete", bundle: .module) }
  static var discard: String { String(localized: "Discard", bundle: .module) }
  static var drawingLost: String { String(localized: "What was drawn is lost.", bundle: .module) }
  static var panelGoesBack: String {
    String(
      localized:
        "The floating panel will go back to the default avatar. Export it first to keep it.",
      bundle: .module)
  }
  static var notRecovered: String {
    String(localized: "It cannot be recovered. Export it first to keep it.", bundle: .module)
  }
  static var removes: String { String(localized: "Remove this avatar?", bundle: .module) }
  static var drawsAllAgain: String {
    String(localized: "Draw everything again?", bundle: .module)
  }
  static var drawingReplaced: String {
    String(localized: "The current drawing will be replaced.", bundle: .module)
  }
  static var replacesDescription: String {
    String(localized: "Replace the description being written?", bundle: .module)
  }
  static var descriptionReplaced: String {
    String(
      localized: "The description of the failed generation takes the place of the one in the card.",
      bundle: .module)
  }
  static var replace: String { String(localized: "Replace", bundle: .module) }
}
