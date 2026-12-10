import SwiftUI
import VibePresentation

/// Over the composer: the session stopped at its account's limit, and goes on by itself once the
/// quota is back (#681).
struct QuotaResumeNotice: View {
  let model: ConversationModel
  let date: Date
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Label {
        Text(
          "Resumes automatically: \(Self.time(of: date))", bundle: .module,
          comment:
            "Over the composer of a session stopped at its account's usage limit: when it goes on by itself (“16:33”, or “Fri 28 Nov, 13:42” another day)."
        )
        .foregroundStyle(theme.secondaryText.color)
      } icon: {
        Image(systemName: "clock")
      }
      .font(theme.interfaceFont(size: appearance.textSize.scaled(12.5)))
      Spacer()
      Button {
        model.cancelQuotaResume?()
      } label: {
        Text("Cancel", bundle: .module)
      }
    }
  }

  /// The time today, with its day otherwise.
  static func time(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    calendar.isDate(date, inSameDayAs: now)
      ? date.formatted(date: .omitted, time: .shortened)
      : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
  }
}
