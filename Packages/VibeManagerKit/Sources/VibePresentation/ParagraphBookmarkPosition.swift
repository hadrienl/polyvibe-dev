import Foundation

/// Where a paragraph of a bookmarked message is drawn (#492: the model keeps them, the layout of
/// `VibeConversationUI` measures them).
package struct ParagraphBookmarkPosition: Equatable {
  package var unit: Int
  package var top: Double
  package var height: Double

  package init(unit: Int, top: Double, height: Double) {
    self.unit = unit
    self.top = top
    self.height = height
  }
}
