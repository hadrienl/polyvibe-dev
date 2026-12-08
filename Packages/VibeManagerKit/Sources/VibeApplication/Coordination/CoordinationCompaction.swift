import Foundation
import VibeDomain

/// Implemented by the providers whose CLI compacts its conversation on a command typed into its
/// prompt, and keeps what it is told to (#690): Claude Code's `/compact`.
public protocol AgentCompacting: Sendable {
  /// What to type so that the conversation is compacted, keeping `focus`.
  func compactCommand(keeping focus: String) -> String
}

/// When the application compacts a coordinator's conversation itself (#690).
///
/// Every event a coordinator is told costs it a turn that reads its whole context again, and one
/// told after the provider let go of its cache writes that context anew, at twice the price. A
/// coordinator lives for days and its context only grows: compacted at the right moments, each
/// later turn is cheaper. Pure: what the context is, and what waits, is given.
public enum CoordinationCompaction {
  public enum Trigger: String, Hashable, Sendable {
    /// At rest for a while, before the provider lets go of its cache: what is compacted now is
    /// read from the cache, and what is written anew later is short.
    case idle
    /// Events wait to be told to a large context: compacted first, told after.
    case delivery
  }

  public struct Limits: Hashable, Sendable {
    /// The context from which a coordinator at rest is compacted, in tokens. Some 60 000 are left
    /// after a compaction — the instructions, the tools, the summary —, and it costs what a
    /// hundred thousand read tokens do: below this, it takes more than it spares.
    public var idleThreshold = 120_000
    /// The context from which a coordinator is compacted before it is told anything.
    public var deliveryThreshold = 150_000
    /// How long after its last answer a coordinator at rest is compacted.
    public var idleDelay: TimeInterval = 45 * 60
    /// How long the provider keeps a conversation cached after its last answer: an hour for
    /// Claude Code's own sessions. Past it, compacting at rest reads nothing from the cache.
    public var cacheLifetime: TimeInterval = 60 * 60
    /// No two compactions closer than this, whoever asked for the first.
    public var minimumInterval: TimeInterval = 10 * 60
    /// How long a compaction is waited for before what waits is told anyway.
    public var timeout: TimeInterval = 5 * 60

    public init() {}
  }

  /// A compaction the application asked for, until the CLI wrote that it is done.
  public struct Run: Hashable, Sendable {
    public let since: Date
    public let trigger: Trigger
    public let tokensBefore: Int

    public init(since: Date, trigger: Trigger, tokensBefore: Int) {
      self.since = since
      self.trigger = trigger
      self.tokensBefore = tokensBefore
    }
  }

  /// The context a coordinator holds now, `nil` when nothing tells it: unread, or compacted since
  /// its last answer — the figure is then the context before, until it answers again.
  public static func knownTokens(of context: ContextWindowUsage?) -> Int? {
    guard let context else { return nil }
    if let compaction = context.lastCompaction?.date, compaction >= context.measuredAt { return nil }
    return context.usedTokens
  }

  /// Whether to compact a coordinator now, and why. Never without its context — the tracking of
  /// usage is off, or it has not answered yet —, nor twice in a row.
  ///
  /// - Parameters:
  ///   - context: the coordinator's context, as its last answer measured it.
  ///   - eventsDue: something waits to be told to it now.
  ///   - expectsEvents: a child of its runs, or it asked for a wake-up: it will be told something.
  ///   - lastAttempt: when the application last asked it to compact.
  public static func trigger(
    context: ContextWindowUsage?, eventsDue: Bool, expectsEvents: Bool, lastAttempt: Date?,
    now: Date, limits: Limits = Limits()
  ) -> Trigger? {
    guard let context else { return nil }
    if let compaction = context.lastCompaction?.date {
      // Compacted since its last answer: the figure is the context before, not what is left.
      guard compaction < context.measuredAt else { return nil }
      guard now.timeIntervalSince(compaction) >= limits.minimumInterval else { return nil }
    }
    if let lastAttempt, now.timeIntervalSince(lastAttempt) < limits.minimumInterval { return nil }
    if eventsDue {
      return context.usedTokens >= limits.deliveryThreshold ? .delivery : nil
    }
    let rest = now.timeIntervalSince(context.measuredAt)
    guard expectsEvents, context.usedTokens >= limits.idleThreshold,
      rest >= limits.idleDelay, rest < limits.cacheLifetime
    else { return nil }
    return .idle
  }

  /// What became of a compaction asked for.
  public enum Outcome: Hashable, Sendable {
    case running
    /// The CLI wrote it compacted its conversation.
    case done
    /// Not seen done in time: what waits is told anyway.
    case timedOut
  }

  public static func outcome(
    of run: Run, context: ContextWindowUsage?, now: Date, limits: Limits = Limits()
  ) -> Outcome {
    if let compaction = context?.lastCompaction?.date, compaction >= run.since { return .done }
    return now.timeIntervalSince(run.since) >= limits.timeout ? .timedOut : .running
  }
}

extension CoordinationCompaction.Trigger: DiagnosticTokenConvertible {}
