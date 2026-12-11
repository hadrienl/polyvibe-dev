import AppKit
import VibePresentation

/// VoiceOver, behind `Announcer`.
@MainActor
public enum VoiceOverAnnouncer {
  /// The floating panel, while it is on screen (#41): what speaks when the application is not the
  /// active one, and has no window in front.
  static weak var floatingElement: NSWindow?

  /// Makes `Announcer` speak through VoiceOver. Called once, at launch.
  public static func install() {
    Announcer.speak = { text, priority in post(text, priority: priority) }
  }

  static func post(_ text: String, priority: AnnouncementPriority) {
    let floating = NSApp?.isActive == false ? floatingElement : nil
    let element: Any = floating ?? NSApp?.keyWindow ?? NSApp?.mainWindow ?? NSApp as Any
    NSAccessibility.post(
      element: element,
      notification: .announcementRequested,
      userInfo: [
        .announcement: text,
        .priority: NSAccessibilityPriorityLevel(priority).rawValue,
      ]
    )
  }
}

extension NSAccessibilityPriorityLevel {
  init(_ priority: AnnouncementPriority) {
    switch priority {
    case .low: self = .low
    case .medium: self = .medium
    case .high: self = .high
    }
  }
}
