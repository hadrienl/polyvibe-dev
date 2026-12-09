import Foundation
import VibePresentation

// Out of QuickOpenPresentation, which is in VibePresentation (#492): the bold of an attributed
// string is the views' own, and Foundation has it only on Apple's platforms.
extension QuickOpenPresentation {
  /// `text` with the words typed set in bold, wherever they are, without case or accents.
  static func highlighted(_ text: String, words: [String]) -> AttributedString {
    var attributed = AttributedString(text)
    let options: String.CompareOptions = [
      .caseInsensitive, .diacriticInsensitive, .widthInsensitive,
    ]
    for word in words where !word.isEmpty {
      var searchRange = text.startIndex..<text.endIndex
      while let found = text.range(of: word, options: options, range: searchRange) {
        if let lower = AttributedString.Index(found.lowerBound, within: attributed),
          let upper = AttributedString.Index(found.upperBound, within: attributed)
        {
          attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        guard found.upperBound < text.endIndex else { break }
        searchRange = found.upperBound..<text.endIndex
      }
    }
    return attributed
  }
}
