import VibeApplication
import VibeDomain

/// Where the simulators' list is on screen, as the notes and the aside are.
@MainActor
public final class DevicesPresentation: SessionWidgetPresentation {
  package init(layout: WorkspaceLayoutController) {
    super.init(
      placement: { layout.devicesPlacement }, keep: { layout.setDevicesPlacement($0) },
      size: { layout.devicesPopoverSize }, keepSize: { layout.setDevicesPopoverSize($0) })
  }

  /// The same list whichever the session: the floating window stays as it is.
  public override func selectionChanged(to sessionID: SessionID?) {
    if isPanelShown, sessionID != nil { return }
    super.selectionChanged(to: sessionID)
  }

  public override func toggle(for sessionID: SessionID) {
    super.toggle(for: active?.sessionID ?? sessionID)
  }
}
