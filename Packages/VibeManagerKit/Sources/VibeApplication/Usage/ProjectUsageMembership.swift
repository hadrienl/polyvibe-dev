import Foundation
import VibeDomain

/// The sessions charged to a folder, independently of the sidebar's search, folds and archives.
public struct ProjectUsageMembership: Equatable, Sendable {
  public var ids: Set<SessionID>
  public var uncertain: Set<SessionID>

  public init(ids: Set<SessionID> = [], uncertain: Set<SessionID> = []) {
    self.ids = ids
    self.uncertain = uncertain
  }

  /// Paths have already been resolved off the main thread, including external worktrees.
  public static func resolve(
    folder: SessionFolderKey, sessions: [WorkSession], resolution: SessionFolderResolution
  ) -> Self {
    let index = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let root = SessionFolderKey.lexical(folder.path).path
    var result = Self()
    for session in sessions {
      var owner = session
      var seen: Set<SessionID> = [session.id]
      var uncertain = false
      while let parent = owner.coordination?.coordinatorID {
        guard seen.insert(parent).inserted, let next = index[parent] else {
          owner = session
          uncertain = true
          break
        }
        owner = next
      }
      guard let path = SessionFolderKey.primaryPath(of: owner) else { continue }
      let key = resolution.keys[path] ?? .provisional(path)
      guard key.path == root || key.path.hasPrefix(root == "/" ? "/" : root + "/") else {
        continue
      }
      result.ids.insert(session.id)
      if uncertain { result.uncertain.insert(session.id) }
    }
    return result
  }
}
