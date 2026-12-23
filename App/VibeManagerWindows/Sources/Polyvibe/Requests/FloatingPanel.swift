#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    typealias NativeFloatingPanel = WinUIFloatingPanel
  #else
    typealias NativeFloatingPanel = GtkFloatingPanel
  #endif

  /// Shows and hides the floating panel as its model says (#497), and tells the models when the
  /// application comes to the front and leaves it, which is what the panel follows.
  @MainActor
  final class FloatingPanelController {
    private struct State: Equatable {
      var isEnabled: Bool
      var isShown: Bool
      var requests: Set<AgentRequestID>
      var form: FloatingPanelForm
    }

    let requests: RequestPalettePresentation
    private(set) var isApplicationActive = true
    private var native: NativeFloatingPanel?
    private var watch: ModelWatch<State?>?
    /// Closed by its user: it stays so until it has another reason to show.
    private var closed = false
    private var wasDue = false
    /// The requests it was last told of: one more brings it back.
    private var known: Set<AgentRequestID> = []

    init(requests: RequestPalettePresentation) {
      self.requests = requests
    }

    func start(above window: NativeWindow) {
      ApplicationActivity.observe(from: window) { [weak self] in self?.activityChanged($0) }
      watch = ModelWatch({ [requests] in
        requests.model.floatingPanel.map { panel in
          State(
            isEnabled: panel.isEnabled, isShown: panel.isShown,
            requests: Set(panel.requests.map(\.id)), form: FloatingPanelForm(requests, panel: panel)
          )
        }
      }) { [weak self] state in
        if let state { self?.show(state) }
      }
    }

    private func activityChanged(_ isActive: Bool) {
      guard isActive != isApplicationActive else { return }
      isApplicationActive = isActive
      NotificationCenter.default.post(
        name: isActive ? .desktopApplicationDidBecomeActive : .desktopApplicationWillResignActive,
        object: nil)
      // Turned on or off in the system's settings meanwhile.
      if isActive { Task { await requests.model.refreshNotificationPermission() } }
    }

    private func show(_ state: State) {
      guard state.isEnabled else {
        native?.hide()
        closed = false
        wasDue = false
        return
      }
      let panel = native ?? makePanel()
      // Under Wayland no window can be told to open without the keyboard: the panel is an ordinary
      // window, there as long as the setting is on, and only what it shows changes.
      let isDue = panel.floats ? state.isShown : true
      if isDue, !wasDue || !state.requests.isSubset(of: known) { closed = false }
      known = state.requests
      wasDue = isDue
      panel.update(state.form)
      if isDue, !closed { panel.show() } else { panel.hide() }
    }

    private func makePanel() -> NativeFloatingPanel {
      let panel = NativeFloatingPanel(title: RequestWording.pendingRequests)
      panel.onAction = { [requests] action, request in requests.perform(action, on: request) }
      panel.onClosed = { [weak self, requests] in
        guard self?.native?.floats == true else {
          // Under Wayland, opening it again could take the keyboard from another application: closed
          // there, the panel is off until its setting turns it on.
          requests.model.floatingPanel?.isEnabled = false
          return
        }
        self?.closed = true
        self?.native?.hide()
      }
      native = panel
      return panel
    }

    /// Whether it is on screen, for the interface proof.
    var isOnScreen: Bool { native?.isOnScreen ?? false }

    /// The middle of the first answer's button, for the interface proof to click: in the panel's
    /// window on Linux, on the screen on Windows, in pixels.
    var answerPoint: (x: Double, y: Double)? { native?.answerPoint }
  }
#endif
