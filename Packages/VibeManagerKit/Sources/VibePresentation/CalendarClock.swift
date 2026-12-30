import Foundation
import Observation

/// Today and the calendar the conversation reads its days in, read again at midnight and when the
/// time zone changes (#458): a separator says « Today » for today only, and the days are cut at
/// the midnights of where the user is.
@MainActor
@Observable
public final class CalendarClock {
  public static let shared = CalendarClock()

  public private(set) var now: Date
  public private(set) var calendar: Calendar
  @ObservationIgnored private let currentDate: @Sendable () -> Date
  @ObservationIgnored private let currentCalendar: @Sendable () -> Calendar
  @ObservationIgnored private var timeZoneChanges: [TimeZoneChange] = []

  package init(
    center: NotificationCenter = .default, now: @escaping @Sendable () -> Date = { .now },
    calendar: @escaping @Sendable () -> Calendar = CalendarClock.systemCalendar
  ) {
    currentDate = now
    currentCalendar = calendar
    self.now = now()
    self.calendar = calendar()
    // Posted on any thread: read again on the main actor.
    for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
      center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        Task { @MainActor in self?.refresh() }
      }
    }
    #if !canImport(Darwin)
      // Nothing posts them there (#913).
      Task { @MainActor [weak self] in
        while let wait = self?.untilNextLook {
          try? await Task.sleep(for: .seconds(wait))
          self?.lookAgain()
        }
      }
    #endif
  }

  /// The user's calendar, in the time zone the system has now: outside Apple's platforms, Foundation
  /// keeps the one it read first until it is told to forget it (#913).
  @Sendable package nonisolated static func systemCalendar() -> Calendar {
    #if canImport(Darwin)
      return .current
    #else
      NSTimeZone.resetSystemTimeZone()
      var calendar = Calendar.current
      calendar.timeZone = .current
      return calendar
    #endif
  }

  /// Until midnight, or ten minutes: the computer may sleep, or its clock be set, meanwhile.
  package var untilNextLook: Double {
    let date = currentDate()
    let midnight = calendar.dateInterval(of: .day, for: date)?.end ?? date
    return min(max(midnight.timeIntervalSince(date) + 1, 1), 600)
  }

  /// Reads the clock again if the day or the calendar is another: every separator reads it.
  package func lookAgain() {
    let calendar = currentCalendar()
    guard calendar != self.calendar || !calendar.isDate(currentDate(), inSameDayAs: now) else {
      return
    }
    refresh()
  }

  /// Runs `action` on `owner` after the time zone changed, `calendar` already in the new one,
  /// for as long as `owner` lives: a conversation closed leaves nothing behind.
  func onTimeZoneChange<Owner: AnyObject>(
    of owner: Owner, _ action: @escaping @MainActor (Owner) -> Void
  ) {
    timeZoneChanges.removeAll { $0.owner == nil }
    timeZoneChanges.append(
      TimeZoneChange(owner: owner) { [weak owner] in owner.map(action) })
  }

  /// The actions waiting for a change of time zone, their owners alive or not.
  package var timeZoneChangeCount: Int { timeZoneChanges.count }

  private struct TimeZoneChange {
    weak var owner: AnyObject?
    let action: @MainActor () -> Void
  }

  private func refresh() {
    now = currentDate()
    let calendar = currentCalendar()
    guard calendar != self.calendar else { return }
    let zoneChanged = calendar.timeZone != self.calendar.timeZone
    self.calendar = calendar
    if zoneChanged {
      timeZoneChanges.removeAll { $0.owner == nil }
      timeZoneChanges.forEach { $0.action() }
    }
  }
}
