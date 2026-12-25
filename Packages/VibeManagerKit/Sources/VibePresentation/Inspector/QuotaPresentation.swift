import Foundation
import VibeApplication

/// The words of the quotas (#599), apart from the views: what a test reads.
package enum QuotaPresentation {
  /// “5 hours”, “Week”, “Week · Fable”, “Gemini Models”.
  package static func name(of window: QuotaWindow, locale: Locale) -> String {
    switch window.kind {
    case .session:
      return String(
        localized: LocalizedStringResource(
          "Session", locale: locale, bundle: .module,
          comment: "A quota window: Claude Code's current five-hour session."))
    case .minutes(let minutes) where minutes > 0 && minutes % 60 == 0:
      let hours = minutes / 60
      return String(
        localized: LocalizedStringResource(
          "\(hours) hours", locale: locale, bundle: .module,
          comment: "A quota window of so many hours, such as Codex's five hours."))
    case .minutes(let minutes) where minutes <= 0:
      // A window whose CLI did not give its length: no “0 minutes”.
      return String(
        localized: LocalizedStringResource(
          "Usage limit", locale: locale, bundle: .module,
          comment: "A quota window whose length the agent's CLI did not give."))
    case .minutes(let minutes):
      return String(
        localized: LocalizedStringResource(
          "\(minutes) minutes", locale: locale, bundle: .module,
          comment: "A quota window of so many minutes."))
    case .weekly:
      return String(
        localized: LocalizedStringResource(
          "Week", locale: locale, bundle: .module,
          comment: "A quota window: the week, every model."))
    case .weeklyModel(let model):
      return String(
        localized: LocalizedStringResource(
          "Week · \(model)", locale: locale, bundle: .module,
          comment: "A quota window: the week of one model, named after the dot."))
    case .group(let name):
      return name
    }
  }

  /// The share shown, in the display chosen: “82 % used”, “18 % left”.
  package static func share(of window: QuotaWindow, display: QuotaModel.Display, locale: Locale)
    -> String
  {
    let value = display == .used ? window.usedFraction : 1 - window.usedFraction
    let percent = value.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    switch display {
    case .used:
      return String(
        localized: LocalizedStringResource(
          "\(percent) used", locale: locale, bundle: .module,
          comment: "The share of a quota window used, such as “82 % used”."))
    case .remaining:
      return String(
        localized: LocalizedStringResource(
          "\(percent) left", locale: locale, bundle: .module,
          comment: "The share of a quota window left, such as “18 % left”."))
    }
  }

  /// “resets 14:26”, the same day; “resets Fri 09:00” further; “reset since” once past.
  package static func reset(of window: QuotaWindow, now: Date, locale: Locale) -> String? {
    guard let resetsAt = window.resetsAt else { return nil }
    if resetsAt <= now {
      return String(
        localized: LocalizedStringResource(
          "reset since", locale: locale, bundle: .module,
          comment: "A quota window that came back since it was read: its share no longer holds."))
    }
    let style: Date.FormatStyle =
      resetsAt.timeIntervalSince(now) < 20 * 3_600
      ? Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
      : Date.FormatStyle().weekday(.abbreviated).hour().minute().locale(locale)
    let date = resetsAt.formatted(style)
    return String(
      localized: LocalizedStringResource(
        "resets \(date)", locale: locale, bundle: .module,
        comment: "When a quota window comes back, such as “resets 14:26” or “resets Fri 09:00”."))
  }

  /// “just now”, “8 min ago”: how old the figures are.
  package static func age(of date: Date, now: Date, locale: Locale) -> String {
    if now.timeIntervalSince(date) < 60 {
      return String(
        localized: LocalizedStringResource(
          "just now", locale: locale, bundle: .module,
          comment: "Quota figures read less than a minute ago."))
    }
    return RelativeTime.short(date, now: now, locale: locale)
  }

  /// Why an account has no figure.
  package static func unavailable(_ reason: QuotaUnavailability, locale: Locale) -> String {
    switch reason {
    case .notReportedByAgent:
      return String(
        localized: LocalizedStringResource(
          "This account has no quota to tell", locale: locale, bundle: .module,
          comment: "An account without a quota: one on an API key, for instance."))
    case .notInstalled:
      return String(
        localized: LocalizedStringResource(
          "Its command-line tool cannot run", locale: locale, bundle: .module,
          comment: "An account's quota cannot be read: its CLI is missing or cannot run."))
    case .signedOut:
      return String(
        localized: LocalizedStringResource(
          "Signed out: sign in to read its quota", locale: locale, bundle: .module,
          comment: "An account's quota cannot be read: its CLI is signed out."))
    case .unrecognized:
      return String(
        localized: LocalizedStringResource(
          "Its answer is not in a format this version reads", locale: locale, bundle: .module,
          comment: "An account's quota cannot be read: its CLI answered in an unknown format."))
    case .failed:
      return String(
        localized: LocalizedStringResource(
          "Its command-line tool did not answer", locale: locale, bundle: .module,
          comment: "An account's quota cannot be read: its CLI failed or took too long."))
    case .temporarilyUnavailable:
      return String(
        localized: LocalizedStringResource(
          "Its usage cannot be read for now", locale: locale, bundle: .module,
          comment:
            "An account's quota cannot be read: its provider refuses for now, as when asked too often."
        ))
    case .trackingOff:
      return String(
        localized: LocalizedStringResource(
          "Usage tracking is off", locale: locale, bundle: .module,
          comment: "Quotas are not read: usage tracking is off in Settings."))
    }
  }

  /// “Codex, 5 hours, 82 % used, resets 14:26”: a window whole, for VoiceOver.
  package static func spoken(
    _ window: QuotaWindow, account: String, display: QuotaModel.Display, now: Date,
    locale: Locale
  ) -> String {
    let reset = reset(of: window, now: now, locale: locale)
    let parts =
      [account, name(of: window, locale: locale)]
      + (window.hasReset(at: now) ? [] : [share(of: window, display: display, locale: locale)])
      + [reset].compactMap { $0 }
    return parts.joined(separator: ", ")
  }
}

/// “8 min ago”, “8 min. ago”: a moment said from now.
enum RelativeTime {
  static func short(_ date: Date, now: Date, locale: Locale) -> String {
    #if canImport(Darwin)
      let formatter = RelativeDateTimeFormatter()
      formatter.locale = locale
      formatter.unitsStyle = .short
      return formatter.localizedString(for: date, relativeTo: now)
    #else
      // The Foundation of Windows and Linux only has the format style, which counts from the
      // system's clock (#498).
      let shifted = Date().addingTimeInterval(date.timeIntervalSince(now))
      return shifted.formatted(
        Date.RelativeFormatStyle(
          presentation: .numeric, unitsStyle: .abbreviated, locale: locale))
    #endif
  }
}
