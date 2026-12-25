import Foundation
import VibeDomain
import VibeApplication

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
  /// What the system says of a symbol of the catalogue it is not given a name for: macOS's
  /// accessibility description of an SF Symbol.
  package let describeSymbol: @MainActor (String) -> String
  /// The project icons of the badges, read from the store as the platform's images.
  package let makeIcons: @MainActor ((any SessionIconStore)?) -> any SessionIconInserting
  /// Where the keyboard is, given back when Open Quickly closes unanswered.
  package let keyboardFocus: KeyboardFocus
  /// Whether Open Quickly's list draws the web view's tabs (#810). Where it does not, none is
  /// searched and no page is read for it.
  package let quickOpenShowsTabs: Bool
  /// Whether the system draws a symbol of the catalogue: the pickers offer only those.
  package let isSymbolDrawable: @MainActor @Sendable (String) -> Bool
  /// The sessions' notes, kept in the store, with the platform's text and its file manager.
  package let makeNotes:
    @MainActor (any SessionNotesStore, (@Sendable (SessionID) -> URL)?) -> NotesModel
  /// What the agent last said in a conversation, as plain text: what Read Last Output reads.
  package let lastAgentMessage: @MainActor (ConversationModel) -> String?

  package init(
    activate: @escaping @MainActor () -> Void,
    presentError: @escaping @MainActor (any Error) -> Void,
    didBecomeActive: Notification.Name,
    willResignActive: Notification.Name,
    undoTextEditing: @escaping @MainActor (_ redo: Bool) -> Bool,
    describeSymbol: @escaping @MainActor (String) -> String,
    makeIcons: @escaping @MainActor ((any SessionIconStore)?) -> any SessionIconInserting,
    keyboardFocus: KeyboardFocus,
    quickOpenShowsTabs: Bool,
    isSymbolDrawable: @escaping @MainActor @Sendable (String) -> Bool,
    makeNotes:
      @escaping @MainActor (any SessionNotesStore, (@Sendable (SessionID) -> URL)?) -> NotesModel,
    lastAgentMessage: @escaping @MainActor (ConversationModel) -> String?
  ) {
    self.activate = activate
    self.presentError = presentError
    self.didBecomeActive = didBecomeActive
    self.willResignActive = willResignActive
    self.undoTextEditing = undoTextEditing
    self.describeSymbol = describeSymbol
    self.makeIcons = makeIcons
    self.keyboardFocus = keyboardFocus
    self.quickOpenShowsTabs = quickOpenShowsTabs
    self.isSymbolDrawable = isSymbolDrawable
    self.makeNotes = makeNotes
    self.lastAgentMessage = lastAgentMessage
  }
}
