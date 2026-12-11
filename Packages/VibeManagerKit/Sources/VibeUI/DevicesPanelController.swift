import SwiftUI
import VibeApplication
import VibeDomain

/// Where the simulators' list is on screen, as the notes and the aside are.
@MainActor
public final class DevicesPresentation: SessionWidgetPresentation {
  init(layout: WorkspaceLayoutController) {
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

/// The simulators' popover and floating window.
@MainActor
public final class DevicesPanelController: SessionWidgetPanelController {
  public init(model: AppModel, frameName: String = "VibeDevicesPanel") {
    super.init(
      model: model, presentation: model.devicesPresentation, identifier: "devices",
      frameName: frameName)
  }

  override func popoverContent(for session: WorkSession) -> AnyView {
    AnyView(DevicesPopoverContent(model: model))
  }

  override func panelContent(
    for session: WorkSession, retitle: @escaping (String) -> Void
  ) -> AnyView {
    AnyView(
      DevicesList(model: model, interval: .seconds(3)).padding(.top, 4).frame(
        minWidth: 220, minHeight: 120))
  }

  override var reattachButton: AnyView {
    AnyView(
      SessionWidgetReattachButton(identifier: "devices-reattach") { [model] in
        model.attachDevices()
      })
  }

  override func title(of name: String) -> String {
    String(localized: "Simulators", bundle: .module)
  }

  override var isOffered: Bool { model.isWebViewAvailable }
  override func detach() { model.detachDevices() }
}

private struct DevicesPopoverContent: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        HStack(spacing: 8) {
          Text("Simulators", bundle: .module).font(.headline)
          Spacer(minLength: 8)
        }
        .sessionWidgetHandle(of: model.devicesPresentation)
        SessionWidgetDetachButton(identifier: "devices-detach") { model.detachDevices() }
      }
      .sessionWidgetHeader()
      DevicesList(model: model)
    }
  }
}

private struct DevicesList: View {
  let model: AppModel
  var interval: Duration = .seconds(1)

  var body: some View {
    ScrollView {
      DeviceMirrorPicker(interval: interval) { [weak model] udid, name in
        guard let model else { return }
        // The floating window stays, for another one.
        model.devicesPresentation.popoverClosed()
        guard let url = URL(string: "vibe-device://\(udid)") else { return }
        model.openDeviceTab(url, title: name)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .disabled(!model.isWebViewAvailable)
    }
  }
}

extension AppModel {
  /// The toolbar's Simulators button.
  public func toggleDevices() {
    guard !devicesPresentation.ignoresPress else { return }
    guard isWebViewAvailable, let id = selectedSessionID else {
      devicesPresentation.dismiss()
      return
    }
    devicesPresentation.toggle(for: id)
  }

  public func detachDevices() { moveDevices(to: .panel) }
  public func attachDevices() { moveDevices(to: .popover) }

  private func moveDevices(to placement: SessionWidgetPlacement) {
    guard let id = selectedSessionID else { return }
    devicesPresentation.show(for: id, placement: placement)
  }
}
