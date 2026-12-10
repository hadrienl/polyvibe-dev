#if canImport(AppKit)
  import AppKit
#endif

/// When a click on a link in a terminal opens it (#186).
///
/// SwiftTerm asks to open a link on every release without a drag over it — the second release of
/// a double click too, after that click has selected the word. A double click must select, not
/// open: a plain click therefore waits for the double-click interval, and the next press cancels
/// it. ⌘-click, which cannot be the start of a double click that selects, opens at once; Ctrl-click
/// on Windows and Linux, as their terminals have it (#503).
@MainActor
public final class TerminalLinkClicks {
  package enum Decision: Equatable {
    case open
    case wait
    case ignore
  }

  package static func decide(clickCount: Int, command: Bool) -> Decision {
    if clickCount > 1 { return .ignore }
    return command ? .open : .wait
  }

  /// Read at each click: the user can change it in System Settings while the app runs. Windows and
  /// Linux views set the system's own (`GetDoubleClickTime`, `gtk-double-click-time`).
  public var interval: () -> Duration = { TerminalLinkClicks.systemInterval() }
  /// Runs work after a delay on the main thread, for a view whose main loop does not run the main
  /// actor's tasks — GTK's on Linux, which never drains Dispatch's main queue (#503). Nil: a task.
  public var schedule: ((Duration, @escaping @MainActor () -> Void) -> Void)?

  private let sleep: @Sendable (Duration) async throws -> Void
  private var pending: Task<Void, Never>?
  /// The scheduled wait's number, when `schedule` runs it: a later press or click outdates it.
  private var scheduled: Int?
  private var generation = 0

  #if canImport(AppKit)
    package static func systemInterval() -> Duration { .seconds(NSEvent.doubleClickInterval) }
  #else
    /// Windows' default, until the view reads the system's.
    package static func systemInterval() -> Duration { .milliseconds(500) }
  #endif

  public convenience init() {
    self.init(sleep: { try await Task.sleep(for: $0) })
  }

  package init(
    sleep: @escaping @Sendable (Duration) async throws -> Void
  ) {
    self.sleep = sleep
  }

  package var isWaiting: Bool { pending != nil || scheduled != nil }

  public func linkClicked(
    clickCount: Int, command: Bool, open: @escaping @MainActor @Sendable () -> Void
  ) {
    cancel()
    switch Self.decide(clickCount: clickCount, command: command) {
    case .open:
      open()
    case .ignore:
      break
    case .wait:
      let delay = interval()
      if let schedule {
        generation += 1
        let number = generation
        scheduled = number
        schedule(delay) { [weak self] in
          guard let self, self.scheduled == number else { return }
          self.scheduled = nil
          open()
        }
        return
      }
      pending = Task { [weak self, sleep] in
        do { try await sleep(delay) } catch { return }
        guard !Task.isCancelled else { return }
        self?.pending = nil
        open()
      }
    }
  }

  /// A press: the start of a double click, or of anything else, and not the click that waited.
  public func pointerDown() {
    cancel()
  }

  private func cancel() {
    pending?.cancel()
    pending = nil
    scheduled = nil
  }
}
