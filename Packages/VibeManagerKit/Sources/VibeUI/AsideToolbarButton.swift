import SwiftUI
import VibeConversationUI
import VibeDomain

/// The session's aside, from the toolbar (#677): a filled bubble while there is one, a red dot when
/// it answered out of sight.
struct AsideToolbarButton: View {
  let model: AppModel

  var body: some View {
    let presentation = model.asidePresentation
    let aside = model.selectedSessionID.flatMap { model.asides.existing($0) }
    let exists = aside?.exists == true
    let isUnseen = aside?.hasUnseenAnswer == true
    Button {
      model.toggleAside()
    } label: {
      Label {
        Self.heading
      } icon: {
        Image(
          systemName: exists
            ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right"
        )
        .overlay(alignment: .topTrailing) {
          if isUnseen {
            Circle().fill(.red).frame(width: 6, height: 6).offset(x: 2, y: -2)
          }
        }
      }
    }
    .disabled(!model.canShowAside && !presentation.isShown)
    .instantTooltip(tooltip)
    .accessibilityValue(isUnseen ? Text("New answer", bundle: .module) : Text(verbatim: ""))
    .accessibilityIdentifier("aside-button")
    .background(
      ToolbarPopoverAnchor { [weak presentation] view in
        presentation?.anchor = view
        presentation?.changed?()
      }
      .allowsHitTesting(false))
  }

  static var heading: Text {
    Text(
      "Aside", bundle: .module,
      comment: "A conversation beside the session's, which nothing of goes back to it (#677).")
  }

  private var tooltip: Text {
    guard let session = model.selectedSession else { return Self.heading }
    return Self.unavailable(model.asides.availability(for: session)) ?? Self.heading
  }

  /// Why a session offers no aside.
  static func unavailable(_ availability: AsideModel.Availability) -> Text? {
    switch availability {
    case .offered: nil
    case .archived: Text("An archived session has no asides.", bundle: .module)
    case .unsupported: Text("This session’s agent has no asides.", bundle: .module)
    case .notStarted: Text("An aside needs a conversation to ask about.", bundle: .module)
    }
  }
}

/// The aside under its button.
struct AsidePopoverContent: View {
  let model: AppModel
  let session: WorkSession

  var body: some View {
    let session = model.session(withID: session.id) ?? session
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        SessionWidgetTitle(heading: AsideToolbarButton.heading, session: session)
        AsideEraseButton(model: model, session: session)
        SessionWidgetDetachButton(identifier: "aside-detach") { model.detachAside() }
      }
      .sessionWidgetHeader()
      .padding(.bottom, 6)
      AsideContent(model: model, session: session)
    }
    .frame(width: SessionWidgetSize.width, height: SessionWidgetSize.height)
  }
}

struct AsidePanelContent: View {
  let model: AppModel
  let session: WorkSession
  var retitle: (String) -> Void = { _ in }

  var body: some View {
    let session = model.session(withID: session.id) ?? session
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Spacer(minLength: 0)
        AsideEraseButton(model: model, session: session)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      AsideContent(model: model, session: session)
    }
    .id(session.id)
    .frame(minWidth: 260, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
    .onChange(of: session.name) { _, name in retitle(name) }
  }
}

/// Erases the aside: its agent stops, and nothing is kept.
private struct AsideEraseButton: View {
  let model: AppModel
  let session: WorkSession

  var body: some View {
    SessionWidgetIconButton(
      symbol: "trash", label: Text("Erase the Aside", bundle: .module), identifier: "aside-erase"
    ) {
      model.asides.erase(session.id)
    }
    .disabled(model.asides.existing(session.id)?.exists != true)
  }
}

private struct AsideContent: View {
  let model: AppModel
  let session: WorkSession
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reducedTransparency

  var body: some View {
    // The conversation's own theme.
    let theme = model.conversations.themes.displayed(
      ConversationFonts.installedOnly(model.conversations.appearance),
      session: model.displayedConversationTheme(of: session), isDark: colorScheme == .dark,
      increasedContrast: contrast == .increased, reducedTransparency: reducedTransparency)
    AsideView(
      conversation: model.asides.conversation(for: session.id),
      agentName: model.conversations.existingModel(for: session.id)?.agentName ?? "",
      theme: theme, appearance: model.conversations.appearance,
      unavailable: AsideToolbarButton.unavailable(model.asides.availability(for: session)),
      leave: { model.leaveAside() }
    )
    .conversationLinks(of: session.id, in: model)
  }
}
