import AppKit
import SwiftUI
import VibeApplication
import VibeDomain

/// A neutral ring: a project has neither a shared context window nor a spending limit.
struct FolderUsageButton: View {
  let model: AppModel
  let usage: UsageModel
  let folder: SessionFolderKey
  let title: String
  var isVisible = true
  var focusChanged: (Bool) -> Void = { _ in }
  @FocusState private var isFocused: Bool

  private var isPresented: Binding<Bool> {
    Binding(
      get: { usage.presentedFolder == folder },
      set: { shown in
        if shown {
          usage.presentedFolder = folder
        } else if usage.presentedFolder == folder {
          usage.presentedFolder = nil
        }
      })
  }

  var body: some View {
    Button {
      isPresented.wrappedValue.toggle()
    } label: {
      Image(systemName: "circle")
        .foregroundStyle(.secondary)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .focused($isFocused)
    .onChange(of: isFocused) { _, focused in focusChanged(focused) }
    // Reserve the anchor even at rest. Hovering reveals it alongside the +, not before it.
    .opacity(isVisible || isFocused || isPresented.wrappedValue ? 1 : 0)
    .allowsHitTesting(isVisible || isFocused || isPresented.wrappedValue)
    .accessibilityHidden(false)
    .accessibilityLabel(Text("Folder usage", bundle: .module))
    .accessibilityValue(Text(verbatim: title))
    .accessibilityIdentifier("folder-usage-button")
    .instantTooltip(Text("Folder usage", bundle: .module))
    // Below the ring, anchored by its top: unfolding a section grows it downward only. Beside
    // the ring, the popover stayed centred on it and every section moved as another unfolded.
    .popover(isPresented: isPresented, arrowEdge: .bottom) {
      FolderUsagePopover(model: model, usage: usage, folder: folder, title: title)
    }
    .onDisappear {
      focusChanged(false)
      if usage.presentedFolder == folder { usage.presentedFolder = nil }
    }
  }
}

struct FolderUsagePopover: View {
  let model: AppModel
  let usage: UsageModel
  let folder: SessionFolderKey
  let title: String
  /// Shared by the content drawn and the copy measured for the popover's height.
  @State private var expanded: Set<FolderUsageSection> = []

  var body: some View {
    FolderUsagePopoverLayout {
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title).font(.headline)
          // One line: the whole path is on hover and can be selected.
          Text(verbatim: folder.path)
            .font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled)
            .help(folder.path)
        }
        if let result = usage.folderUsage {
          FolderUsageContent(
            result: result, sessions: model.sessions,
            membership: usage.folderMembership ?? ProjectUsageMembership(),
            isTrackingEnabled: usage.isTrackingEnabled,
            hasTrackingGaps: usage.hasTrackingGaps,
            pricesFetchedAt: usage.pricesFetchedAt, agentNames: model.agentNames,
            expanded: $expanded)
        } else {
          HStack {
            ProgressView().controlSize(.small)
            Text("Reading transcripts…", bundle: .module)
          }
        }
      }
    }
    .accessibilityIdentifier("folder-usage-popover")
    .onChange(of: model.sessions) { _, _ in usage.folderSessionsChanged() }
    .onDisappear {
      if usage.presentedFolder == folder { usage.presentedFolder = nil }
    }
  }
}

/// A folder's usage at a glance — its cost, its sessions, how long they ran — and the rest
/// folded away: the cost and the tokens model by model, the runs, and where the figures come
/// from. Hundreds of sessions and a dozen models would otherwise make a popover taller than the
/// screen. Neither the context nor the account quotas are shown: neither can be summed.
struct FolderUsageContent: View {
  let result: UsageOverview.Folder
  let sessions: [WorkSession]
  let membership: ProjectUsageMembership
  let isTrackingEnabled: Bool
  let hasTrackingGaps: Bool
  let pricesFetchedAt: Date?
  let agentNames: [String: String]
  /// The sections unfolded, all folded at first.
  var expanded: Binding<Set<FolderUsageSection>>
  /// Worked out once: the popover draws its content twice, once only to measure it.
  private let modelRows: [ModelRow]
  private let archivedCount: Int

  init(
    result: UsageOverview.Folder, sessions: [WorkSession], membership: ProjectUsageMembership,
    isTrackingEnabled: Bool, hasTrackingGaps: Bool, pricesFetchedAt: Date?,
    agentNames: [String: String], expanded: Binding<Set<FolderUsageSection>> = .constant([])
  ) {
    self.result = result
    self.sessions = sessions
    self.membership = membership
    self.isTrackingEnabled = isTrackingEnabled
    self.hasTrackingGaps = hasTrackingGaps
    self.pricesFetchedAt = pricesFetchedAt
    self.agentNames = agentNames
    self.expanded = expanded
    modelRows = Self.modelRows(of: result.figures)
    archivedCount =
      sessions.lazy
      .filter { membership.ids.contains($0.id) && $0.status == .archived }.count
  }

  @Environment(\.locale) private var locale

  private var figures: SessionUsage { result.figures }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      essentials
      Divider().padding(.vertical, 2)
      if figures.total.hasReportedTokens, !modelRows.isEmpty {
        disclosure(.costByModel, summary: number(modelRows.count)) { costByModel }
      }
      disclosure(.runs, summary: number(figures.total.runs.total)) {
        // The section names them: a part per line, without its label again.
        VStack(alignment: .leading, spacing: 2) {
          ForEach(
            Array(UsagePresentation.runParts(figures.total.runs, locale: locale).enumerated()),
            id: \.offset
          ) { part in
            Text(verbatim: part.element).monospacedDigit()
          }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
      }
      if figures.total.hasReportedTokens {
        disclosure(.tokens, summary: nil) { tokens }
      }
      disclosure(.about, summary: nil) { about }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: At a glance

  @ViewBuilder
  private var essentials: some View {
    if figures.total.hasReportedTokens {
      UsageCostLine(estimate: figures.cost)
        .font(.title3.weight(.semibold))
      if figures.cost.hasPrice {
        caption(
          String(
            localized: LocalizedStringResource(
              "API equivalent, at public prices", locale: locale, bundle: .module,
              comment:
                "Under a session's cost: what the tokens would have cost paid by the token.")))
      }
    } else if figures.total.runs.total == 0 {
      Text("No usage recorded for this folder.", bundle: .module)
        .font(.callout).foregroundStyle(.secondary)
    } else {
      UsageLine(
        label: Text(SessionUsageFigures.costTitle),
        value: UsagePresentation.unavailable(.noTranscript, locale: locale),
        help: UsagePresentation.costExplanation)
    }
    // What makes the total incomplete stays beside it, never folded away.
    if !result.missingUsage.isEmpty {
      Text("Some sessions have no recorded usage. The total may be incomplete.", bundle: .module)
        .font(.caption).foregroundStyle(Color.usageWarning)
        .fixedSize(horizontal: false, vertical: true)
    }
    if figures.total.hasReportedTokens, figures.cost.hasPrice, !figures.cost.unpriced.isEmpty {
      caption(UsagePresentation.unpricedModelsLeftOut(locale: locale))
        .foregroundStyle(Color.usageWarning)
    }
    if hasTrackingGaps {
      caption(
        String(
          localized: LocalizedStringResource(
            "Usage tracking was interrupted. Only recorded usage is included.", locale: locale,
            bundle: .module)))
    }
    if !membership.uncertain.isEmpty {
      caption(
        String(
          localized: LocalizedStringResource(
            "Some session links are missing or cyclic. Their own folders are used.",
            locale: locale, bundle: .module))
      )
      .foregroundStyle(Color.usageWarning)
    }
    if !isTrackingEnabled {
      caption(UsagePresentation.unavailable(.trackingOff, locale: locale))
    }
    UsageLine(
      label: Text("Sessions", bundle: .module),
      value: sessionsValue)
    UsageLine(
      label: Text(
        LocalizedStringResource(
          "Running time", bundle: .module, comment: "A session's usage: how long its agent ran.")),
      value: UsagePresentation.duration(figures.total.runningTime),
      help: UsagePresentation.runningTimeExplanation)
  }

  /// “460 · 335 archived”, or the count alone when none is archived.
  private var sessionsValue: String {
    let count = number(membership.ids.count)
    let archived = archivedCount
    guard archived > 0 else { return count }
    return count + " · "
      + String(
        localized: LocalizedStringResource(
          "\(archived) archived", locale: locale, bundle: .module,
          comment: "Folder usage (#673): how many of the folder's sessions are archived."))
  }

  // MARK: Details

  /// The models that reported tokens, the dearest first and those without a price last.
  typealias ModelRow = (row: UsageRow, key: UsageModelKey, price: Decimal?)

  private static func modelRows(of figures: SessionUsage) -> [ModelRow] {
    figures.models.compactMap { row -> ModelRow? in
      guard case .model(let providerID, let model) = row.key, !row.tokens.isZero else {
        return nil
      }
      let key = UsageModelKey(providerID: providerID, model: model)
      return (row, key, figures.cost.priced[key])
    }
    .sorted { ($0.price ?? -1) > ($1.price ?? -1) }
  }

  private var costByModel: some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(modelRows, id: \.key) { entry in
        UsageLine(
          label: modelLabel(entry.key),
          value: entry.price.map { UsagePresentation.cost($0, locale: locale) }
            ?? UsagePresentation.unknownPrice(locale: locale),
          partPerLine: false, font: .caption
        )
        .foregroundStyle(entry.price == nil ? Color.usageWarning : Color.secondary)
      }
    }
  }

  private var tokens: some View {
    VStack(alignment: .leading, spacing: 4) {
      UsageLine(
        label: Text(
          LocalizedStringResource(
            "Total", bundle: .module, comment: "The last row of the Usage window's table.")),
        value: "≈ " + UsagePresentation.tokenSummary(figures.total.tokens, locale: locale),
        parts: UsagePresentation.tokenParts(figures.total.tokens, locale: locale).enumerated()
          .map { $0.offset == 0 ? "≈ " + $0.element : $0.element },
        partPerLine: false, help: UsagePresentation.tokensExplanation)
      ForEach(modelRows, id: \.key) { entry in
        UsageLine(
          label: modelLabel(entry.key),
          value: UsagePresentation.tokenSummary(entry.row.tokens, locale: locale),
          parts: UsagePresentation.tokenParts(entry.row.tokens, locale: locale),
          partPerLine: false, font: .caption
        )
        .foregroundStyle(.secondary)
      }
      UsageLine(
        label: Text(
          LocalizedStringResource(
            "Responses", bundle: .module,
            comment: "A session's usage: how many answers the agent wrote.")),
        value: number(figures.total.responses))
      if let missing = figures.transcriptMissingSince {
        caption(
          String(
            localized: LocalizedStringResource(
              "A transcript is no longer found; what it reported until \(missing.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))) is kept.",
              locale: locale, bundle: .module, comment: "A date and time.")))
      }
    }
  }

  private var about: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("All time", bundle: .module).font(.caption.weight(.semibold))
      Text("Includes subfolders, worktrees, delegated and archived sessions.", bundle: .module)
      Text(
        "Usage follows the sessions’ current project. Deleted sessions cannot be attributed to a folder.",
        bundle: .module)
      if let pricesFetchedAt {
        Text(
          String(
            localized: LocalizedStringResource(
              "Public prices from LiteLLM, read on \(pricesFetchedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))).",
              locale: locale, bundle: .module,
              comment: "Where the prices of the costs come from, and the day they were read.")))
      }
      if let note = UsagePresentation.conversionNote(CostConversion.current, locale: locale) {
        Text(verbatim: note)
      }
      Text(UsagePresentation.privacyNote)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: Parts

  private func disclosure<Content: View>(
    _ section: FolderUsageSection, summary: String?, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    FolderUsageDisclosure(
      title: section.title, summary: summary,
      isExpanded: Binding(
        get: { expanded.wrappedValue.contains(section) },
        set: { shown in
          if shown {
            expanded.wrappedValue.insert(section)
          } else {
            expanded.wrappedValue.remove(section)
          }
        }),
      content: content)
  }

  private func number(_ value: Int) -> String {
    value.formatted(.number.locale(locale))
  }

  private func caption(_ text: String) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  /// “Claude Code · claude-opus-5-5”: the agent, then the model as its CLI named it.
  private func modelLabel(_ key: UsageModelKey) -> Text {
    let model =
      key.model
      ?? String(
        localized: LocalizedStringResource(
          "Default", locale: locale, bundle: .module,
          comment: "The model an agent uses when none is chosen."))
    return Text(verbatim: "\(agentNames[key.providerID] ?? key.providerID) · \(model)")
  }
}

/// What the folder usage popover folds away.
enum FolderUsageSection: Hashable, CaseIterable {
  case costByModel, runs, tokens, about

  var title: Text {
    switch self {
    case .costByModel:
      Text(
        LocalizedStringResource(
          "Cost by model", bundle: .module,
          comment: "Folder usage (#673): a section listing what each model cost."))
    case .runs:
      Text(
        LocalizedStringResource(
          "Runs", bundle: .module,
          comment: "A session's usage: how many times its agent was started."))
    case .tokens:
      Text(SessionUsageFigures.tokensTitle)
    case .about:
      Text(
        LocalizedStringResource(
          "About these figures", bundle: .module,
          comment:
            "Folder usage (#673): a section saying what the figures include and where prices come from."
        ))
    }
  }
}

/// A row that unfolds its details below. A stack and a button rather than a `DisclosureGroup`,
/// whose width negotiation with its container has already looped AppKit's layout (see
/// `RestoreReportToast`).
struct FolderUsageDisclosure<Content: View>: View {
  let title: Text
  let summary: String?
  @Binding var isExpanded: Bool
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        isExpanded.toggle()
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 10)
            .accessibilityHidden(true)
          title
          Spacer(minLength: 8)
          if let summary {
            Text(verbatim: summary).monospacedDigit().foregroundStyle(.secondary)
          }
        }
        .font(.callout)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityValue(
        isExpanded
          ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
      if isExpanded {
        content()
          .padding(.leading, 14)
      }
    }
  }
}

/// Like the session popover, its content supplies the height — up to most of the screen, beyond
/// which it scrolls. A scroll view alone fits NSPopover to a sliver: its ideal height says
/// nothing of its content's, so the content is measured beside it, hidden.
struct FolderUsagePopoverLayout<Content: View>: View {
  @ViewBuilder var content: () -> Content

  /// The tallest the popover grows before scrolling: on the screen of the window whose sidebar
  /// was clicked, never taller than that screen.
  @MainActor static var maximumHeight: CGFloat {
    let screen = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
    return min(640, max(min(320, screen), screen - 160))
  }

  var body: some View {
    HeightCappedScroll(maximum: Self.maximumHeight) {
      styled.hidden().accessibilityHidden(true)
      ScrollView(.vertical) { styled }
        .scrollBounceBehavior(.basedOnSize)
    }
    .frame(width: SessionUsagePopover.width, alignment: .leading)
  }

  private var styled: some View {
    content()
      .padding(14)
      .frame(width: SessionUsagePopover.width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      // The one-line section header must not truncate the popover it presents.
      .lineLimit(nil)
      .textCase(nil)
      // A section header supplies a muted foreground and an inactive control context. The
      // popover is its own surface: start with the same primary labels as a session's usage.
      .font(.body)
      .foregroundStyle(Color.primary)
      .environment(\.controlActiveState, .active)
  }
}

/// Sized by its first subview's ideal height, capped; draws only its second, at that size.
private struct HeightCappedScroll: Layout {
  let maximum: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let measured = subviews.first else { return .zero }
    let ideal = measured.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, maximum))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard subviews.count == 2 else { return }
    subviews[0].place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
