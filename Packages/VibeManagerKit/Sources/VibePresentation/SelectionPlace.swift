import Foundation

/// A place in the conversation's text: a block of the conversation, one of the segments its
/// message is drawn by, in reading order, and an offset in that segment's text.
package struct SelectionPlace: Equatable {
  package var block: String
  package var segment: Int
  package var offset: Int

  package init(block: String, segment: Int, offset: Int) {
    self.block = block
    self.segment = segment
    self.offset = offset
  }
}
