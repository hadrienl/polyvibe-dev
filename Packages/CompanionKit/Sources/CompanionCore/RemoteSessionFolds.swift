import Foundation

/// What the user folded away in the phone's list of a Mac's sessions (#709): its folders, by
/// path, the coordinators whose children are put away and those whose done children show, by
/// session. Kept in the phone's defaults for each Mac, whose paths and sessions are its own, as
/// the Mac keeps its folded folders in its layout.
public struct RemoteSessionFolds: Codable, Equatable, Sendable {
  /// The folders folded away, by path.
  public var folders: Set<String>
  /// The coordinators whose children are folded away.
  public var coordinators: Set<String>
  /// The coordinators whose done children show.
  public var shownDone: Set<String>

  public init(
    folders: Set<String> = [], coordinators: Set<String> = [], shownDone: Set<String> = []
  ) {
    self.folders = folders
    self.coordinators = coordinators
    self.shownDone = shownDone
  }

  public var isEmpty: Bool { folders.isEmpty && coordinators.isEmpty && shownDone.isEmpty }

  /// Without the folders and sessions `sessions` no longer lists, for the sets not to grow without
  /// end. `sessions` must be the whole list this Mac sent, as `RemoteListOwner` tells. An empty one
  /// drops nothing all the same: a Mac still starting may send one before it read its sessions,
  /// and one without sessions has nothing folded to keep small.
  public func pruned(to sessions: [RemoteSession]) -> RemoteSessionFolds {
    guard !sessions.isEmpty else { return self }
    let paths = Set(sessions.map(\.folderPath))
    let ids = Set(sessions.map(\.id))
    return RemoteSessionFolds(
      folders: folders.intersection(paths), coordinators: coordinators.intersection(ids),
      shownDone: shownDone.intersection(ids))
  }

  // MARK: - Defaults

  static func key(macID: String) -> String { "remoteSessionFolds." + macID }

  /// What was folded on this Mac's list, nothing for a Mac never seen or a value unread.
  public static func load(macID: String, from defaults: UserDefaults) -> RemoteSessionFolds {
    guard let data = defaults.data(forKey: key(macID: macID)),
      let folds = try? JSONDecoder().decode(RemoteSessionFolds.self, from: data)
    else { return RemoteSessionFolds() }
    return folds
  }

  /// Nothing folded leaves no key behind.
  public func save(macID: String, to defaults: UserDefaults) {
    guard !isEmpty, let data = try? JSONEncoder().encode(self) else {
      Self.forget(macID: macID, in: defaults)
      return
    }
    defaults.set(data, forKey: Self.key(macID: macID))
  }

  /// The Mac left the list (#521): what was folded on it goes too.
  public static func forget(macID: String, in defaults: UserDefaults) {
    defaults.removeObject(forKey: key(macID: macID))
  }
}
