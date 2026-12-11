import AppKit
import VibePresentation

extension SystemWake {
  /// The Mac waking from sleep, as `NSWorkspace` says it.
  @MainActor public static var mac: SystemWake {
    SystemWake(
      center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.didWakeNotification)
  }
}
