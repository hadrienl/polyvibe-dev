import Foundation

/// When a quota comes back, by the words Claude Code says it with: in `/usage` (#599), and in the
/// refusal a turn ends on — “You've hit your 5-hour limit · resets 8:40pm (Europe/Paris)”.
public enum QuotaResetText {
  /// A reset said without its day this little before `now` is the one just past, not tomorrow's:
  /// a turn can be refused as its limit lifts.
  static let justPast: TimeInterval = 10 * 60

  /// The reset a refusal at a limit says; `nil` when it says none.
  public static func reset(inRefusal text: String, at now: Date) -> Date? {
    for line in text.split(whereSeparator: \.isNewline) {
      guard let match = line.firstMatch(of: #/·\s*resets\s+(?<when>.{1,80})$/#) else { continue }
      if let date = date(String(match.when), now: now, tolerance: justPast) { return date }
    }
    return nil
  }

  /// `Nov 22 at 11:09pm (Europe/Paris)`, or `11:09pm (Europe/Paris)` for today: the next such
  /// moment from `now`, less `tolerance`, in the zone named.
  public static func date(_ text: String, now: Date, tolerance: TimeInterval = 0) -> Date? {
    var text = text.trimmingCharacters(in: .whitespaces)
    var zone = TimeZone.current
    if text.hasSuffix(")"), let open = text.lastIndex(of: "(") {
      let name = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
      if let named = TimeZone(identifier: name) { zone = named }
      text = text[..<open].trimmingCharacters(in: .whitespaces)
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    // What the text leaves out — the minutes of `4am` — is zero, not that of now.
    formatter.defaultDate = calendar.startOfDay(for: now)
    for format in ["MMM d 'at' h:mma", "MMM d 'at' ha", "MMM d", "h:mma", "ha"] {
      formatter.dateFormat = format
      guard let parsed = formatter.date(from: text) else { continue }
      // What the text leaves out — the year, or the day — is the one that makes it the next such
      // moment: a refusal just past midnight may say a reset of the day before.
      if format.hasPrefix("MMM") {
        var parts = calendar.dateComponents([.month, .day, .hour, .minute], from: parsed)
        let year = calendar.component(.year, from: now)
        let years = (year - 1...year + 1).compactMap { year -> Date? in
          parts.year = year
          return calendar.date(from: parts)
        }
        return years.first { $0 >= now.addingTimeInterval(-86_400) } ?? parsed
      }
      let time = calendar.dateComponents([.hour, .minute], from: parsed)
      let days = (-1...1).compactMap { offset in
        calendar.date(byAdding: .day, value: offset, to: now).flatMap {
          calendar.date(
            bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: $0)
        }
      }
      return days.first { $0 >= now.addingTimeInterval(-tolerance) } ?? parsed
    }
    return nil
  }
}
