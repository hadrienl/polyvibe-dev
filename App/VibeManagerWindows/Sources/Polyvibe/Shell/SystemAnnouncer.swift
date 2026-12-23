#if os(Linux) || os(Windows)
  import Foundation
  import VibePresentation

  #if os(Windows)
    import SwiftCrossUI
    @_spi(WinRTInternal) import WinUI
    import WinUIBackend
    @_spi(WinRTInternal) import WindowsFoundation
  #else
    import CGtk
    import Gtk
  #endif

  /// Narrator and Orca, behind `Announcer` (#500), as `VoiceOverAnnouncer` is VoiceOver: a request
  /// that waits, a session moved, a dictation ready — what the Mac says without moving the focus.
  @MainActor
  enum SystemAnnouncer {
    #if os(Linux)
      private static weak var window: Gtk.Widget?

      static func install(on window: NativeWindow) {
        self.window = window
        Announcer.speak = { text, priority in
          guard let widget = SystemAnnouncer.window?.widgetPointer else { return }
          let native =
            switch priority {
            case .low: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_LOW
            case .medium: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_MEDIUM
            case .high: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH
            }
          gtk_accessible_announce(OpaquePointer(widget), text, native)
        }
      }
    #else
      /// In the window, without a size: UI Automation takes a notification from an element only.
      fileprivate static let element = AnnouncerElement()

      static func install(on _: NativeWindow) {
        Announcer.speak = { text, priority in
          guard let peer = element.announcingPeer() else { return }
          try? peer.raiseNotificationEvent(
            .other, priority == .high ? .importantMostRecent : .all, text, "PolyvibeAnnouncement")
        }
      }
    #endif
  }

  #if os(Windows)
    /// swift-winui projects no `FrameworkElementAutomationPeer` to ask for an element's peer: this
    /// one is the application's own, as the terminal's is (#744).
    private final class AnnouncerElement: WinUI.ContentControl {
      private var peer: WinUI.AutomationPeer?

      override init() {
        super.init()
        isTabStop = false
        width = 0
        height = 0
      }

      override func onCreateAutomationPeer() throws -> WinUI.AutomationPeer! { announcingPeer() }

      func announcingPeer() -> WinUI.AutomationPeer? {
        if let peer { return peer }
        let made = AnnouncerPeer()
        peer = made
        return made
      }
    }

    /// Of the raw view only: nothing for Narrator to stop on.
    private final class AnnouncerPeer: WinUI.AutomationPeer {
      override func getAutomationControlTypeCore() throws -> WinUI.AutomationControlType { .text }
      override func getClassNameCore() throws -> String { "PolyvibeAnnouncer" }
      override func getNameCore() throws -> String { "" }
      override func isContentElementCore() throws -> Bool { false }
      override func isControlElementCore() throws -> Bool { false }
      override func isKeyboardFocusableCore() throws -> Bool { false }
      override func isEnabledCore() throws -> Bool { true }
    }

    /// Where the element that announces is, in the window's views.
    struct AnnouncerView: WinUIElementRepresentable {
      func makeWinUIElement(context _: Context) -> WinUI.ContentControl { SystemAnnouncer.element }
      func updateWinUIElement(_: WinUI.ContentControl, context _: Context) {
        // It shows nothing.
      }
      func sizeThatFits(
        _: ProposedViewSize, winUIElement _: WinUI.ContentControl, context _: Context
      ) -> ViewSize { ViewSize(0, 0) }
    }
  #endif
#endif
