/// The text of a paste, as a terminal is given it.
public enum PastedText {
  /// `text` without its control characters, but for its line breaks and tabs, kept as they are.
  public static func cleaned(_ text: String) -> String {
    let kept = text.unicodeScalars.filter { scalar in
      switch scalar {
      case "\n", "\r", "\t": true
      default: scalar.properties.generalCategory != .control
      }
    }
    return String(String.UnicodeScalarView(kept))
  }
}
