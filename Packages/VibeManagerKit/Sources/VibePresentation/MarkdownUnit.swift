import Foundation

/// A semantic paragraph, code line or whole table, in the continuous text's coordinates.
package struct MarkdownUnit: Equatable {
  package var index: Int
  package var segment: Int
  package var range: NSRange
  package var text: String

  package init(index: Int, segment: Int, range: NSRange, text: String) {
    self.index = index
    self.segment = segment
    self.range = range
    self.text = text
  }
}
