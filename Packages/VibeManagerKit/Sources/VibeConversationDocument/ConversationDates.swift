import Foundation

/// The dates of the conversation on Windows and Linux (#913), in the words of the Mac's
/// `MessageTime` and `DaySeparator` (#458).
public enum ConversationDates {
  /// Outside Apple's platforms, Foundation's current locale is English whatever the system's is:
  /// the dates are written in the language of the texts around them, as the user's region does.
  public static var locale: Locale {
    #if canImport(Darwin)
      .current
    #else
      PortableLocalization.systemLocale
    #endif
  }

  /// The hour a message was sent.
  public static func time(_ date: Date, locale: Locale = ConversationDates.locale) -> String {
    date.formatted(.dateTime.hour().minute().locale(locale))
  }

  /// « Thursday, October 30, 2026 at 09:14:32 », as the locale writes it.
  public static func fullDate(_ date: Date, locale: Locale = ConversationDates.locale) -> String {
    date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: locale))
  }

  /// Above the first message of a day: « Today », « Yesterday » or the date.
  public static func day(
    _ day: Date, now: Date, calendar: Calendar, locale: Locale = ConversationDates.locale
  ) -> String {
    if calendar.isDate(day, inSameDayAs: now) {
      return String(localized: "Today", bundle: .module)
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(day, inSameDayAs: yesterday)
    {
      return String(localized: "Yesterday", bundle: .module)
    }
    var style = Date.FormatStyle(date: .complete, time: .omitted, locale: locale)
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return day.formatted(style)
  }
}
