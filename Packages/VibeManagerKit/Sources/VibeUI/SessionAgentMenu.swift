import AppKit
import SwiftUI
import VibeApplication
import VibeConversationUI
import VibeDomain
import VibeTerminalUI

/// The agent of a session, in its status bar (#575): "Claude Code · Opus 5.5", before the effort,
/// which depends on it.
///
/// A native menu of two lines, `AgentMenu`. On top, the agent the session runs and its state,
/// with the history of its switches as its submenu. Below, "Switch To", with the models of each
/// agent as its submenu: one of them opens the Switch Agent sheet set on it. The side its
/// submenus open on, and where they line up, are macOS's.
///
/// The button looks like the effort's menu beside it; its menu is AppKit's, which gives its first
/// line a title in bold and each agent its logo.
struct SessionAgentMenu: View {
  let model: AppModel
  let session: WorkSession
  @Environment(\.statusBarDensity) private var density
  @Environment(\.layoutDirection) private var layoutDirection
  /// The button's own view, which the menu opens above.
  @State private var anchor = MenuAnchor.Holder()

  var body: some View {
    let names = model.agentLabels
    let canSwitch = model.canSwitchAgent(session)
    // The bar's step, or a narrower one when even that does not fit.
    ViewThatFits(in: .horizontal) {
      ForEach(density.andNarrower, id: \.self) { form in
        Button {
          openMenu(names: names, canSwitch: canSwitch)
        } label: {
          HStack(spacing: 8) {
            label(names: names, form: form)
            // A menu's own mark, as the effort's menu draws it.
            Image(systemName: "chevron.down")
              .font(.system(size: 8, weight: .semibold))
              .accessibilityHidden(true)
          }
        }
        .controlSize(.small)
        .fixedSize()
      }
    }
    .background(MenuAnchor(holder: anchor))
    .disabled(!Self.opens(for: session))
    // Outside the disabled menu, so that it is shown on the menu greyed out too.
    .instantTooltip(Text(verbatim: help(names: names, canSwitch: canSwitch)))
    .accessibilityLabel(
      Text("Agent", bundle: .module, comment: "The status bar's menu of the agent, for VoiceOver.")
    )
    // A SwiftUI button that opens an AppKit menu: VoiceOver would not say it opens one.
    .accessibilityHint(Self.hint)
    .accessibilityValue(
      Text(
        verbatim: session.agent.map { names.label($0, separator: ", ") }
          ?? String(localized: "No agent recorded", bundle: .module))
    )
  }

  // MARK: - The button

  /// The button's label at a step of the bar: "Claude Code · Opus 5.5", the model alone, or the
  /// icon.
  @ViewBuilder
  private func label(names: AgentLabels, form: StatusBarDensity) -> some View {
    if let agent = session.agent {
      switch form {
      case .full:
        Text(verbatim: names.label(agent))
      case .model, .level, .gauge:
        // The agent's name when it runs its default model: there is no model to name.
        Text(verbatim: names.model(of: agent) ?? names.name(of: agent.providerID))
      case .icons:
        // The agent's own logo: at this width, it is what tells Claude Code from Codex.
        Image(systemName: Self.symbol(of: agent, among: model.agentDescriptors))
      }
    } else if form == .icons {
      Image(systemName: AgentMenuContent.unknownAgentSymbol)
    } else {
      Text("No agent recorded", bundle: .module)
    }
  }

  /// The logo of the session's agent, as its provider describes itself — known before any
  /// detection — or a generic one for an agent this build does not know.
  static func symbol(
    of agent: SessionAgentConfiguration, among descriptors: [AgentDescriptor]
  ) -> String {
    descriptors.first { $0.id.rawValue == agent.providerID }?.symbolName
      ?? AgentMenuContent.unknownAgentSymbol
  }

  /// The full value, whatever the label leaves out, or why nothing can be chosen.
  private func help(names: AgentLabels, canSwitch: Bool) -> String {
    guard let agent = session.agent else {
      return String(localized: "This session was stored without an agent.", bundle: .module)
    }
    let label = names.label(agent)
    if canSwitch {
      return String(
        localized: "Agent: \(label)", bundle: .module,
        comment: "Help of the status bar's menu of the agent: its name and model.")
    }
    if session.status == .archived {
      return String(
        localized: "Agent: \(label). An archived session's agent cannot be switched.",
        bundle: .module,
        comment: "Help of the status bar's menu of the agent, for an archived session.")
    }
    return String(
      localized:
        "Agent: \(label). It can be switched once the session is done restarting, closing or being restored.",
      bundle: .module,
      comment:
        "Help of the status bar's menu of the agent, while the session restarts, closes or is restored."
    )
  }

  static let hint = Text(
    "Opens a menu: the agent's state, its history, and the agents to switch to.", bundle: .module,
    comment: "VoiceOver hint of the status bar's menu of the agent.")

  // MARK: - The menu

  /// Whether the menu opens: whenever the session has an agent. One that cannot be switched now —
  /// archived, restarting, closing, being restored — still shows its state and its history, with
  /// only Switch To greyed out.
  static func opens(for session: WorkSession) -> Bool {
    session.agent != nil
  }

  /// Opens the menu above the button, as it is now; the agents are read again meanwhile, for the
  /// next time — an agent installed since is offered then.
  private func openMenu(names: AgentLabels, canSwitch: Bool) {
    let content = AgentMenuContent(
      session: session, names: names, choices: model.agentChoices, state: stateSentence,
      canSwitch: canSwitch)
    let id = session.id
    let menu = AgentMenu.make(content) { [model] target in
      model.beginAgentSwitch(id, preselected: target)
    }
    Task { [model] in await model.refreshAgentChoices() }
    guard let view = anchor.view else { return }
    menu.userInterfaceLayoutDirection =
      layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    menu.popUp(
      positioning: nil,
      at: Self.menuOrigin(
        menu: menu.size, button: view.bounds, isFlipped: view.isFlipped,
        direction: layoutDirection),
      in: view)
  }

  /// Where the menu's top left corner goes, in the button's own coordinates: above the button, a
  /// little apart, lined up on its leading edge — its left one, or its right one in Arabic or
  /// Hebrew, where the bar is mirrored but an AppKit view's coordinates are not.
  static func menuOrigin(
    menu: NSSize, button: NSRect, isFlipped: Bool, direction: LayoutDirection
  ) -> NSPoint {
    let gap: CGFloat = 4
    let top = isFlipped ? button.minY - gap - menu.height : button.maxY + gap + menu.height
    let left = direction == .rightToLeft ? button.maxX - menu.width : button.minX
    return NSPoint(x: left, y: top)
  }

  private var stateSentence: String {
    AgentHistoryPresentation.state(
      of: model.pane(for: session.id)?.status, resolution: model.resolution(forID: session.id))
  }

}

/// The view the agent's menu opens from: SwiftUI gives a button no view of its own.
struct MenuAnchor: NSViewRepresentable {
  @MainActor
  final class Holder {
    weak var view: NSView?
  }

  let holder: Holder

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    holder.view = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    holder.view = view
  }
}
