#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation
  import WinAppSDK
  import WinSDK
  import WinUI
  import WindowsFoundation

  /// Whether a window of this process is the system's foreground one, the floating panel's left
  /// out: it never is, opened and clicked without being activated.
  @MainActor
  enum ApplicationActivity {
    private static var changed: (@MainActor (Bool) -> Void)?
    private static var hook: HWINEVENTHOOK?

    static func observe(from _: NativeWindow, _ changed: @escaping @MainActor (Bool) -> Void) {
      self.changed = changed
      guard hook == nil else { return }
      // Called on this thread, by its message loop, each time the foreground goes to a window.
      hook = SetWinEventHook(
        DWORD(EVENT_SYSTEM_FOREGROUND), DWORD(EVENT_SYSTEM_FOREGROUND), nil,
        { _, _, _, _, _, _, _ in
          // The window in front now, not the event's: a click in the panel sends one for this
          // process, though the other application stays in front (#510).
          guard let window = GetForegroundWindow(), !ApplicationActivity.isPanel(window) else {
            return
          }
          var process: DWORD = 0
          GetWindowThreadProcessId(window, &process)
          let isOurs = process == GetCurrentProcessId()
          MainActor.assumeIsolated { ApplicationActivity.changed?(isOurs) }
        }, 0, 0, DWORD(WINEVENT_OUTOFCONTEXT))
    }

    /// The floating panel is the only window of Polyvibe that is never activated.
    private nonisolated static func isPanel(_ window: HWND) -> Bool {
      var process: DWORD = 0
      GetWindowThreadProcessId(window, &process)
      return process == GetCurrentProcessId()
        && GetWindowLongPtrW(window, GWL_EXSTYLE) & LONG_PTR(WS_EX_NOACTIVATE) != 0
    }
  }

  /// The floating panel's window on Windows: `HWND_TOPMOST`, never activated — neither when it
  /// shows nor when it is clicked — and absent from the taskbar and Alt+Tab.
  @MainActor
  final class WinUIFloatingPanel {
    var onAction: (@MainActor (FloatingPanelForm.Action, AgentRequestID?) -> Void)?
    var onClosed: (@MainActor () -> Void)?
    var onAvatar: (@MainActor () -> Void)?
    let floats = true
    private let window = WinUI.Window()
    private let page = WinUI.Grid()
    private let content = WinUI.StackPanel()
    private var shown: FloatingPanelForm?
    private var firstAnswer: WinUI.Button?
    private var isPlaced = false
    private var avatarLabel: String?

    /// The avatar, a button that folds the requests, and shows them again.
    private let avatar = WinUI.Button()
    private let picture = AvatarImageElement.make(points: WinUIFloatingPanel.avatarPoints)
    private let scroller = WinUI.ScrollViewer()
    /// The size the user left it, kept while the requests are folded and the window small.
    private var unfolded: (width: Int32, height: Int32)?

    private static let avatarPoints = 72
    /// Beside the requests: the avatar and its margins.
    private static let avatarWidth = 96.0
    private static let width = 360.0 + avatarWidth
    private static let height = 340.0
    private static let foldedWidth = 300.0
    private static let foldedHeight = 150.0

    init(title: String) {
      window.title = title
      if let resources = Application.current?.resources,
        resources.hasKey("ApplicationPageBackgroundThemeBrush"),
        let brush = resources.lookup("ApplicationPageBackgroundThemeBrush") as? WinUI.Brush
      {
        page.background = brush
      }
      content.spacing = 6
      content.padding = WinUI.Thickness(left: 12, top: 12, right: 12, bottom: 12)
      scroller.content = content
      page.children.append(scroller)
      avatar.content = picture
      avatar.padding = WinUI.Thickness(left: 4, top: 4, right: 4, bottom: 4)
      avatar.margin = WinUI.Thickness(left: 0, top: 0, right: 8, bottom: 8)
      avatar.horizontalAlignment = .right
      avatar.verticalAlignment = .bottom
      // The avatar alone, without a button's face around it.
      avatar.background = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      avatar.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      avatar.visibility = .collapsed
      // A click leaves the keyboard where it is.
      avatar.allowFocusOnInteraction = false
      // Folding removes the button that had the focus, and WinUI hands it to the avatar: no frame
      // around it, in a panel the keyboard never reaches.
      avatar.useSystemFocusVisuals = false
      avatar.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.onAvatar?() }
      }
      page.children.append(avatar)
      window.content = page
      if let presenter = window.appWindow.presenter as? WinAppSDK.OverlappedPresenter {
        presenter.isMaximizable = false
        presenter.isMinimizable = false
        presenter.isAlwaysOnTop = true
      }
      window.appWindow.isShownInSwitchers = false
      if let handle = window.getHWND() {
        let style = GetWindowLongPtrW(handle, GWL_EXSTYLE)
        SetWindowLongPtrW(
          handle, GWL_EXSTYLE, style | LONG_PTR(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW))
      }
      window.appWindow.closing.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          // Hidden, not closed: it comes back with the next request.
          args?.cancel = true
          self?.onClosed?()
        }
      }
    }

    var isOnScreen: Bool {
      guard let handle = window.getHWND() else { return false }
      return IsWindowVisible(handle)
    }

    var answerPoint: (x: Double, y: Double)? { firstAnswer.flatMap(middle) }

    var avatarPoint: (x: Double, y: Double)? {
      avatar.visibility == .visible ? middle(of: avatar) : nil
    }

    private func middle(of button: WinUI.Button) -> (x: Double, y: Double)? {
      guard isOnScreen, let handle = window.getHWND(),
        let point = try? button.transformToVisual(page).transformPoint(
          WindowsFoundation.Point(
            x: Float(button.actualWidth / 2), y: Float(button.actualHeight / 2)))
      else { return nil }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      var origin = POINT()
      ClientToScreen(handle, &origin)
      return (
        Double(origin.x) + Double(point.x) * scale, Double(origin.y) + Double(point.y) * scale
      )
    }

    func show() {
      guard let handle = window.getHWND(), !IsWindowVisible(handle) else { return }
      place(handle)
      try? window.appWindow.show(false)
      // HWND_TOPMOST, a cast in C that Swift does not import.
      SetWindowPos(
        handle, HWND(bitPattern: -1), 0, 0, 0, 0,
        UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
    }

    func hide() { try? window.appWindow.hide() }

    /// At the bottom right of the screen Polyvibe's user works on, the first time; then where the
    /// user left it.
    private func place(_ handle: HWND) {
      guard !isPlaced else { return }
      isPlaced = true
      var cursor = POINT()
      GetCursorPos(&cursor)
      var monitor = MONITORINFO()
      monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
      guard
        GetMonitorInfoW(MonitorFromPoint(cursor, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor)
      else { return }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      let width = Int32(Self.width * scale)
      let height = Int32(Self.height * scale)
      let margin = Int32(24 * scale)
      SetWindowPos(
        handle, nil, monitor.rcWork.right - width - margin,
        monitor.rcWork.bottom - height - margin, width, height,
        UINT(SWP_NOZORDER | SWP_NOACTIVATE))
      fold(shown?.elements.isEmpty ?? false)
    }

    /// The avatar as it looks now, and what a click on it does; whether it could be drawn.
    func show(_ image: DesktopAvatarImage?, label: String) -> Bool {
      let isDrawn = AvatarImageElement.show(image, in: picture, points: Self.avatarPoints)
      if isDrawn != (avatar.visibility == .visible) {
        avatar.visibility = isDrawn ? .visible : .collapsed
        scroller.margin = WinUI.Thickness(
          left: 0, top: 0, right: isDrawn ? Self.avatarWidth : 0, bottom: 0)
      }
      if label != avatarLabel {
        avatarLabel = label
        WinUI.ToolTipService.setToolTip(avatar, label)
        NativeAccessibility.setLabel(label, of: avatar)
      }
      return isDrawn
    }

    /// Small while the requests are folded, or the avatar alone, and back to its size after; the
    /// bottom right corner, where the avatar is, stays in place.
    private func fold(_ isFolded: Bool) {
      guard isPlaced, isFolded != (unfolded != nil), let handle = window.getHWND() else { return }
      var frame = RECT()
      guard GetWindowRect(handle, &frame) else { return }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      var size = (width: Int32(Self.width * scale), height: Int32(Self.height * scale))
      if isFolded {
        unfolded = (frame.right - frame.left, frame.bottom - frame.top)
        size = (Int32(Self.foldedWidth * scale), Int32(Self.foldedHeight * scale))
      } else if let unfolded {
        size = unfolded
        self.unfolded = nil
      }
      var (left, top) = (frame.right - size.width, frame.bottom - size.height)
      // Whole on its screen, its title bar first: folded, it may have been moved to an edge.
      var monitor = MONITORINFO()
      monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
      if GetMonitorInfoW(MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) {
        left = max(min(left, monitor.rcWork.right - size.width), monitor.rcWork.left)
        top = max(min(top, monitor.rcWork.bottom - size.height), monitor.rcWork.top)
      }
      SetWindowPos(
        handle, nil, left, top, size.width, size.height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }

    func update(_ form: FloatingPanelForm) {
      guard form != shown else { return }
      shown = form
      fold(form.elements.isEmpty)
      firstAnswer = nil
      content.children.clear()
      if !form.header.isEmpty {
        let row = WinUI.StackPanel()
        row.orientation = .horizontal
        row.spacing = 6
        for button in form.header { row.children.append(make(button, for: form.request)) }
        if let position = form.position {
          let label = WinUI.TextBlock()
          label.text = position
          label.verticalAlignment = .center
          row.children.append(label)
        }
        content.children.append(row)
      }
      for element in form.elements {
        switch element {
        case .line(let line): content.children.append(make(line))
        case .button(let button): content.children.append(make(button, for: form.request))
        }
      }
    }

    private func make(_ line: FloatingPanelForm.Line) -> WinUI.TextBlock {
      let label = WinUI.TextBlock()
      label.text = line.text
      label.textWrapping = .wrap
      switch line.style {
      case .title: label.fontSize = 16
      case .heading, .body: label.fontSize = 14
      case .code:
        label.fontSize = 13
        label.fontFamily = WinUI.FontFamily("Consolas")
      case .caption:
        label.fontSize = 12
        label.opacity = DesktopDisplay.shared.increasedContrast ? 1 : 0.7
      }
      return label
    }

    private func make(
      _ button: FloatingPanelForm.Button, for request: AgentRequestID?
    ) -> WinUI.Button {
      let view = WinUI.Button()
      // Wrapped: an option can be a sentence.
      let title = WinUI.TextBlock()
      title.text = button.title
      title.textWrapping = .wrap
      view.content = title
      view.isEnabled = button.isEnabled
      if let help = button.help {
        WinUI.ToolTipService.setToolTip(view, help)
      }
      NativeAccessibility.setLabel(
        button.title.count == 1 ? button.help ?? button.title : button.title, of: view)
      let action = button.action
      if case .answer = action, firstAnswer == nil { firstAnswer = view }
      view.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.onAction?(action, request) }
      }
      return view
    }
  }
#endif
