/// The buttons of a row on Windows and Linux, on as many lines as they need (#508). A page wider
/// than its window at its narrowest makes SwiftCrossUI and GTK lay each other out without end, and
/// a line of buttons does not fold by itself.
extension SettingsRow {
  /// What a line may take, in points: less than the settings window has beside its sidebar.
  static let widestLine = 520

  public struct ButtonLine: Identifiable {
    public let buttons: [SettingsButton]
    public var id: String { buttons.map(\.id).joined(separator: " ") }
  }

  public var buttonLines: [ButtonLine] {
    var lines: [[SettingsButton]] = []
    var width = 0
    for button in buttons {
      let added = Self.estimatedWidth(of: button.title.string) + 10
      if width + added > Self.widestLine || lines.isEmpty {
        lines.append([])
        width = 0
      }
      lines[lines.count - 1].append(button)
      width += added
    }
    return lines.map(ButtonLine.init(buttons:))
  }

  /// `name`, cut so that a button or a menu showing it stays on one line.
  public static func fitted(_ name: String) -> String {
    guard estimatedWidth(of: name) > 300 else { return name }
    var kept = name
    while !kept.isEmpty, estimatedWidth(of: kept) > 290 { kept.removeLast() }
    return kept + "…"
  }

  /// A control's width with `text` on one line, on the wide side: no font is measured here. Chinese,
  /// Japanese and Korean characters are twice as wide as the others.
  static func estimatedWidth(of text: String) -> Int {
    text.unicodeScalars.reduce(34) { $0 + ($1.value >= 0x1100 && $1.value < 0xFB00 ? 16 : 9) }
  }
}
