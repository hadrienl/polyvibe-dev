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

      /// Without the accessibility bus, GTK gives the window its test context, the only one that has
      /// no announcement, and calls it all the same: any announcement ended the application.
      private static func canAnnounce(_ widget: WidgetPointer) -> Bool {
        guard let context = gtk_accessible_get_at_context(OpaquePointer(widget)) else {
          return false
        }
        let instance = UnsafeMutableRawPointer(context)
        defer { g_object_unref(instance) }
        let name = g_type_name_from_instance(instance.assumingMemoryBound(to: GTypeInstance.self))
        return name.map { String(cString: $0) } != "GtkTestATContext"
      }

      static func install(on window: NativeWindow) {
        self.window = window
        Announcer.speak = { text, priority in
          guard let widget = SystemAnnouncer.window?.widgetPointer else { return }
          guard SystemAnnouncer.canAnnounce(widget) else { return }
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
      /// In the window, without a size: UI Automation takes a notification from an element only. An
      /// empty text, whose automation peer is XAML's own: a peer of the application's knows nothing
      /// of its neighbours, and a client's walk of the window ended on it.
      fileprivate static let element: WinUI.TextBlock = {
        let block = WinUI.TextBlock()
        block.width = 0
        block.height = 0
        WinUI.AutomationProperties.setAccessibilityView(block, .raw)
        return block
      }()

      static func install(on _: NativeWindow) {
        Announcer.speak = { text, priority in
          // swift-winui projects no `FrameworkElementAutomationPeer` to ask for the element's peer.
          guard let peer = try? element.onCreateAutomationPeer() else { return }
          try? peer.raiseNotificationEvent(
            .other, priority == .high ? .importantMostRecent : .all, text, "PolyvibeAnnouncement")
        }
      }
    #endif
  }

  #if os(Windows)
    /// Where the element that announces is, in the window's views.
    struct AnnouncerView: WinUIElementRepresentable {
      func makeWinUIElement(context _: Context) -> WinUI.TextBlock { SystemAnnouncer.element }
      func updateWinUIElement(_: WinUI.TextBlock, context _: Context) {
        // It shows nothing.
      }
      func sizeThatFits(
        _: ProposedViewSize, winUIElement _: WinUI.TextBlock, context _: Context
      ) -> ViewSize { ViewSize(0, 0) }
    }
  #endif
#endif
