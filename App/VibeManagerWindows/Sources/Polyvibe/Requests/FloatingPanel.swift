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
      var avatar: FloatingPanelAvatar.State
    }

    /// What the avatar looks like now.
    private struct Face: Equatable {
      var image: DesktopAvatarImage?
      var expression: AvatarExpression
      var isCollapsed: Bool
    }

    let requests: RequestPalettePresentation
    private(set) var isApplicationActive = true
    private var native: NativeFloatingPanel?
    private var watch: ModelWatch<State?>?
    /// Closed by its user: it stays so until it has another reason to show.
    private var closed = false
    /// The avatar beside the requests (#510), animated while the panel is on screen.
    private let avatar: FloatingPanelAvatar
    private var faceWatch: ModelWatch<Face>?
    /// The expressions drawn so far, for the interface proof.
    private(set) var expressionsShown: Set<AvatarExpression> = []
    private var wasDue = false
    private var avatarIsShown = false
    /// The requests it was last told of: one more brings it back.
    private var known: Set<AgentRequestID> = []

    init(requests: RequestPalettePresentation) {
      self.requests = requests
      avatar = FloatingPanelAvatar(app: requests.model, reducesMotion: false)
    }

    func start(above window: NativeWindow) {
      ApplicationActivity.observe(from: window) { [weak self] in self?.activityChanged($0) }
      watch = ModelWatch({ [requests] in
        requests.model.floatingPanel.map { panel in
          State(
            isEnabled: panel.isEnabled, isShown: panel.isShown,
            requests: Set(panel.requests.map(\.id)),
            form: FloatingPanelForm(requests, panel: panel),
            avatar: FloatingPanelAvatar.State(requests.model, panel: panel))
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
        avatar.update(state.avatar, isShown: false)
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
      let isShown = isDue && !closed
      if isShown { panel.show() } else { panel.hide() }
      if isShown, !avatarIsShown { avatar.animator.reducesMotion = SystemMotion.isReduced }
      avatarIsShown = isShown
      avatar.update(state.avatar, isShown: isShown)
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
        self?.avatarIsShown = false
        self?.avatar.hidden()
      }
      panel.onAvatar = { [requests] in requests.perform(.fold, on: nil) }
      native = panel
      faceWatch = ModelWatch({ [requests, avatar] in
        let expression = avatar.animator.expression
        let images = requests.model.desktopAvatars?.inUseImages
        return Face(
          image: images?[expression] ?? images?[.neutral], expression: expression,
          isCollapsed: requests.model.floatingPanel?.isCollapsed ?? false)
      }) { [weak self, weak panel] face in
        guard let panel else { return }
        let isDrawn = panel.show(
          face.image, label: face.isCollapsed ? RequestWording.unfold : RequestWording.fold)
        if isDrawn, panel.isOnScreen { self?.expressionsShown.insert(face.expression) }
      }
      return panel
    }

    /// Whether it is on screen, for the interface proof.
    var isOnScreen: Bool { native?.isOnScreen ?? false }

    /// The middle of the first answer's button, for the interface proof to click: in the panel's
    /// window on Linux, on the screen on Windows, in pixels.
    var answerPoint: (x: Double, y: Double)? { native?.answerPoint }

    /// The middle of the avatar, in the same way.
    var avatarPoint: (x: Double, y: Double)? { native?.avatarPoint }
  }
#endif
