import Foundation

/// What the application model asks of the platform's application, rather than of AppKit (#492):
/// each platform gives its own, the Mac's in `VibeUI`.
public struct AppModelPlatform: Sendable {
  /// Brings the application forward.
  package let activate: @MainActor () -> Void
  /// Shows an error the user should see, in the application's own way.
  package let presentError: @MainActor (any Error) -> Void
  /// The notifications of the application coming to the front and leaving it (#417).
  package let didBecomeActive: Notification.Name
  package let willResignActive: Notification.Name
  /// Undoes — or redoes, when asked — the typing of a text being edited where the keyboard is, if
  /// it is in one: whether it was.
  package let undoTextEditing: @MainActor (_ redo: Bool) -> Bool

  package init(
    activate: @escaping @MainActor () -> Void,
    presentError: @escaping @MainActor (any Error) -> Void,
    didBecomeActive: Notification.Name,
    willResignActive: Notification.Name,
    undoTextEditing: @escaping @MainActor (_ redo: Bool) -> Bool
  ) {
    self.activate = activate
    self.presentError = presentError
    self.didBecomeActive = didBecomeActive
    self.willResignActive = willResignActive
    self.undoTextEditing = undoTextEditing
  }
}
