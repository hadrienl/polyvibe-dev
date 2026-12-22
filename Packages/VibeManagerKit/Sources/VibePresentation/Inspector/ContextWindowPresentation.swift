import Foundation
import VibeApplication

/// The words of how much of its window a conversation fills (#407), apart from the views that show
/// them: SwiftUI's on the Mac, the native ones of Windows and Linux (#498).
package struct ContextWindowPresentation {
  /// The CLI that reported the context, for its source.
  package var agentName: String?
  package var locale: Locale

  package init(agentName: String?, locale: Locale = .current) {
    self.agentName = agentName
    self.locale = locale
  }

  /// Beyond it, the bar changes hue. Not orange: it says an agent waits for the user (ADR 0024).
  package static let almostFullPercent = 80

  package static var title: LocalizedStringResource {
    LocalizedStringResource(
      "Context", bundle: .module, comment: "A model's context window, in tokens.")
  }

  /// Under the bar: when the agent compacts the conversation on its own.
  package func compaction(at threshold: Int, isAlmostFull: Bool) -> String {
    isAlmostFull
      ? String(
        localized: LocalizedStringResource(
          "Automatic compaction soon", locale: locale, bundle: .module,
          comment: "The conversation nears the size at which its agent compacts it."))
      : String(
        localized: LocalizedStringResource(
          "Compacted automatically at \(UsagePresentation.tokens(threshold))",
          locale: locale, bundle: .module,
          comment: "The size at which the agent compacts the conversation: “167 k”."))
  }

  package var unknownWindow: String {
    String(
      localized: LocalizedStringResource(
        "Window size unknown for this model", locale: locale, bundle: .module,
        comment: "Why the context shows no share: the agent does not say its window."))
  }

  package func reason(_ reason: ContextWindowUnavailability) -> String {
    switch reason {
    case .trackingOff: UsagePresentation.unavailable(.trackingOff, locale: locale)
    case .notReportedByAgent: UsagePresentation.unavailable(.notReportedByAgent, locale: locale)
    case .noResponseYet:
      String(
        localized: LocalizedStringResource(
          "No answer read yet", locale: locale, bundle: .module,
          comment: "Why the context is unknown: the conversation has not answered yet."))
    }
  }

  package func source(_ usage: ContextWindowUsage) -> String {
    if usage.isEstimate, let window = usage.windowSize, let threshold = usage.compactionThreshold {
      let name = usage.model ?? agentName ?? "—"
      return String(
        localized: LocalizedStringResource(
          "Estimate: a window of \(UsagePresentation.tokens(window)) for \(name), compacted automatically at \(UsagePresentation.tokens(threshold))",
          locale: locale, bundle: .module,
          comment: "How the context share was deduced: window size, model or agent, threshold."
        ))
    }
    return switch usage.source {
    case .declaredByEndpoint(let name):
      String(
        localized: LocalizedStringResource(
          "Window size declared by the endpoint “\(name)”", locale: locale, bundle: .module,
          comment: "Where the context window comes from: an endpoint's name."))
    case .reportedByCLI, nil:
      String(
        localized: LocalizedStringResource(
          "Reported by \(agentName ?? "—")", locale: locale, bundle: .module,
          comment: "Where the context comes from: an agent's name, such as Codex."))
    }
  }

  package func compacted(_ compaction: ContextWindowUsage.Compaction, now usage: ContextWindowUsage)
    -> String
  {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.unitsStyle = .short
    let when = formatter.localizedString(for: compaction.date, relativeTo: Date())
    if let before = compaction.tokensBefore, usage.measuredAt > compaction.date {
      let from = UsagePresentation.tokens(before)
      let to = UsagePresentation.tokens(usage.usedTokens)
      return String(
        localized: LocalizedStringResource(
          "Compacted \(when) (\(from) → \(to))", locale: locale, bundle: .module,
          comment: "When the conversation was compacted, then its context before and after."))
    }
    return String(
      localized: LocalizedStringResource(
        "Compacted \(when)", locale: locale, bundle: .module,
        comment: "When the conversation was compacted, such as “12 min ago”."))
  }

  /// “92,000 tokens of 167,000 before compaction, 55%”: the figures whole, for VoiceOver.
  package func spoken(_ usage: ContextWindowUsage) -> String {
    let used = usage.usedTokens.formatted(.number.locale(locale))
    if let threshold = usage.compactionThreshold, let percent = usage.percentUsed {
      let size = threshold.formatted(.number.locale(locale))
      return String(
        localized: LocalizedStringResource(
          "\(used) tokens of \(size) before compaction, \(percent)%", locale: locale,
          bundle: .module,
          comment: "The context, read by VoiceOver: tokens used, compaction size, share used."))
    }
    return String(
      localized: LocalizedStringResource(
        "\(used) tokens", locale: locale, bundle: .module,
        comment: "The context, read by VoiceOver: a number of tokens."))
  }
}
