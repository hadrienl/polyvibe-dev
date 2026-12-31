import Foundation
import VibeApplication
import VibeDomain

/// The figures of a session or of a folder as lines, for the popovers of Windows and Linux (#498):
/// what `SessionUsageFigures`, `SessionFamilyUsageSection`, `AccountQuotaSection` and
/// `FolderUsageContent` show on the Mac, in the same order and by the same rules — a missing
/// figure is said, never a zero; a model without a price is said, never free.
struct UsageLines {
  let agentNames: [String: String]
  let now: Date
  var locale = Locale.interface

  // MARK: - The context

  func context(
    _ usage: ContextWindowUsage?, unavailability: ContextWindowUnavailability?, agentName: String?
  ) -> [InspectorLine] {
    let wording = ContextWindowPresentation(agentName: agentName, locale: locale)
    guard let usage, unavailability == nil else {
      let reason = wording.reason(unavailability ?? .noResponseYet)
      return [.value(ContextWindowPresentation.title, "—", help: reason), .caption(reason)]
    }
    var lines: [InspectorLine] = [
      .value(
        ContextWindowPresentation.title, UsagePresentation.context(usage),
        help: wording.source(usage), spoken: wording.spoken(usage))
    ]
    if let percent = usage.percentUsed {
      let isAlmostFull = percent > ContextWindowPresentation.almostFullPercent
      lines.append(
        InspectorLine(
          .gauge(min(max(Double(percent) / 100, 0), 1)),
          tone: isAlmostFull ? .critical : .primary))
      if let threshold = usage.compactionThreshold {
        lines.append(.caption(wording.compaction(at: threshold, isAlmostFull: isAlmostFull)))
      }
    } else {
      lines.append(.caption(wording.unknownWindow))
    }
    if let compaction = usage.lastCompaction {
      lines.append(.caption(wording.compacted(compaction, now: usage)))
    }
    return lines
  }

  // MARK: - The cost

  func cost(_ figures: SessionUsage?, unavailability: UsageUnavailability?) -> [InspectorLine] {
    guard let figures, figures.total.hasReportedTokens else {
      return [
        .value(
          UsagePresentation.costTitle,
          figures == nil
            ? "—" : UsagePresentation.unavailable(unavailability ?? .noTranscript, locale: locale),
          help: UsagePresentation.costExplanation)
      ]
    }
    var lines = [total(of: figures.cost)]
    if figures.cost.hasPrice { lines.append(.caption(UsageWording.publicPrices)) }
    lines += models(of: figures).map { costLine($0, indent: 1) }
    if figures.cost.hasPrice, !figures.cost.unpriced.isEmpty {
      lines.append(
        .caption(UsagePresentation.unpricedModelsLeftOut(locale: locale), tone: .warning))
    }
    return lines
  }

  private func total(of estimate: UsageCost.Estimate) -> InspectorLine {
    let help = UsagePresentation.costExplanation
    if estimate.hasPrice {
      return .value(
        UsagePresentation.costTitle, UsagePresentation.cost(estimate.total, locale: locale),
        help: help, spoken: UsagePresentation.spokenCost(estimate.total, locale: locale))
    }
    guard !estimate.unpriced.isEmpty else {
      return .value(UsagePresentation.costTitle, "—", help: help)
    }
    return .value(
      UsagePresentation.costTitle, UsagePresentation.unknownPrice(locale: locale), tone: .warning,
      help: help)
  }

  /// A model that reported tokens, and its price.
  private struct ModelRow {
    let label: String
    let tokens: TokenCounts
    let price: Decimal?
  }

  private func models(of figures: SessionUsage) -> [ModelRow] {
    figures.models.compactMap { row in
      guard case .model(let providerID, let model) = row.key, !row.tokens.isZero else {
        return nil
      }
      return ModelRow(
        label:
          "\(agentNames[providerID] ?? providerID) · \(model ?? UsageWording.defaultModel)",
        tokens: row.tokens,
        price: figures.cost.priced[UsageModelKey(providerID: providerID, model: model)])
    }
  }

  /// The dearest first, those without a price last: a folder's.
  private func dearest(of figures: SessionUsage) -> [ModelRow] {
    models(of: figures).sorted { ($0.price ?? -1) > ($1.price ?? -1) }
  }

  private func costLine(_ row: ModelRow, indent: Int) -> InspectorLine {
    InspectorLine(
      .value(
        label: row.label,
        value: row.price.map { UsagePresentation.cost($0, locale: locale) }
          ?? UsagePresentation.unknownPrice(locale: locale)),
      tone: row.price == nil ? .warning : .secondary, indent: indent)
  }

  // MARK: - The rest

  func runs(_ figures: SessionUsage?, recordedSince: Date?) -> [InspectorLine] {
    var lines: [InspectorLine] = [
      .value(
        UsageWording.runningTime,
        figures.map { UsagePresentation.duration($0.total.runningTime) } ?? "—",
        help: UsagePresentation.runningTimeExplanation),
      .value(
        UsageWording.runs,
        figures.map { UsagePresentation.runs($0.total.runs, locale: locale) } ?? "—"),
    ]
    if let recordedSince { lines.append(.caption(UsageWording.recorded(since: recordedSince))) }
    return lines
  }

  func tokens(_ figures: SessionUsage?, unavailability: UsageUnavailability?) -> [InspectorLine] {
    let help = UsagePresentation.tokensExplanation
    guard let figures else { return [.value(UsagePresentation.tokensTitle, "—", help: help)] }
    if let unavailability {
      return [
        .value(
          UsagePresentation.tokensTitle,
          UsagePresentation.unavailable(unavailability, locale: locale), help: help)
      ]
    }
    guard figures.total.hasReportedTokens else { return [] }
    return tokenLines(figures, title: UsagePresentation.tokensTitle)
  }

  private func tokenLines(
    _ figures: SessionUsage, title: LocalizedStringResource, indent: Int = 0,
    dearestFirst: Bool = false
  ) -> [InspectorLine] {
    var lines: [InspectorLine] = [
      .value(
        title, "≈ " + UsagePresentation.tokenSummary(figures.total.tokens, locale: locale),
        indent: indent, help: UsagePresentation.tokensExplanation)
    ]
    lines += (dearestFirst ? dearest(of: figures) : models(of: figures)).map { row in
      InspectorLine(
        .value(
          label: row.label, value: UsagePresentation.tokenSummary(row.tokens, locale: locale)),
        tone: .secondary, indent: indent + 1)
    }
    lines.append(
      .value(UsageWording.responses, number(figures.total.responses), indent: indent))
    if let missing = figures.transcriptMissingSince {
      lines.append(.caption(UsageWording.transcriptMissing(since: missing), indent: indent))
    }
    return lines
  }

  // MARK: - Child sessions

  /// What a coordinator and its children cost together, unfolding each child, and each child its
  /// own figures: the Mac's menu and its submenus (#606).
  func family(_ family: SessionFamilyUsage, expanded: Set<String>) -> [InspectorLine] {
    let isExpanded = expanded.contains("family")
    var lines = [
      InspectorLine(
        .disclosure(
          UsageWording.withChildren,
          summary: SessionFamilyUsage.cost(of: family.total, locale: locale),
          isExpanded: isExpanded, .toggle("family")),
        help: UsagePresentation.costExplanation,
        spoken: UsageWording.withChildren + ", "
          + SessionFamilyUsage.spokenCost(of: family.total, locale: locale))
    ]
    guard isExpanded else { return lines }
    for child in family.children {
      let cost = SessionFamilyUsage.cost(of: child.figures, locale: locale)
      guard let figures = child.figures, figures.total.hasReportedTokens else {
        lines.append(
          InspectorLine(
            .value(label: child.name, value: cost), tone: .secondary, indent: child.depth))
        continue
      }
      let id = "child-\(child.id)"
      lines.append(
        InspectorLine(
          .disclosure(
            child.name, summary: cost, isExpanded: expanded.contains(id), .toggle(id)),
          indent: child.depth))
      if expanded.contains(id) {
        lines += SessionFamilyUsage.details(of: figures, agentNames: agentNames, locale: locale)
          .map { .caption($0, indent: child.depth + 1) }
      }
    }
    if family.total.cost.hasPrice, !family.total.cost.unpriced.isEmpty {
      lines.append(
        .caption(UsagePresentation.unpricedModelsLeftOut(locale: locale), tone: .warning))
    }
    return lines
  }

  // MARK: - The quota

  func quota(
    of account: String, entry: AccountQuotaService.Entry?, isAsking: Bool,
    display: QuotaModel.Display
  ) -> [InspectorLine] {
    let name = agentNames[account] ?? account
    return [InspectorLine(.heading(UsageWording.quota(of: name)))]
      + windows(of: name, entry: entry, isAsking: isAsking, display: display)
  }

  /// An account's windows, or why it has none, and how old the figures are.
  func windows(
    of name: String, entry: AccountQuotaService.Entry?, isAsking: Bool,
    display: QuotaModel.Display
  ) -> [InspectorLine] {
    var lines: [InspectorLine] = []
    switch entry?.reading {
    case .measured(let quota):
      for window in quota.windows {
        let hasReset = window.hasReset(at: now)
        let tone: InspectorLine.Tone =
          switch QuotaGauge.level(for: window.usedFraction) {
          case .reached: .critical
          case .near: .warning
          case .normal: .good
          case .unknown: .primary
          }
        lines.append(
          InspectorLine(
            .value(
              label: QuotaPresentation.name(of: window, locale: locale),
              value: hasReset
                ? "" : QuotaPresentation.share(of: window, display: display, locale: locale)),
            tone: window.isExhausted && !hasReset ? .critical : .primary,
            spoken: QuotaPresentation.spoken(
              window, account: name, display: display, now: now, locale: locale)))
        if !hasReset {
          lines.append(
            InspectorLine(
              .gauge(display == .used ? window.usedFraction : 1 - window.usedFraction),
              tone: tone))
        }
        if let reset = QuotaPresentation.reset(of: window, now: now, locale: locale) {
          lines.append(.caption(reset))
        }
      }
      lines.append(.caption(QuotaPresentation.age(of: quota.measuredAt, now: now, locale: locale)))
    case .unavailable(let reason):
      lines.append(.caption(QuotaPresentation.unavailable(reason, locale: locale)))
    case nil:
      lines.append(.caption(isAsking ? UsageWording.asking : "—"))
    }
    return lines
  }

  // MARK: - Where the figures come from

  func sources(pricesFetchedAt: Date?, indent: Int = 0) -> [InspectorLine] {
    var texts: [String] = []
    if let pricesFetchedAt { texts.append(UsageWording.prices(readOn: pricesFetchedAt)) }
    if let note = UsagePresentation.conversionNote(CostConversion.current, locale: locale) {
      texts.append(note)
    }
    texts.append(UsagePresentation.privacyNote)
    return texts.map { .caption($0, indent: indent) }
  }

  // MARK: - A folder

  func folder(
    _ result: UsageOverview.Folder, sessions: [WorkSession], membership: ProjectUsageMembership,
    isTrackingEnabled: Bool, hasTrackingGaps: Bool, pricesFetchedAt: Date?, expanded: Set<String>
  ) -> [InspectorLine] {
    let figures = result.figures
    let hasTokens = figures.total.hasReportedTokens
    var lines: [InspectorLine] = []
    if hasTokens {
      lines.append(total(of: figures.cost))
      if figures.cost.hasPrice { lines.append(.caption(UsageWording.publicPrices)) }
    } else if figures.total.runs.total == 0 {
      lines.append(.caption(UsageWording.noFolderUsage))
    } else {
      lines += cost(figures, unavailability: .noTranscript)
    }
    // What makes the total incomplete stays beside it, never folded away.
    if !result.missingUsage.isEmpty {
      lines.append(.caption(UsageWording.missingUsage, tone: .warning))
    }
    if hasTokens, figures.cost.hasPrice, !figures.cost.unpriced.isEmpty {
      lines.append(
        .caption(UsagePresentation.unpricedModelsLeftOut(locale: locale), tone: .warning))
    }
    if hasTrackingGaps { lines.append(.caption(UsageWording.trackingGaps)) }
    if !membership.uncertain.isEmpty {
      lines.append(.caption(UsageWording.uncertainLinks, tone: .warning))
    }
    if !isTrackingEnabled {
      lines.append(.caption(UsagePresentation.unavailable(.trackingOff, locale: locale)))
    }
    let archived = sessions.count { membership.ids.contains($0.id) && $0.status == .archived }
    lines.append(
      .value(
        UsageWording.sessions,
        number(membership.ids.count)
          + (archived > 0 ? " · " + UsageWording.archived(archived) : "")))
    lines.append(
      .value(
        UsageWording.runningTime, UsagePresentation.duration(figures.total.runningTime),
        help: UsagePresentation.runningTimeExplanation))
    lines.append(InspectorLine(.separator))

    func section(_ id: String, _ title: String, summary: String?, _ content: [InspectorLine]) {
      let isExpanded = expanded.contains(id)
      lines.append(
        InspectorLine(
          .disclosure(title, summary: summary, isExpanded: isExpanded, .toggle(id))))
      if isExpanded { lines += content }
    }
    let rows = dearest(of: figures)
    if hasTokens, !rows.isEmpty {
      section(
        "cost", UsageWording.costByModel, summary: number(rows.count),
        rows.map { costLine($0, indent: 1) })
    }
    section(
      "runs", String(localized: UsageWording.runs), summary: number(figures.total.runs.total),
      UsagePresentation.runParts(figures.total.runs, locale: locale)
        .map { .caption($0, indent: 1) })
    if hasTokens {
      section(
        "tokens", String(localized: UsagePresentation.tokensTitle), summary: nil,
        tokenLines(figures, title: UsageWording.total, indent: 1, dearestFirst: true))
    }
    section(
      "about", UsageWording.about, summary: nil,
      [UsageWording.allTime, UsageWording.includes, UsageWording.currentProject]
        .map { .caption($0, indent: 1) } + sources(pricesFetchedAt: pricesFetchedAt, indent: 1))
    return lines
  }

  private func number(_ value: Int) -> String {
    value.formatted(.number.locale(locale))
  }
}
