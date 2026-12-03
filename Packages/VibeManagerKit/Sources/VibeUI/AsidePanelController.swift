import SwiftUI
import VibeDomain

/// The aside's popover and floating window (#677), the notes' own.
@MainActor
public final class AsidePanelController: SessionWidgetPanelController {
  public init(model: AppModel, frameName: String = "VibeAsidePanel") {
    super.init(
      model: model, presentation: model.asidePresentation, identifier: "aside",
      frameName: frameName)
  }

  override func popoverContent(for session: WorkSession) -> AnyView {
    AnyView(AsidePopoverContent(model: model, session: session))
  }

  override func panelContent(
    for session: WorkSession, retitle: @escaping (String) -> Void
  ) -> AnyView {
    AnyView(AsidePanelContent(model: model, session: session, retitle: retitle))
  }

  override var reattachButton: AnyView {
    AnyView(
      SessionWidgetReattachButton(identifier: "aside-reattach") { [model] in model.attachAside() })
  }

  override func title(of name: String) -> String {
    String(
      localized: "Aside · \(name)", bundle: .module,
      comment: "The title of the aside's floating window: the session's name.")
  }
  override var isOffered: Bool { model.canShowAside }
  override func detach() { model.detachAside() }
}
