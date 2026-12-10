import AppKit
import VibePresentation

/// The notes of a session on the Mac (#492): the text storage the editor shows, in the style of
/// the notes, with their links found in the paragraphs each change touches.
@MainActor
final class AppKitNotesText: NotesText {
  let storage = NSTextStorage()

  var string: String { storage.string }

  func setString(_ string: String) {
    storage.setAttributedString(
      NSAttributedString(string: string, attributes: NotesStyle.attributes))
    NotesLinks.apply(to: storage, around: NSRange(location: 0, length: storage.length))
  }

  func insert(_ string: String, at location: Int) {
    storage.replaceCharacters(
      in: NSRange(location: location, length: 0),
      with: NSAttributedString(string: string, attributes: NotesStyle.attributes))
    NotesLinks.apply(
      to: storage, around: NSRange(location: location, length: (string as NSString).length))
  }

  func deleteCharacters(in range: NSRange) {
    storage.replaceCharacters(in: range, with: "")
  }
}

extension NotesDocument {
  /// The text storage the editor shows: on the Mac, a document's notes are always one.
  var storage: NSTextStorage {
    guard let text = content as? AppKitNotesText else {
      preconditionFailure("The notes of the Mac are held by AppKitNotesText.")
    }
    return text.storage
  }
}

/// How notes look in the editor.
enum NotesStyle {
  static var font: NSFont { NSFont.preferredFont(forTextStyle: .callout) }

  static var attributes: [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: NSColor.textColor]
  }
}

extension NotesLinks {
  /// The links of `text`, as ranges in its UTF-16 view.
  static func links(in text: String) -> [(range: NSRange, url: URL)] {
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    else { return [] }
    let whole = NSRange(location: 0, length: (text as NSString).length)
    return detector.matches(in: text, range: whole).compactMap { match in
      guard let url = match.url, isAllowed(url) else { return nil }
      return (match.range, url)
    }
  }

  /// Finds the links again in the paragraphs `range` touches.
  static func apply(to storage: NSTextStorage, around range: NSRange) {
    let string = storage.string as NSString
    let location = min(range.location, string.length)
    let length = min(range.length, string.length - location)
    let paragraphs = string.paragraphRange(for: NSRange(location: location, length: length))
    storage.beginEditing()
    storage.removeAttribute(.link, range: paragraphs)
    for link in links(in: string.substring(with: paragraphs)) {
      storage.addAttribute(
        .link, value: link.url,
        range: NSRange(
          location: paragraphs.location + link.range.location, length: link.range.length))
    }
    storage.endEditing()
  }
}
