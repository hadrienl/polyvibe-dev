import Foundation
import VibeApplication

/// What the page of the avatars decides (#154), apart from the views and from its words: the same
/// on the Mac, whose view adds its own, and on Windows and Linux (#510).
public enum AvatarLibraryPresentation {
  /// What can be done to an avatar, and what can be done now.
  public struct Actions: Equatable, Sendable {
    public enum Action: CaseIterable, Sendable {
      case use, rename, duplicate, export, delete
    }

    public var offered: [Action]
    public var disabled: Set<Action>

    public init(offered: [Action], disabled: Set<Action>) {
      self.offered = offered
      self.disabled = disabled
    }

    public func contains(_ action: Action) -> Bool { offered.contains(action) }
    public func enabled(_ action: Action) -> Bool {
      contains(action) && !disabled.contains(action)
    }
  }

  /// The actions of an avatar's menu. The default one is used, duplicated and exported; a kept
  /// one also renamed and deleted; a draft only renamed and discarded — it is kept first.
  public static func actions(
    for entry: AvatarLibraryEntry, inUse: AvatarID, canCreate: Bool, canRename: Bool
  ) -> Actions {
    var offered: [Actions.Action] = []
    var disabled: Set<Actions.Action> = []
    if !entry.isDraft {
      offered.append(.use)
      if entry.id == inUse || entry.problem != nil { disabled.insert(.use) }
    }
    if entry.id != .default {
      offered.append(.rename)
      if !canRename { disabled.insert(.rename) }
    }
    if !entry.isDraft {
      offered.append(.duplicate)
      if !canCreate || entry.problem != nil { disabled.insert(.duplicate) }
      offered.append(.export)
      if entry.problem == .unreadable { disabled.insert(.export) }
    }
    if entry.id != .default { offered.append(.delete) }
    return Actions(offered: offered, disabled: disabled)
  }

  /// The generations the list shows as rows of their own: a new avatar under way, and those that
  /// failed or were not written. One that redraws an avatar is shown on that avatar's row.
  public static func listedJobs<Image>(
    _ jobs: [AvatarLibraryModel<Image>.Job]
  ) -> [AvatarLibraryModel<Image>.Job] {
    jobs.filter { !($0.isUnderWay && $0.avatar != nil) }
  }

  /// Whether the expressions of an avatar can be drawn again: a draft, or a kept avatar that says
  /// what it looks like, or lacks expressions. Never the default one, which has no description.
  public static func canRedraw(_ entry: AvatarLibraryEntry) -> Bool {
    guard entry.id != .default, entry.problem != .unreadable else { return false }
    if entry.isDraft { return true }
    if case .incomplete = entry.problem { return true }
    return !(entry.manifest?.description ?? "").isEmpty
  }

  /// The name an agent is shown under: the one it is registered with, else its identifier.
  @MainActor
  public static func agentName<Image>(
    _ provider: String, avatars: AvatarLibraryModel<Image>
  ) -> String {
    if let option = avatars.options.first(where: { $0.id.rawValue == provider }) {
      return option.descriptor.displayName
    }
    return provider.isEmpty ? "?" : provider.prefix(1).uppercased() + provider.dropFirst()
  }

  /// "0:42": the time a generation has taken.
  public static func elapsed(_ interval: TimeInterval) -> String {
    Duration.seconds(Int(max(interval, 0))).formatted(.time(pattern: .minuteSecond))
  }

  /// Whether taking a failed generation's description replaces another being written.
  public static func replacesDescription(_ current: String, with other: String) -> Bool {
    let written = current.trimmingCharacters(in: .whitespacesAndNewlines)
    return !written.isEmpty && written != other.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The first line of a description that says something.
  public static func firstLine(of description: String) -> String? {
    description.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
  }
}
