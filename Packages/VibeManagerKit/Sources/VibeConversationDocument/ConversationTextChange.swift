/// What changed between two pages of blocks, as one replacement: the blocks kept at the start and
/// at the end stay where they are in the view, and only those between are written again (#495).
///
/// A message being written changes the last block, an answer arriving adds one at the end, the
/// earlier messages add some at the start, a click folds one block: each is a replacement of a few
/// blocks, so the view rewrites a few lines and keeps the rest — and where the reader is.
public struct ConversationTextChange: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Blocks were added or changed at the end only: a view following the end follows them.
    case end
    /// Blocks were added at the start only: the view keeps the text read where it was.
    case start
    /// Anything else: a block folded or unfolded, a setting that folds blocks.
    case middle
    /// Another conversation shown, or the first: whatever the view showed and wherever its reader
    /// was, it opens on the end of the new one.
    case replaced
    /// Blocks were added under those read, of a page that stops before the end of the
    /// conversation: the reader stays where they are.
    case later
    /// Another part of the same conversation (#903): the view is told where to go next.
    case jumped
  }

  /// The blocks of the old page replaced, by index.
  public let range: Range<Int>
  /// What replaces them.
  public let blocks: [ConversationTextBlock]
  public let kind: Kind

  public init(range: Range<Int>, blocks: [ConversationTextBlock], kind: Kind) {
    self.range = range
    self.blocks = blocks
    self.kind = kind
  }

  /// Whether the text of `old`, the page it applies to, stays as it is written: only bookmarks, or
  /// whether a command can be run, change beside it. All the bookmarks do at once as the overview is
  /// shown or hidden (#903).
  public func keepsText(of old: [ConversationTextBlock]) -> Bool {
    guard !blocks.isEmpty, blocks.count == range.count, old.indices.contains(range.upperBound - 1)
    else { return false }
    return zip(old[range], blocks).allSatisfy {
      // A block that gets a button to run its command, or loses it, is laid out again.
      $0.id == $1.id && $0.paragraphs == $1.paragraphs && ($0.canRun == nil) == ($1.canRun == nil)
    }
  }

  /// The replacement that turns `old` into `new`; `nil` when they are the same.
  public static func between(_ old: [ConversationTextBlock], _ new: [ConversationTextBlock])
    -> ConversationTextChange?
  {
    var prefix = 0
    while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
    if prefix == old.count, prefix == new.count { return nil }
    var suffix = 0
    while suffix < old.count - prefix, suffix < new.count - prefix,
      old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
    {
      suffix += 1
    }
    let range = prefix..<(old.count - suffix)
    let blocks = Array(new[prefix..<(new.count - suffix)])
    let kind: Kind
    if suffix == 0 {
      kind = .end
    } else if prefix == 0, range.isEmpty {
      kind = .start
    } else {
      kind = .middle
    }
    return ConversationTextChange(range: range, blocks: blocks, kind: kind)
  }
}
