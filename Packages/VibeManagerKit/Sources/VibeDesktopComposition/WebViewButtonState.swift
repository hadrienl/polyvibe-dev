import Foundation
import VibePresentation

/// The button that shows and hides the web view (#918), in Windows' title bar and GNOME's header
/// bar, as the Mac's toolbar has it: read from the model, so that it follows the menu, the shortcut
/// and the agents.
public struct WebViewButtonState: Equatable, Sendable {
  public static let shortcut = DesktopShortcut.option("b")

  /// The web view is open, though the session may be in front of it in a window too narrow for
  /// both.
  public let isOpen: Bool
  public let isEnabled: Bool

  @MainActor
  public init(_ model: AppModel) {
    isOpen = model.isWebViewOpen
    isEnabled = model.isWebViewAvailable
  }

  /// What a press does, and the button's name.
  public var title: String { Self.title(isOpen: isOpen) }

  public var tooltip: String { "\(title) (\(Self.shortcut.description))" }

  /// The state said by a screen reader after the name.
  public var spokenState: String {
    isOpen
      ? String(localized: "Shown", bundle: .module, comment: "The web view is shown.")
      : String(localized: "Hidden", bundle: .module, comment: "The web view is hidden.")
  }

  static func title(isOpen: Bool) -> String {
    isOpen
      ? String(localized: "Hide Web View", bundle: .module)
      : String(localized: "Show Web View", bundle: .module)
  }
}
