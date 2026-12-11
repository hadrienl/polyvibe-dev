/// Where the keyboard is, kept to be given back (#492): the Mac's first responder, its field
/// rather than the field editor that stands in for it. Given by `VibeUI` (`.appKit`); none by
/// default, where the keyboard is left where it goes.
public struct KeyboardFocus: Sendable {
  /// What holds the keyboard now, if anything.
  package let current: @MainActor () -> AnyObject?
  /// Gives the keyboard back to what held it.
  package let restore: @MainActor (AnyObject) -> Void

  package init(
    current: @escaping @MainActor () -> AnyObject?,
    restore: @escaping @MainActor (AnyObject) -> Void
  ) {
    self.current = current
    self.restore = restore
  }

  /// Nothing kept, nothing given back.
  public static let none = KeyboardFocus(current: { nil }, restore: { _ in })
}
