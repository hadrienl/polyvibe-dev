import Foundation
import VibeApplication
import VibeDomain

/// What the button says, from the figures alone.
package struct SessionUsageSummary: Equatable {
  package let figures: SessionUsage?
  /// The share of the context used, when the window is known.
  package let percent: Int?
  /// A coordinator's figures with every session under it (#606); `nil` without children.
  package var family: SessionUsage? = nil

  package init(figures: SessionUsage?, percent: Int?, family: SessionUsage? = nil) {
    self.figures = figures
    self.percent = percent
    self.family = family
  }

  /// The cost, when a model of the session has a price.
  package var cost: Decimal? {
    figures.flatMap { $0.cost.hasPrice ? $0.cost.total : nil }
  }

  /// The cost of the coordinator and every session under it, when a model of theirs has a price.
  package var familyCost: Decimal? {
    family.flatMap { $0.cost.hasPrice ? $0.cost.total : nil }
  }

  /// Whether a cost said leaves out models without a price: said wherever the whole value is.
  package var leavesModelsOut: Bool {
    (cost != nil && figures?.cost.unpriced.isEmpty == false)
      || (familyCost != nil && family?.cost.unpriced.isEmpty == false)
  }

  /// “context 55%, cost about 4.82 US dollars, total with child sessions about 31.40 US dollars”:
  /// the figures of the label, whole, for VoiceOver — then that models without a price are left
  /// out of the cost, when some are.
  package func spoken(locale: Locale) -> String {
    var parts: [String] = []
    if let percent {
      parts.append(
        String(
          localized: LocalizedStringResource(
            "context \(percent)%", locale: locale, bundle: .module,
            comment: "The share of the window used.")))
    } else if let figures {
      parts.append(UsagePresentation.duration(figures.total.runningTime))
    }
    if let cost {
      parts.append(
        String(
          localized: LocalizedStringResource(
            "cost about \(UsagePresentation.spokenCost(cost, locale: locale))", locale: locale,
            bundle: .module,
            comment:
              "The status bar's Usage button, for VoiceOver: the session's cost, such as “4.82 US dollars”."
          )))
    }
    if let familyCost {
      parts.append(
        String(
          localized: LocalizedStringResource(
            "total with child sessions about \(UsagePresentation.spokenCost(familyCost, locale: locale))",
            locale: locale, bundle: .module,
            comment:
              "The status bar's Usage button, for VoiceOver: what a coordinator and its child sessions cost together, such as “31.40 US dollars”."
          )))
    }
    guard !parts.isEmpty else { return "—" }
    let value = parts.joined(separator: ", ")
    guard leavesModelsOut else { return value }
    return value + ". " + UsagePresentation.unpricedModelsLeftOut(locale: locale)
  }

  /// “Context 55% · ≈ $4.82 (API equivalent)”: the whole value of the label, on hover, whichever
  /// form it takes; a coordinator's total under it — and, last, that models without a price are
  /// left out of the cost.
  package func help(locale: Locale) -> String {
    var value = value(locale: locale)
    if let familyCost {
      value +=
        "\n"
        + String(
          localized: LocalizedStringResource(
            "With child sessions: \(UsagePresentation.cost(familyCost, locale: locale))",
            locale: locale, bundle: .module,
            comment:
              "Help of the status bar's Usage button: what a coordinator and its child sessions cost together."
          ))
    }
    guard leavesModelsOut else { return value }
    return value + "\n" + UsagePresentation.unpricedModelsLeftOut(locale: locale)
  }

  private func value(locale: Locale) -> String {
    let cost = cost.map { UsagePresentation.cost($0, locale: locale) }
    switch (percent, cost) {
    case (let percent?, let cost?):
      return String(
        localized: LocalizedStringResource(
          "Context \(percent)% · \(cost) (API equivalent)", locale: locale, bundle: .module,
          comment: "Help of the status bar's Usage button: the share of the window, then the cost."
        ))
    case (let percent?, nil):
      return String(
        localized: LocalizedStringResource(
          "Context \(percent)% used", locale: locale, bundle: .module,
          comment: "Help of the status bar's Usage button: the share of the window used."))
    case (nil, let cost?) where figures != nil:
      return String(
        localized: LocalizedStringResource(
          "Running time \(UsagePresentation.duration(figures?.total.runningTime ?? 0)) · \(cost) (API equivalent)",
          locale: locale, bundle: .module,
          comment:
            "Help of the status bar's Usage button when the window is unknown: the running time, then the cost."
        ))
    default:
      return String(
        localized: LocalizedStringResource(
          "Session usage", locale: locale, bundle: .module,
          comment: "Help of the status bar's Usage button."))
    }
  }
}
