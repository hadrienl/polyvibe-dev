import SwiftUI
import VibeApplication
import VibeConversationUI
import VibeDomain

/// The line of a coordinator's Usage popover that adds its children (#606): what it and all of
/// them cost together, opening a menu with each child and its own cost, each one opening the
/// child's own figures.
struct SessionFamilyUsageSection: View {
  let family: SessionFamilyUsage
  let agentNames: [String: String]

  @Environment(\.locale) private var locale

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(Self.title)
        .fixedSize()
      Spacer(minLength: 0)
      Menu {
        ForEach(family.children) { child in
          let title =
            "\(child.name) · \(SessionFamilyUsage.cost(of: child.figures, locale: locale))"
          if let figures = child.figures, figures.total.hasReportedTokens {
            Menu(title) {
              // By place: two lines may read the same (two agents of one name, one model).
              let lines = SessionFamilyUsage.details(
                of: figures, agentNames: agentNames, locale: locale)
              ForEach(lines.indices, id: \.self) { index in
                Text(verbatim: lines[index])
              }
            }
          } else {
            Text(verbatim: title)
          }
        }
        if family.total.cost.hasPrice, !family.total.cost.unpriced.isEmpty {
          Divider()
          Text(UsagePresentation.unpricedModelsLeftOut(locale: locale))
        }
      } label: {
        Text(verbatim: SessionFamilyUsage.cost(of: family.total, locale: locale))
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
    }
    .font(.callout)
    .instantTooltip(UsagePresentation.costExplanation)
    // One element, as every line of the popover: the line's name, then its whole value.
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(Self.title))
    .accessibilityValue(
      Text(verbatim: SessionFamilyUsage.spokenCost(of: family.total, locale: locale)))
  }

  private static var title: LocalizedStringResource {
    LocalizedStringResource(
      "With its child sessions", bundle: .module,
      comment:
        "A coordinator's usage popover: the line of what it and every session it created cost together; it opens the list of the children."
    )
  }
}
