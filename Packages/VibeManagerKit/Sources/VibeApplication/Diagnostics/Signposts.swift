#if canImport(os)
  import os

  /// Intervals for Instruments, under `eu.hadrien.VibeManager`, category `perf`. They cost nothing
  /// while nothing records them, so they stay in every build.
  public enum Signposts {
    public static let signposter = OSSignposter(
      subsystem: "eu.hadrien.VibeManager", category: "perf")

    /// Runs `body` inside an interval named `name`.
    public static func interval<Result>(
      _ name: StaticString,
      _ body: () async throws -> Result
    ) async rethrows -> Result {
      let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
      defer { signposter.endInterval(name, state) }
      return try await body()
    }

    /// Runs `body` inside an interval named `name`, synchronously.
    public static func interval<Result>(
      _ name: StaticString,
      _ body: () throws -> Result
    ) rethrows -> Result {
      try signposter.withIntervalSignpost(name, id: signposter.makeSignpostID(), around: body)
    }

    /// An interval that ends somewhere else than where it began.
    public static func begin(_ name: StaticString) -> OSSignpostIntervalState {
      signposter.beginInterval(name, id: signposter.makeSignpostID())
    }

    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
      signposter.endInterval(name, state)
    }

    /// A moment rather than an interval, for Instruments.
    public static func event(_ name: StaticString) {
      signposter.emitEvent(name)
    }
  }
#else
  /// Outside Apple's platforms (#484) there is no Instruments to record an interval: each runs its
  /// body, and nothing else.
  public enum Signposts {
    /// Where an interval began, which says nothing here.
    public struct IntervalState: Sendable {
      fileprivate init() {
        // Nothing is recorded.
      }
    }

    /// Runs `body`.
    public static func interval<Result>(
      _ name: StaticString,
      _ body: () async throws -> Result
    ) async rethrows -> Result {
      try await body()
    }

    /// Runs `body`, synchronously.
    public static func interval<Result>(
      _ name: StaticString,
      _ body: () throws -> Result
    ) rethrows -> Result {
      try body()
    }

    public static func begin(_ name: StaticString) -> IntervalState {
      IntervalState()
    }

    public static func end(_ name: StaticString, _ state: IntervalState) {
      // Nothing began.
    }

    public static func event(_ name: StaticString) {
      // Nothing records it.
    }
  }
#endif
