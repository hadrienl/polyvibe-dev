import Foundation

/// Where the system says it woke from sleep (#492): a notification center and the name it posts.
/// The Mac's is `NSWorkspace`'s, given by `VibeUI` (`.mac`).
public struct SystemWake {
  package let center: NotificationCenter
  package let name: Notification.Name

  package init(center: NotificationCenter, name: Notification.Name) {
    self.center = center
    self.name = name
  }
}
