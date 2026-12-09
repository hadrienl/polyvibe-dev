import Foundation
import VibeApplication

/// What a summary sheet says of notes it had to leave out.
package enum NotesInSummary {
  /// "Notes left out: too long for the summary (18 KB)." — or `nil` when the notes are in it, or
  /// there are none. The agent will not read them, and the user can still paste what matters.
  package static func leftOut(notes: String?, brief: SessionContextBrief?) -> String? {
    guard let brief, let notes else { return nil }
    let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !brief.includedSections.contains(.notes) else { return nil }
    return String(
      localized: """
        Notes left out: too long for the summary (\(SessionNotesError.size(trimmed.utf8.count))). \
        Paste what matters into the summary above.
        """,
      bundle: .module, comment: "A size, formatted: “18 KB”.")
  }
}
