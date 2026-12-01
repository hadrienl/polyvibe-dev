import AppKit
import SwiftUI
import VibeApplication
import VibeConversationUI
import VibeDomain

/// The usage of a session, from the figures alone: what the popover of the status bar's Usage
/// button shows (#574), in three parts — the context, the cost, then the rest.
///
/// Every line keeps its label whole, and every value ends on the right edge (#130): a value too
/// long beside its label is said a part per line, then goes under its label.
struct SessionUsageFigures: View {
  let figures: SessionUsage?
  let isTrackingEnabled: Bool
  /// When runs started to be recorded, if after the session was created.
  let runsRecordedSince: Date?
  /// Why the session shows no tokens, when it has figures but no reported token.
  let tokenUnavailability: UsageUnavailability?
  let agentNames: [String: String]
  /// The context of the current conversation (#407), or why there is none.
  var context: ContextWindowUsage?
  var contextUnavailability: ContextWindowUnavailability?
  /// The CLI that reported the context, for its source.
  var contextAgentName: String?

  var showsContext = true

  /// The labels follow it in `Text`; the values are said in the same language.
  @Environment(\.locale) private var locale

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if showsContext {
        SessionContextWindowLine(
          usage: context, unavailability: contextUnavailability, agentName: contextAgentName)
        Divider().padding(.vertical, 4)
      }
      cost(figures)
      Divider().padding(.vertical, 4)
      if !isTrackingEnabled {
        UsageLine(
          label: Text(Self.usageTitle),
          value: UsagePresentation.unavailable(.trackingOff, locale: locale))
      }
      UsageLine(
        label: Text(
          LocalizedStringResource(
            "Running time", bundle: .module, comment: "A session's usage: how long its agent ran.")
        ),
        value: figures.map { UsagePresentation.duration($0.total.runningTime) } ?? "—",
        help: UsagePresentation.runningTimeExplanation)
      UsageLine(
        label: Text(
          LocalizedStringResource(
            "Runs", bundle: .module,
            comment: "A session's usage: how many times its agent was started.")),
        value: figures.map { UsagePresentation.runs($0.total.runs, locale: locale) } ?? "—",
        parts: figures.map { UsagePresentation.runParts($0.total.runs, locale: locale) })
      if let since = runsRecordedSince {
        Text(
          "Recorded since \(since.formatted(date: .abbreviated, time: .omitted)).",
          bundle: .module, comment: "The day runs started to be recorded."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      tokens(figures)
    }
  }

  private static var usageTitle: LocalizedStringResource {
    LocalizedStringResource("Usage", bundle: .module, comment: "A session's usage, heading.")
  }

  static var costTitle: LocalizedStringResource {
    LocalizedStringResource(
      "Cost", bundle: .module, comment: "A session's usage: what it cost.")
  }

  static var tokensTitle: LocalizedStringResource {
    LocalizedStringResource(
      "Tokens", bundle: .module, comment: "A session's usage: the tokens its agent reported.")
  }

  @ViewBuilder
  private func tokens(_ figures: SessionUsage?) -> some View {
    if figures == nil {
      UsageLine(
        label: Text(Self.tokensTitle), value: "—", help: UsagePresentation.tokensExplanation)
    } else if let reason = tokenUnavailability {
      UsageLine(
        label: Text(Self.tokensTitle),
        value: UsagePresentation.unavailable(reason, locale: locale),
        help: UsagePresentation.tokensExplanation)
    } else if let figures, figures.total.hasReportedTokens {
      UsageTokensLine(tokens: figures.total.tokens)
      ForEach(figures.models) { row in
        if case .model(let providerID, let model) = row.key {
          // The model's name is never cut: two models of an agent differ only at its end.
          UsageLine(
            label: modelLabel(providerID: providerID, model: model),
            value: UsagePresentation.tokenSummary(row.tokens, locale: locale),
            parts: UsagePresentation.tokenParts(row.tokens, locale: locale),
            partPerLine: false,
            font: .caption
          )
          .foregroundStyle(.secondary)
          .padding(.leading, 12)
        }
      }
      UsageLine(
        label: Text(
          LocalizedStringResource(
            "Responses", bundle: .module,
            comment: "A session's usage: how many answers the agent wrote.")),
        value: "\(figures.total.responses)")
      if let missing = figures.transcriptMissingSince {
        Text(
          "A transcript is no longer found; what it reported until \(missing.formatted(date: .abbreviated, time: .shortened)) is kept.",
          bundle: .module, comment: "A date and time."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// The cost at the public prices, model by model, and what has no price (#574). An estimate,
  /// said with `≈`; a model without a price is said, never counted as free.
  @ViewBuilder
  private func cost(_ figures: SessionUsage?) -> some View {
    if let figures, figures.total.hasReportedTokens {
      let estimate = figures.cost
      UsageCostLine(estimate: estimate)
      if estimate.hasPrice {
        caption(
          String(
            localized: LocalizedStringResource(
              "API equivalent, at public prices", locale: locale, bundle: .module,
              comment:
                "Under a session's cost: what the tokens would have cost paid by the token.")))
      }
      ForEach(figures.models) { row in
        if case .model(let providerID, let model) = row.key, !row.tokens.isZero {
          let price = estimate.priced[UsageModelKey(providerID: providerID, model: model)]
          UsageLine(
            label: modelLabel(providerID: providerID, model: model),
            value: price.map { UsagePresentation.cost($0, locale: locale) } ?? unknownPrice,
            partPerLine: false,
            font: .caption
          )
          .foregroundStyle(price == nil ? Color.usageWarning : Color.secondary)
          .padding(.leading, 12)
        }
      }
      if estimate.hasPrice, !estimate.unpriced.isEmpty {
        caption(UsagePresentation.unpricedModelsLeftOut(locale: locale))
          .foregroundStyle(Color.usageWarning)
      }
    } else {
      UsageLine(
        label: Text(Self.costTitle),
        value: figures == nil
          ? "—"
          : UsagePresentation.unavailable(tokenUnavailability ?? .noTranscript, locale: locale),
        help: UsagePresentation.costExplanation)
    }
  }

  private var unknownPrice: String {
    UsagePresentation.unknownPrice(locale: locale)
  }

  private func caption(_ text: String) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  /// “Claude Code · claude-opus-5-5”: the agent, then the model as its CLI named it.
  private func modelLabel(providerID: String, model: String?) -> Text {
    Text(verbatim: "\(agentNames[providerID] ?? providerID) · \(model ?? defaultModel)")
  }

  private var defaultModel: String {
    String(
      localized: LocalizedStringResource(
        "Default", locale: locale, bundle: .module,
        comment: "The model an agent uses when none is chosen."))
  }
}

/// The tokens a session reported, all models together: “≈ 6 input · 1.1 k output · …”, a part
/// per line when they do not fit beside the label.
struct UsageTokensLine: View {
  let tokens: TokenCounts

  @Environment(\.locale) private var locale

  var body: some View {
    let parts = UsagePresentation.tokenParts(tokens, locale: locale)
    UsageLine(
      label: Text(SessionUsageFigures.tokensTitle),
      value: "≈ " + parts.joined(separator: " · "),
      parts: parts.enumerated().map { $0.offset == 0 ? "≈ " + $0.element : $0.element },
      help: UsagePresentation.tokensExplanation)
  }
}

/// What tokens cost at the public prices (#574): the total of the models with a price, an unknown
/// price when none has one, a dash when there was nothing to price.
struct UsageCostLine: View {
  let estimate: UsageCost.Estimate

  @Environment(\.locale) private var locale

  var body: some View {
    let label = Text(SessionUsageFigures.costTitle)
    if estimate.hasPrice {
      UsageLine(
        label: label, value: UsagePresentation.cost(estimate.total, locale: locale),
        help: UsagePresentation.costExplanation,
        accessibilityValue: UsagePresentation.spokenCost(estimate.total, locale: locale))
    } else if !estimate.unpriced.isEmpty {
      UsageLine(
        label: label, value: UsagePresentation.unknownPrice(locale: locale),
        help: UsagePresentation.costExplanation
      )
      .foregroundStyle(Color.usageWarning)
    } else {
      // Only empty answers: nothing to price.
      UsageLine(label: label, value: "—", help: UsagePresentation.costExplanation)
    }
  }
}

/// How much of its window the current conversation fills (#407): a bar and its share when the
/// window is known, the tokens alone when it is not, and why when there is nothing to show —
/// never a zero.
struct SessionContextWindowLine: View {
  let usage: ContextWindowUsage?
  let unavailability: ContextWindowUnavailability?
  let agentName: String?

  @Environment(\.locale) private var locale

  /// Beyond it, the bar changes hue. Not orange: it says an agent waits for the user (ADR 0024).
  static let almostFullPercent = 80

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      if let usage, unavailability == nil {
        UsageLine(
          label: Text(Self.title), value: UsagePresentation.context(usage),
          help: source(usage), accessibilityValue: spoken(usage))
        if let percent = usage.percentUsed {
          let isAlmostFull = percent > Self.almostFullPercent
          ProgressView(value: Double(percent), total: 100)
            .progressViewStyle(.linear)
            .tint(isAlmostFull ? Color.red : Color.accentColor)
            .accessibilityHidden(true)
          if let threshold = usage.compactionThreshold {
            caption(
              isAlmostFull
                ? String(
                  localized: LocalizedStringResource(
                    "Automatic compaction soon", locale: locale, bundle: .module,
                    comment: "The conversation nears the size at which its agent compacts it."))
                : String(
                  localized: LocalizedStringResource(
                    "Compacted automatically at \(UsagePresentation.tokens(threshold))",
                    locale: locale, bundle: .module,
                    comment: "The size at which the agent compacts the conversation: “167 k”.")))
          }
        } else {
          caption(
            String(
              localized: LocalizedStringResource(
                "Window size unknown for this model", locale: locale, bundle: .module,
                comment: "Why the context shows no share: the agent does not say its window.")))
        }
        if let compaction = usage.lastCompaction {
          caption(compacted(compaction, now: usage))
        }
      } else {
        UsageLine(
          label: Text(Self.title), value: "—",
          help: reason(unavailability ?? .noResponseYet))
        caption(reason(unavailability ?? .noResponseYet))
      }
    }
  }

  static var title: LocalizedStringResource {
    LocalizedStringResource(
      "Context", bundle: .module, comment: "A model's context window, in tokens.")
  }

  private func caption(_ text: String) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func reason(_ reason: ContextWindowUnavailability) -> String {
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

  private func source(_ usage: ContextWindowUsage) -> String {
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

  private func compacted(_ compaction: ContextWindowUsage.Compaction, now usage: ContextWindowUsage)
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
  private func spoken(_ usage: ContextWindowUsage) -> String {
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

/// A label and its value, with an explanation on hover and for VoiceOver.
///
/// The value goes beside its label when both fit on one line; else, when it has parts, a part per
/// line beside its label; else under its label. It ends on the right edge in every case, so the
/// values of a part stay aligned whichever way each line is laid out.
struct UsageLine: View {
  let label: Text
  let value: String
  /// The value in parts, each short enough for a line of its own: runs, tokens.
  var parts: [String]?
  /// Whether a part goes on a line of its own when the value does not fit beside its label.
  /// Otherwise, the parts follow each other and the value wraps between them, never inside one.
  var partPerLine = true
  var help: String?
  var font: Font = .callout
  /// What VoiceOver says when it differs from what is shown.
  var accessibilityValue: String?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      beside(value)
      if let parts, partPerLine, parts.count > 1 {
        beside(parts.joined(separator: "\n"))
      }
      under(underValue)
    }
    .font(font)
    .instantTooltip(help ?? "")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue(accessibilityValue ?? value)
    .accessibilityHint(help ?? "")
  }

  private var underValue: String {
    guard let parts else { return value }
    if partPerLine { return parts.joined(separator: "\n") }
    return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
      .joined(separator: " · ")
  }

  private func beside(_ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      label
        .measuringDrawnWidth(name: "label beside “\(value)”", minimum: label)
      Spacer(minLength: 0)
      // Chosen only when label and value fit side by side; a selectable text would otherwise be
      // offered less than it needs by the stack, and cut.
      valueText(text)
        .layoutPriority(1)
        .measuringDrawnWidth(name: "value beside “\(value)”", minimum: valueText(text))
    }
  }

  private func under(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      label
        .fixedSize(horizontal: false, vertical: true)
        .measuringDrawnWidth(name: "label above “\(value)”", minimum: label)
      valueText(text)
        .fixedSize(horizontal: false, vertical: true)
        .measuringDrawnWidth(name: "value under “\(value)”", minimum: widestUnbrokenLine)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  /// The narrowest the value can be drawn under its label without cutting anything: its widest
  /// line, or its widest part when it wraps between them.
  private var widestUnbrokenLine: some View {
    VStack {
      if let parts, !partPerLine {
        ForEach(Array(parts.enumerated()), id: \.offset) { part in
          valueText(part.element.replacingOccurrences(of: " ", with: "\u{00A0}"))
        }
      } else {
        valueText(underValue)
      }
    }
  }

  private func valueText(_ text: String) -> some View {
    Text(text)
      .multilineTextAlignment(.trailing)
      .monospacedDigit()
      .textSelection(.enabled)
  }
}

/// How wide a text was drawn, and the narrowest it can be drawn without being cut: what a test
/// compares to find a truncated label or value (#130). Measured only when
/// `measuresDrawnWidths` is set, never in the application.
struct DrawnWidth: Equatable {
  let name: String
  let drawn: Double
  let minimum: Double
}

struct DrawnWidths: PreferenceKey {
  static let defaultValue: [DrawnWidth] = []

  static func reduce(value: inout [DrawnWidth], nextValue: () -> [DrawnWidth]) {
    value += nextValue()
  }
}

extension EnvironmentValues {
  @Entry var measuresDrawnWidths = false
}

extension View {
  fileprivate func measuringDrawnWidth(name: String, minimum: some View) -> some View {
    modifier(DrawnWidthMeasure(name: name, minimum: minimum))
  }
}

private struct DrawnWidthMeasure<Minimum: View>: ViewModifier {
  let name: String
  let minimum: Minimum
  @Environment(\.measuresDrawnWidths) private var measures

  func body(content: Content) -> some View {
    if measures {
      content.overlay {
        GeometryReader { drawn in
          minimum.fixedSize().hidden().overlay {
            GeometryReader { narrowest in
              Color.clear.preference(
                key: DrawnWidths.self,
                value: [
                  DrawnWidth(
                    name: name, drawn: Double(drawn.size.width),
                    minimum: Double(narrowest.size.width))
                ])
            }
          }
        }
      }
    } else {
      content
    }
  }
}

extension Color {
  /// A figure that could not be counted: a model without a known price (#574). Not orange, which
  /// says an agent waits for the user (ADR 0024); a dark yellow that stays legible on light.
  static let usageWarning = Color(
    nsColor: NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.91, green: 0.74, blue: 0.23, alpha: 1)
        : NSColor(srgbRed: 0.68, green: 0.50, blue: 0, alpha: 1)
    })
}
