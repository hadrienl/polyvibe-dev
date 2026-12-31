import Foundation
import VibeApplication
import VibeDomain

/// What the header says of a state. Pure, so every wording is tested without a view.
package struct NotesStatePresentation: Equatable {
  /// `nil` when there is nothing to say: loading, or never written.
  package let title: LocalizedStringResource?
  package let help: String?
  package let accessibilityLabel: String
  package let isFailure: Bool
  package let isUnreadable: Bool

  package init(state: NotesSaveState, showsSaving: Bool) {
    var help: String?
    var isFailure = false
    var isUnreadable = false
    switch state {
    case .loading:
      title = nil
      accessibilityLabel = String(localized: "Loading notes", bundle: .module)
    case .saved(nil):
      // Never written: there is nothing to report as saved.
      title = nil
      accessibilityLabel = String(localized: "No notes yet", bundle: .module)
    case .saved(let date?):
      title = Self.saved
      help = String(
        localized: "Saved at \(Self.time(date))", bundle: .module,
        comment: "When the notes were last saved: a time of day.")
      accessibilityLabel = String(localized: "Notes saved", bundle: .module)
    case .edited:
      title = Self.edited
      help = String(localized: "Saved a moment after you stop typing", bundle: .module)
      accessibilityLabel = String(localized: "Notes edited, not yet saved", bundle: .module)
    case .saving:
      title =
        showsSaving
        ? LocalizedStringResource(
          "Saving…", bundle: .module, comment: "The state of a session's notes.")
        : Self.edited
      accessibilityLabel = String(localized: "Saving notes", bundle: .module)
    case .failed(let error, _):
      title = LocalizedStringResource(
        "Not saved", bundle: .module, comment: "The state of a session's notes.")
      accessibilityLabel = Self.notSaved(error)
      isFailure = true
    case .unreadable(let reason):
      title = LocalizedStringResource(
        "Unreadable", bundle: .module, comment: "The state of a session's notes.")
      accessibilityLabel = String(
        localized: "Notes unreadable: \(reason)", bundle: .module,
        comment: "Why the notes could not be read.")
      isUnreadable = true
    }
    self.help = help
    self.isFailure = isFailure
    self.isUnreadable = isUnreadable
  }

  /// What VoiceOver announces on a change of state, if anything: every save would be noise.
  package static func announcement(from previous: NotesSaveState, to state: NotesSaveState)
    -> String?
  {
    switch (previous, state) {
    case (.failed, .failed):
      return nil
    case (_, .failed(let error, _)):
      return notSaved(error)
    case (.failed, .saved):
      return String(localized: "Notes saved", bundle: .module)
    default:
      return nil
    }
  }

  package static func sentence(_ error: SessionNotesError) -> String {
    switch error {
    case .cannotWrite(let reason), .unreadable(let reason):
      return reason
    }
  }

  private static var saved: LocalizedStringResource {
    LocalizedStringResource("Saved", bundle: .module, comment: "The state of a session's notes.")
  }

  private static var edited: LocalizedStringResource {
    LocalizedStringResource(
      "Edited", bundle: .module, comment: "The state of a session's notes: changed, not saved yet.")
  }

  private static func notSaved(_ error: SessionNotesError) -> String {
    String(
      localized: "Notes not saved: \(sentence(error))", bundle: .module,
      comment: "Why the notes could not be saved.")
  }

  package static func time(_ date: Date) -> String {
    date.interfaceText(date: .omitted, time: .shortened)
  }
}
