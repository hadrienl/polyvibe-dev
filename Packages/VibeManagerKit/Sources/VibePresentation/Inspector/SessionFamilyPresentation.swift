import Foundation
import VibeApplication
import VibeDomain

extension SessionFamilyUsage {
  /// The family's cost as VoiceOver says it: “1,377.10 euros”; the line's own text otherwise.
  package static func spokenCost(of figures: SessionUsage, locale: Locale) -> String {
    guard figures.total.hasReportedTokens, figures.cost.hasPrice else {
      return cost(of: figures, locale: locale)
    }
    return UsagePresentation.spokenCost(figures.cost.total, locale: locale)
  }

  /// What a session cost: “≈ 37,23 €”, its unknown price when no model of it has one, a dash
  /// when it reported nothing.
  package static func cost(of figures: SessionUsage?, locale: Locale) -> String {
    guard let figures, figures.total.hasReportedTokens else { return "—" }
    if figures.cost.hasPrice { return UsagePresentation.cost(figures.cost.total, locale: locale) }
    if !figures.cost.unpriced.isEmpty { return UsagePresentation.unknownPrice(locale: locale) }
    return "—"
  }

  /// A child's own figures, a line each, as its popover says them: the cost and each model's,
  /// the running time, the tokens, the responses.
  package static func details(
    of figures: SessionUsage, agentNames: [String: String], locale: Locale
  )
    -> [String]
  {
    func line(_ label: String, _ value: String) -> String {
      String(
        localized: LocalizedStringResource(
          "\(label): \(value)", locale: locale, bundle: .module,
          comment:
            "A figure of a child session in the menu of its coordinator's usage: its name, then its value, such as “Cost: ≈ €37.23”."
        ))
    }
    func named(_ label: LocalizedStringResource, _ value: String) -> String {
      var label = label
      label.locale = locale
      return line(String(localized: label), value)
    }
    var lines = [named(UsagePresentation.costTitle, cost(of: figures, locale: locale))]
    for row in figures.models {
      guard case .model(let providerID, let model) = row.key, !row.tokens.isZero else { continue }
      let price = figures.cost.priced[UsageModelKey(providerID: providerID, model: model)]
      let name =
        model
        ?? String(
          localized: LocalizedStringResource(
            "Default", locale: locale, bundle: .module,
            comment: "The model an agent uses when none is chosen."))
      lines.append(
        line(
          "\(agentNames[providerID] ?? providerID) · \(name)",
          price.map { UsagePresentation.cost($0, locale: locale) }
            ?? UsagePresentation.unknownPrice(locale: locale)))
    }
    lines.append(
      named(
        LocalizedStringResource(
          "Running time", bundle: .module, comment: "A session's usage: how long its agent ran."),
        UsagePresentation.duration(figures.total.runningTime)))
    lines.append(
      named(
        UsagePresentation.tokensTitle,
        "≈ "
          + UsagePresentation.tokenParts(figures.total.tokens, locale: locale)
          .joined(separator: " · ")))
    lines.append(
      named(
        LocalizedStringResource(
          "Responses", bundle: .module,
          comment: "A session's usage: how many answers the agent wrote."),
        "\(figures.total.responses)"))
    return lines
  }
}
