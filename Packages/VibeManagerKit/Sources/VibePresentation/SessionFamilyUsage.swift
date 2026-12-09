import VibeApplication
import VibeDomain

/// A coordinator's usage together with every session under it (#606): its own children, closed,
/// done or archived ones included, and theirs in turn.
package struct SessionFamilyUsage: Equatable {
  package struct Child: Identifiable, Equatable {
    package let id: SessionID
    package let name: String
    /// 1 for the coordinator's own child, 2 for a child's child.
    package let depth: Int
    /// `nil` while nothing was read for it.
    package let figures: SessionUsage?

    // The memberwise initialiser, for the views' previews and tests in VibeUI (#492).
    package init(id: SessionID, name: String, depth: Int, figures: SessionUsage?) {
      self.id = id
      self.name = name
      self.depth = depth
      self.figures = figures
    }
  }

  /// The coordinator's figures and those of every session under it, added up.
  package let total: SessionUsage
  /// Each session under it, followed by its own.
  package let children: [Child]

  // The memberwise initialiser, for the views' previews and tests in VibeUI (#492).
  package init(total: SessionUsage, children: [Child]) {
    self.total = total
    self.children = children
  }
}
