import Foundation
import VibeMarkdown
import VibePresentation

extension NotesPane {
  /// The notes of the application of Windows and Linux (#498): the links are found as the
  /// conversation finds them (#495), `http://` and `https://` at the start of a word. The Mac's
  /// data detector, which their Foundation lacks, also finds bare domains and mail addresses.
  public static func desktop(model: AppModel) -> NotesPane {
    NotesPane(model: model) { MarkdownDocument.addressRanges(in: $0) }
  }
}
