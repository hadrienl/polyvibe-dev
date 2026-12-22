import SwiftUI
import VibeApplication
import VibeDomain

/// Where the titles of a new session's tickets stand, above its notes (#89): in words, discreetly,
/// never in an alert. Nothing is shown once every line is in the notes.
struct TicketTitlesStatusView: View {
  let sessionID: SessionID
  let model: TicketTitlesModel

  var body: some View {
    let entries = (model.entries[sessionID] ?? []).filter { TicketTitlesPresentation.isShown($0) }
    if !entries.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        ForEach(entries) { entry in
          row(entry)
        }
        if entries.contains(where: { TicketTitlesPresentation.canRetry($0) }) {
          Button {
            model.retry(sessionID)
          } label: {
            Text("Try Again", bundle: .module, comment: "Reads the tickets' pages again.")
          }
          .buttonStyle(.link)
          .font(.caption)
        }
      }
      .padding(.horizontal, 12)
      .padding(.top, 4)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ticket-titles-status")
    }
  }

  private func row(_ entry: TicketTitlesModel.Entry) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: TicketTitlesPresentation.symbol(entry.state))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(TicketTitlesPresentation.sentence(entry))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if TicketTitlesPresentation.offersTab(entry.state) {
        Button {
          model.showTicket(entry, in: sessionID)
        } label: {
          Text("Show Tab", bundle: .module, comment: "Shows the web view's tab of a ticket.")
        }
        .buttonStyle(.link)
      }
    }
    .font(.caption)
  }
}
