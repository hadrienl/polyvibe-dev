import Testing

@testable import VibeTerminalScreen

/// A plain click on a link waits on the view's own scheduler where the main loop does not run the
/// main actor's tasks — GTK's on Linux (#503).
@MainActor
@Suite("Link clicks on a scheduler of the view's (#503)")
struct TerminalLinkClicksScheduleTests {
  private final class Scheduler {
    var waits: [(Duration, @MainActor () -> Void)] = []
  }

  private func clicks(_ scheduler: Scheduler) -> TerminalLinkClicks {
    let clicks = TerminalLinkClicks()
    clicks.interval = { .milliseconds(400) }
    clicks.schedule = { delay, work in scheduler.waits.append((delay, work)) }
    return clicks
  }

  @Test("A plain click opens once the interval scheduled has passed")
  func opensAfterTheInterval() {
    let scheduler = Scheduler()
    let clicks = clicks(scheduler)
    var opened = 0
    clicks.linkClicked(clickCount: 1, command: false) { opened += 1 }
    #expect(opened == 0)
    #expect(clicks.isWaiting)
    #expect(scheduler.waits.first?.0 == .milliseconds(400))
    scheduler.waits.first?.1()
    #expect(opened == 1)
    #expect(!clicks.isWaiting)
  }

  @Test("The next press outdates the wait: a double click selects, it does not open")
  func pressCancels() {
    let scheduler = Scheduler()
    let clicks = clicks(scheduler)
    var opened = 0
    clicks.linkClicked(clickCount: 1, command: false) { opened += 1 }
    clicks.pointerDown()
    scheduler.waits.first?.1()
    #expect(opened == 0)
    #expect(!clicks.isWaiting)
  }

  @Test("The platform's modifier opens at once, with nothing scheduled")
  func modifierOpensAtOnce() {
    let scheduler = Scheduler()
    let clicks = clicks(scheduler)
    var opened = 0
    clicks.linkClicked(clickCount: 1, command: true) { opened += 1 }
    #expect(opened == 1)
    #expect(scheduler.waits.isEmpty)
  }
}
