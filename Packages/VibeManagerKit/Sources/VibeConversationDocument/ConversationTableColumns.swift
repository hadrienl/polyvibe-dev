/// The columns of a table on Linux (#913), where the page is one text and lays no grid out itself.
public enum ConversationTableColumns {
  /// No column is narrower, however many there are.
  public static let minimum = 48

  /// The width of each column: its own words' when they all fit on a line, else the narrow ones keep
  /// theirs and the others share what is left, wrapping their words. Too many columns for the
  /// narrowest keep their words' too: the row then wraps as a line of text.
  ///
  /// - Parameters:
  ///   - natural: the widest cell of each column, on one line.
  ///   - available: the room for all of them, `spacing` between two included.
  public static func widths(natural: [Int], available: Int, spacing: Int) -> [Int] {
    let room = available - spacing * max(natural.count - 1, 0)
    guard natural.reduce(0, +) > room, room >= minimum * natural.count else { return natural }
    var widths = natural
    var open = Array(natural.indices)
    var left = room
    while !open.isEmpty {
      let share = max(left / open.count, minimum)
      let narrow = open.filter { natural[$0] <= share }
      guard !narrow.isEmpty else {
        for column in open { widths[column] = share }
        break
      }
      left -= narrow.reduce(0) { $0 + natural[$1] }
      open.removeAll { natural[$0] <= share }
    }
    return widths
  }
}
