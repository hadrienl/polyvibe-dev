import AppKit
import SwiftUI
import VibeDomain

/// The colour of a task status (#80), the views': its words and its symbol are in
/// `VibePresentation`. Orange is left out on purpose: it already means "the agent waits for you"
/// (#45), and a column in orange would read as a column of sessions asking for an answer.
extension SessionTaskStatus {
  /// Solid enough to carry white text in both appearances: the swipe buttons are filled with it.
  public var tint: Color {
    Color(nsColor: nsTint)
  }

  var nsTint: NSColor {
    switch self {
    case .todo:
      // Slate rather than grey, so that To Do is not mistaken for Archived.
      return NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? NSColor(srgbRed: 0.49, green: 0.53, blue: 0.60, alpha: 1)
          : NSColor(srgbRed: 0.42, green: 0.46, blue: 0.53, alpha: 1)
      }
    case .doing: return .systemBlue
    case .waiting: return .systemPurple
    case .done:
      // The system green is too light under white text in the light appearance.
      return NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? NSColor(srgbRed: 0.14, green: 0.57, blue: 0.25, alpha: 1)
          : NSColor(srgbRed: 0.12, green: 0.54, blue: 0.23, alpha: 1)
      }
    case .archived: return .systemGray
    }
  }
}
