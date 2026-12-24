import Foundation
import VibeApplication

/// When an updater looks by itself (#515): as often as the settings say, which are read again each
/// time, so that a change of theirs or a computer that slept needs nothing more.
@MainActor
final class UpdateSchedule {
  private let now: () -> Date
  /// The last time it tried, whether or not the feed answered.
  private var attempt: Date?
  private var task: Task<Void, Never>?

  init(now: @escaping () -> Date = { Date() }) {
    self.now = now
  }

  /// - Parameter lastCheck: the last time the feed answered: a computer without a network has not
  ///   looked, and tries again an hour later.
  func isDue(_ settings: UpdateSettings, lastCheck: Date?) -> Bool {
    guard settings.automaticallyChecks else { return false }
    // A clock set back does not stop the checks until it has caught up.
    func isPast(_ date: Date?, by seconds: TimeInterval) -> Bool {
      date.map { abs(now().timeIntervalSince($0)) >= seconds } ?? true
    }
    return isPast(lastCheck, by: settings.interval.seconds) && isPast(attempt, by: 3_600)
  }

  func tried() { attempt = now() }

  func start(_ look: @escaping @MainActor () async -> Void) {
    guard task == nil else { return }
    task = Task {
      // The window first: nothing is looked for while the application opens.
      try? await Task.sleep(for: .seconds(5))
      while !Task.isCancelled {
        await look()
        try? await Task.sleep(for: .seconds(600))
      }
    }
  }
}
