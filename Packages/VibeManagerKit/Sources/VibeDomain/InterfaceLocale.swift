import Foundation

extension Locale {
  /// The locale the interface writes its dates, its lists and its figures in: the language of the
  /// texts around them, in the user's region.
  ///
  /// On the Mac it is the current one. On Windows and Linux, Foundation's current locale is English
  /// whatever the system's is, and a date left to it is in English in a French sentence (#946).
  public static var interface: Locale {
    #if canImport(Darwin)
      .current
    #else
      PortableLocalization.systemLocale
    #endif
  }
}

extension Date {
  /// This date in the words of the interface: `formatted(date:time:)`, which has no locale to
  /// give, in `Locale.interface`.
  public func interfaceText(
    date: FormatStyle.DateStyle, time: FormatStyle.TimeStyle
  ) -> String {
    formatted(FormatStyle(date: date, time: time, locale: .interface))
  }
}
