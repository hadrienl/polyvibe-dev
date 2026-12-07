#if !canImport(Darwin)
  /// Puts arguments in the placeholders of a translated text, as `String(format:)` does with the
  /// ones a catalog uses: `%@`, `%lld`, `%d`… in order, `%2$@` by position, and `%%` for `%`.
  ///
  /// The arguments are already rendered — a number formatted in the user's locale — so each
  /// placeholder only says where its argument goes. A placeholder with no argument left is kept
  /// as it is written.
  enum FormatString {
    static func format(_ pattern: String, _ arguments: [String]) -> String {
      var result = ""
      var next = 0
      var index = pattern.startIndex
      while index < pattern.endIndex {
        let character = pattern[index]
        guard character == "%", let placeholder = placeholder(in: pattern, at: index) else {
          result.append(character)
          index = pattern.index(after: index)
          continue
        }
        switch placeholder.position {
        case .percent:
          result.append("%")
        case .next:
          if next < arguments.count {
            result += arguments[next]
          } else {
            result += pattern[index..<placeholder.end]
          }
          next += 1
        case .at(let position):
          if position >= 1, position <= arguments.count {
            result += arguments[position - 1]
          } else {
            result += pattern[index..<placeholder.end]
          }
        }
        index = placeholder.end
      }
      return result
    }

    private enum Position {
      case percent
      case next
      /// Counted from 1, as `%1$@` writes it.
      case at(Int)
    }

    private static let flags: Set<Character> = ["-", "+", " ", "#", "0", "'"]
    private static let lengths: Set<Character> = ["h", "l", "q", "z", "t", "j", "L"]
    private static let conversions: Set<Character> = [
      "@", "d", "D", "i", "u", "U", "x", "X", "o", "O", "f", "F", "e", "E", "g", "G", "c", "C",
      "s", "S", "p", "a", "A",
    ]

    /// The placeholder starting with the `%` at `start`, and where it ends; `nil` when what follows
    /// is not one.
    private static func placeholder(
      in pattern: String, at start: String.Index
    ) -> (position: Position, end: String.Index)? {
      var index = pattern.index(after: start)
      guard index < pattern.endIndex else { return nil }
      if pattern[index] == "%" { return (.percent, pattern.index(after: index)) }

      var position = Position.next
      var digits = ""
      var scan = index
      while scan < pattern.endIndex, pattern[scan].isASCII, pattern[scan].isNumber {
        digits.append(pattern[scan])
        scan = pattern.index(after: scan)
      }
      if !digits.isEmpty, scan < pattern.endIndex, pattern[scan] == "$", let number = Int(digits) {
        position = .at(number)
        index = pattern.index(after: scan)
      }

      func skip(while matches: (Character) -> Bool) {
        while index < pattern.endIndex, matches(pattern[index]) {
          index = pattern.index(after: index)
        }
      }
      skip { flags.contains($0) }
      skip { $0.isASCII && $0.isNumber }
      if index < pattern.endIndex, pattern[index] == "." {
        index = pattern.index(after: index)
        skip { $0.isASCII && $0.isNumber }
      }
      skip { lengths.contains($0) }
      guard index < pattern.endIndex, conversions.contains(pattern[index]) else { return nil }
      return (position, pattern.index(after: index))
    }
  }
#endif
