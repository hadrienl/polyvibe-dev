import VibeDomain

/// The conversation theme chosen in the Change Theme popover (#274): shown in the session's
/// conversation while it is open, written when it closes, dropped by Escape.
public struct SessionThemeEditing: Hashable, Sendable {
  public let editing: SessionIdentityEditing
  /// The session's theme when the popover opened.
  public let original: String?
  /// The card chosen, `nil` following the settings.
  public var current: String?

  public init(editing: SessionIdentityEditing, original: String?) {
    self.editing = editing
    self.original = original
    current = original
  }

  public var hasChanges: Bool { current != original }
}
