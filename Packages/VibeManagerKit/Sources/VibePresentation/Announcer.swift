import Foundation

/// How urgent an announcement is: high interrupts what the screen reader is saying; medium waits
/// its turn, for news that may come in bursts (#236); low, VoiceOver's lowest, has no caller yet.
public enum AnnouncementPriority: Sendable {
  case low
  case medium
  case high
}

/// Says something to the screen reader, now, without moving the focus.
@MainActor
public enum Announcer {
  /// What was last announced. For tests: an announcement leaves no other trace.
  public private(set) static var lastAnnouncement: String?
  /// What speaks: the platform's screen reader, installed by the application at launch (VoiceOver
  /// on the Mac), once. Without it, an announcement only leaves `lastAnnouncement`.
  public static var speak: (@MainActor (String, AnnouncementPriority) -> Void)?

  public static func announce(
    _ text: LocalizedStringResource, priority: AnnouncementPriority = .high
  ) {
    announce(String(localized: text), priority: priority)
  }

  public static func announce(_ text: String, priority: AnnouncementPriority = .high) {
    lastAnnouncement = text
    speak?(text, priority)
  }
}
