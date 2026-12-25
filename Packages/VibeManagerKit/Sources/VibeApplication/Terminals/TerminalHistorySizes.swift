/// The size a terminal took at a place in its output (#853).
public struct TerminalHistorySize: Hashable, Codable, Sendable {
  /// Where in the stream: how many bytes the terminal had delivered before it.
  public let offset: Int
  public let size: TerminalSize

  public init(offset: Int, size: TerminalSize) {
    self.offset = offset
    self.size = size
  }
}

/// A history fed at the sizes it was written for (#853).
///
/// A shell draws its prompt again when its terminal changes width, going up as many lines as the
/// prompt took at the width before. Fed at one width, that history goes up over a line of output
/// and erases it: each part is fed at its own size, as it was live.
public enum TerminalHistorySizes {
  /// A part of a history, and the size it was written for: `nil` when nothing says so.
  public struct Part: Equatable, Sendable {
    public let size: TerminalSize?
    public let bytes: ArraySlice<UInt8>
  }

  /// The most changes of size kept or followed: each has the screen laid out again, and what a
  /// program prints could ask for as many as it likes.
  public static let maximumCount = 64

  /// `ESC ] 7853 ; columns ; rows BEL`: a control string of no terminal's, which a version of the
  /// application that does not know it shows nothing of.
  private static let prefix = Array("\u{1B}]7853;".utf8)
  private static let end: UInt8 = 0x07
  /// Beyond any screen: read from a file, a size is not taken at its word.
  private static let maximumColumns = 1_000
  private static let maximumRows = 500

  /// The parts of `history` that follow `offset`, up to `last` when there is one.
  public static func parts(
    of history: TerminalHistorySnapshot, after offset: Int, through last: Int? = nil
  ) -> [Part] {
    let start = min(max(offset, history.startOffset), history.endOffset)
    let end = min(max(last ?? history.endOffset, start), history.endOffset)
    var parts: [Part] = []
    var size: TerminalSize?
    var place = start
    for change in history.sizes where change.offset < end {
      if change.offset > place {
        parts.append(Part(size: size, bytes: bytes(of: history, from: place, to: change.offset)))
        place = change.offset
      }
      size = change.size
    }
    parts.append(Part(size: size, bytes: bytes(of: history, from: place, to: end)))
    return parts
  }

  private static func bytes(
    of history: TerminalHistorySnapshot, from start: Int, to end: Int
  ) -> ArraySlice<UInt8> {
    history.bytes[(start - history.startOffset)..<(end - history.startOffset)]
  }

  /// `history` as one run of bytes, its sizes written in it: what a side terminal's file holds.
  public static func marked(_ history: TerminalHistorySnapshot) -> [UInt8] {
    parts(of: history, after: history.startOffset).reduce(into: []) { marked, part in
      if let size = part.size { marked += mark(of: size) }
      marked += part.bytes
    }
  }

  private static func mark(of size: TerminalSize) -> [UInt8] {
    prefix + Array("\(size.columns);\(size.rows)".utf8) + [end]
  }

  /// The last `limit` bytes of what `marked` wrote, starting with the size they were written for:
  /// its mark may be among those let go of.
  public static func trimmed(marked bytes: [UInt8], to limit: Int) -> [UInt8] {
    guard bytes.count > limit else { return bytes }
    var start = bytes.count - max(0, limit - longestMark)
    var size: TerminalSize?
    var place = 0
    while place < start, let escape = bytes[place..<start].firstIndex(of: 0x1B) {
      guard let (next, after) = mark(in: bytes[...], at: escape) else {
        place = escape + 1
        continue
      }
      size = next
      place = after
      // Never from the middle of a mark.
      start = max(start, after)
    }
    guard let size else { return Array(bytes.suffix(limit)) }
    return mark(of: size) + bytes[start...]
  }

  private static let longestMark = prefix.count + 10

  /// The parts of bytes `marked` wrote, the marks taken out. Those a version before this one wrote
  /// are a single part, of no size. A size nothing follows is an empty part.
  public static func parts(ofMarked bytes: ArraySlice<UInt8>) -> [Part] {
    var parts: [Part] = []
    var size: TerminalSize?
    var start = bytes.startIndex
    var place = bytes.startIndex
    while let escape = bytes[place...].firstIndex(of: 0x1B) {
      guard let (next, after) = mark(in: bytes, at: escape) else {
        place = escape + 1
        continue
      }
      if start < escape { parts.append(Part(size: size, bytes: bytes[start..<escape])) }
      size = next
      start = after
      place = after
    }
    if start < bytes.endIndex || size != nil {
      parts.append(Part(size: size, bytes: bytes[start...]))
    }
    let excess = parts.count - maximumCount
    guard excess > 0 else { return parts }
    return parts.enumerated().map { index, part in
      index < excess ? Part(size: nil, bytes: part.bytes) : part
    }
  }

  /// The size a mark at `start` gives, and the place after it.
  private static func mark(
    in bytes: ArraySlice<UInt8>, at start: Int
  ) -> (size: TerminalSize, after: Int)? {
    let rest = bytes[start...]
    guard rest.starts(with: prefix) else { return nil }
    let body = rest.dropFirst(prefix.count)
    // Two numbers of four digits at most.
    guard let end = body.prefix(10).firstIndex(of: end) else { return nil }
    let numbers = String(decoding: body[..<end], as: UTF8.self)
      .split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
    guard numbers.count == 2, let columns = numbers[0], let rows = numbers[1],
      (1...maximumColumns).contains(columns), (1...maximumRows).contains(rows)
    else { return nil }
    return (TerminalSize(columns: columns, rows: rows), end + 1)
  }
}
