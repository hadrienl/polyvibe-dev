import SwiftUI
import VibeConversationUI
import VibeDomain

/// What a widget is, and the session it is of, at the start of its popover's header.
struct SessionWidgetTitle: View {
  let heading: Text
  let session: WorkSession

  var body: some View {
    heading.font(.headline)
    Text(session.name)
      .font(.callout)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .truncationMode(.tail)
    Spacer(minLength: 8)
  }
}

extension View {
  /// The popover's header, from which the widget is pulled off.
  func sessionWidgetHeader(of presentation: SessionWidgetPresentation) -> some View {
    padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
      .background(
        ToolbarPopoverAnchor { [weak presentation] in presentation?.header = $0 }
          .allowsHitTesting(false))
  }
}

/// In the popover's header: out to a floating window.
struct SessionWidgetDetachButton: View {
  let identifier: String
  let action: () -> Void

  var body: some View {
    SessionWidgetIconButton(
      symbol: "pip.enter", label: Text("Detach to a Floating Window", bundle: .module),
      identifier: identifier, action: action)
  }
}

/// In the panel's title bar: back to the popover under the toolbar's button.
struct SessionWidgetReattachButton: View {
  let identifier: String
  let action: () -> Void

  var body: some View {
    SessionWidgetIconButton(
      symbol: "pip.exit", label: Text("Reattach to the Toolbar", bundle: .module),
      identifier: identifier, action: action
    )
    .padding(.horizontal, 8)
  }
}

struct SessionWidgetIconButton: View {
  let symbol: String
  let label: Text
  let identifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
    }
    .buttonStyle(.borderless)
    .instantTooltip(label)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }
}
