import Foundation
import VibeApplication
import VibeDomain

/// Arranging the sidebar by dragging a row (#44), for a native list that says which line is dragged
/// and where it is held: the Mac's rules, which `AppModel` keeps — the manual order only, a session
/// inside its group, a child among its siblings, a folder's group among the groups.
extension SidebarPresentation {
  /// Whether a line can be picked up.
  public func canDrag(_ line: SidebarLineID) -> Bool {
    guard model.canReorder else { return false }
    switch line {
    case .session(let id): return (model.reorderingSubset(of: id)?.count ?? 0) > 1
    case .group(let key):
      return folderGroups.count > 1 && folderGroups.contains { $0.foldKey == key }
    default: return false
    }
  }

  /// Where `line` would land, held over the upper or the lower half (`after`) of `target`: its
  /// index among the others it is arranged with. `nil` where it cannot go, or where it already is.
  public func dropIndex(of line: SidebarLineID, on target: SidebarLineID, after: Bool) -> Int? {
    guard canDrag(line), line != target else { return nil }
    switch line {
    case .session(let id): return sessionIndex(of: id, on: target, after: after)
    case .group(let key): return groupIndex(of: key, on: target, after: after)
    default: return nil
    }
  }

  public func drop(_ line: SidebarLineID, on target: SidebarLineID, after: Bool) {
    guard let index = dropIndex(of: line, on: target, after: after) else { return }
    let model = model
    switch line {
    case .session(let id): Task { await model.move(id, toIndex: index) }
    case .group(let key):
      guard let group = folderGroups.first(where: { $0.foldKey == key }) else { return }
      Task { await model.moveGroup(group, toIndex: index) }
    default: break
    }
  }

  private func sessionIndex(of id: SessionID, on target: SidebarLineID, after: Bool) -> Int? {
    guard let subset = model.reorderingSubset(of: id),
      let current = subset.firstIndex(where: { $0.id == id })
    else { return nil }
    let others = subset.map(\.id).filter { $0 != id }
    let index: Int
    switch target {
    case .session(let over):
      if let position = others.firstIndex(of: over) {
        index = position + (after ? 1 : 0)
      } else if let parent = coordinator(of: over), let position = others.firstIndex(of: parent) {
        // Among a coordinator's children, which move with it: under them all.
        index = position + 1
      } else {
        return nil
      }
    case .doneChildren(let over):
      guard let position = others.firstIndex(of: over) else { return nil }
      index = position + 1
    case .group(let key):
      // Under its own group's header: first of the group. A child stays with its coordinator.
      guard after, coordinator(of: id) == nil,
        model.groups.contains(where: { group in
          group.foldKey == key && model.isExpanded(group) && group.sessions.contains { $0.id == id }
        })
      else { return nil }
      index = 0
    default: return nil
    }
    return index == current ? nil : index
  }

  private func groupIndex(of key: SessionFolderKey, on target: SidebarLineID, after: Bool) -> Int? {
    let groups = folderGroups
    guard let current = groups.firstIndex(where: { $0.foldKey == key }) else { return nil }
    let others = groups.map(\.foldKey).filter { $0 != key }
    let index: Int
    if case .group(let over) = target {
      if let position = others.firstIndex(of: over) {
        index = position + (after ? 1 : 0)
      } else {
        // The sessions with no folder stay last: above them, never below.
        guard !after else { return nil }
        index = others.count
      }
    } else {
      // Over a group's sessions: under that group.
      let id: SessionID
      switch target {
      case .session(let session), .doneChildren(let session): id = session
      default: return nil
      }
      guard let over = groups.first(where: { $0.sessions.contains { $0.id == id } })?.foldKey,
        let position = others.firstIndex(of: over)
      else { return nil }
      index = position + 1
    }
    return index == current ? nil : index
  }

  private var folderGroups: [SessionGroup] {
    model.sidebarMode == .byFolder ? model.groups.filter { $0.id != nil } : []
  }

  private func coordinator(of id: SessionID) -> SessionID? {
    model.sessions.first { $0.id == id }.flatMap { model.coordinator(of: $0)?.id }
  }
}
