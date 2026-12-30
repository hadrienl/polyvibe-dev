#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend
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
    private static let most = 520.0
    private static let foldedWidth = 300.0
    private static let foldedHeight = 150.0

    init(title: String) {
      window.title = title
      content.spacing = 10
      content.padding = WinUI.Thickness(left: 16, top: 8, right: 16, bottom: 16)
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
      dress()
      // Its text follows the scheme by itself: so do what is behind it, and its icons.
      page.actualThemeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.redraw() }
      }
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
      // Hidden, not closed: it comes back with the next request. Whichever way it is asked to close
      // (see `WindowPlacement.interceptClose`): closed for good, its next update ended the
      // application.
      WindowPlacement.holdClose(of: window) { [weak self] in
        guard let self else { return false }
        self.onClosed?()
        return true
      }
      window.appWindow.closing.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          args?.cancel = true
          self?.onClosed?()
        }
      }
    }

    private func dress() {
      NativeLook.dressSmall(window, isDark: page.actualTheme == .dark)
    }

    private func redraw() {
      dress()
      guard let form = shown else { return }
      shown = nil
      update(form)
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
      dress()
      // Hidden by its close button, it was never told that the pointer had left it, and the button
      // stayed red (as in `SettingsPresence.show`).
      SendMessageW(handle, UINT(WM_NCMOUSELEAVE), 0, 0)
      try? window.appWindow.show(false)
      // HWND_TOPMOST, a cast in C that Swift does not import.
      SetWindowPos(
        handle, HWND(bitPattern: -1), 0, 0, 0, 0,
        UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
      // What came while it was hidden has not been measured on screen.
      NativeHooks.afterIdle { [weak self] in self?.grow() }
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
      resize(handle, from: frame, to: size)
    }

    /// Taller when what it says does not fit, up to a height that leaves the screen to the others;
    /// never smaller by itself: the user may have chosen its size.
    private func grow() {
      guard isPlaced, unfolded == nil, let handle = window.getHWND() else { return }
      try? scroller.updateLayout()
      let missing = scroller.extentHeight - scroller.viewportHeight
      var frame = RECT()
      guard missing > 1, scroller.viewportHeight > 0, GetWindowRect(handle, &frame) else { return }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      let height = frame.bottom - frame.top
      var most = Int32(Self.most * scale)
      var monitor = MONITORINFO()
      monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
      if GetMonitorInfoW(MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) {
        most = min(most, monitor.rcWork.bottom - monitor.rcWork.top)
      }
      let wanted = min(height + Int32((missing * scale).rounded(.up)), most)
      guard wanted > height else { return }
      resize(handle, from: frame, to: (frame.right - frame.left, wanted))
    }

    /// Its bottom right corner stays where it is.
    private func resize(_ handle: HWND, from frame: RECT, to size: (width: Int32, height: Int32)) {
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
      if let header = header(of: form) { content.children.append(header) }
      for row in form.rows {
        switch row {
        case .line(let line): content.children.append(make(line))
        case .buttons(let buttons) where buttons.count == 1:
          content.children.append(make(buttons[0], for: form.request))
        case .buttons(let buttons):
          let line = WinUI.StackPanel()
          line.orientation = .horizontal
          line.spacing = 8
          for button in buttons { line.children.append(make(button, for: form.request)) }
          content.children.append(line)
        }
      }
      // Once its buttons are drawn: before, they are measured without their margins.
      NativeHooks.afterIdle { [weak self] in self?.grow() }
    }

    /// Whose request it is on the left; its place among the others and the icons on the right.
    private func header(of form: FloatingPanelForm) -> WinUI.Grid? {
      guard !form.header.isEmpty else { return nil }
      let grid = WinUI.Grid()
      grid.minHeight = Double(Look.toolButton)
      for isFlexible in [true, false] {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: isFlexible ? .star : .auto)
        grid.columnDefinitions.append(column)
      }
      let icons = WinUI.StackPanel()
      icons.orientation = .horizontal
      icons.spacing = 2
      if let headline = form.headline {
        let title = WinUI.TextBlock()
        title.text = headline
        title.fontSize = 16
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.textTrimming = .characterEllipsis
        title.verticalAlignment = .center
        grid.children.append(title)
      }
      if let position = form.position {
        let label = WinUI.TextBlock()
        label.text = position
        label.fontSize = 12
        label.opacity = Self.captionOpacity
        label.verticalAlignment = .center
        label.margin = WinUI.Thickness(left: 8, top: 0, right: 6, bottom: 0)
        icons.children.append(label)
      }
      for button in form.header {
        let view = make(button, for: form.request)
        if Symbol(button.action) == nil {
          view.horizontalAlignment = .left
          grid.children.append(view)
        } else {
          icons.children.append(view)
        }
      }
      WinUI.Grid.setColumn(icons, 1)
      grid.children.append(icons)
      return grid
    }

    private static var captionOpacity: Double {
      DesktopDisplay.shared.increasedContrast ? 1 : 0.7
    }

    private func make(_ line: FloatingPanelForm.Line) -> WinUI.FrameworkElement {
      let label = WinUI.TextBlock()
      label.text = line.text
      label.textWrapping = .wrap
      switch line.style {
      case .title, .heading:
        label.fontSize = 14
        label.fontWeight = UWP.FontWeight(weight: 600)
      case .body: label.fontSize = 14
      case .code:
        label.fontSize = 13
        label.fontFamily = WinUI.FontFamily("Consolas")
        let box = WinUI.Border()
        box.background = WinUI.SolidColorBrush(
          NativeLook.ink(16, isDark: page.actualTheme == .dark))
        box.cornerRadius = WinUI.CornerRadius(
          topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
        box.padding = WinUI.Thickness(left: 10, top: 8, right: 10, bottom: 8)
        box.child = label
        return box
      case .caption:
        label.fontSize = 12
        label.opacity = Self.captionOpacity
      }
      return label
    }

    private func make(
      _ button: FloatingPanelForm.Button, for request: AgentRequestID?
    ) -> WinUI.Button {
      let view = WinUI.Button()
      let isIcon = Symbol(button.action) != nil
      if let symbol = Symbol(button.action) {
        view.content = NativeLook.glyph(symbol, size: 12)
        view.width = Double(Look.toolButton)
        view.height = Double(Look.toolButton)
        view.padding = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
        NativeLook.makeBare(view)
      } else {
        // Wrapped: an option can be a sentence.
        let title = WinUI.TextBlock()
        title.text = button.title
        title.textWrapping = .wrap
        if let mark = button.mark {
          view.content = option(title, mark: mark, detail: button.help)
          view.horizontalAlignment = .stretch
          view.horizontalContentAlignment = .stretch
        } else {
          view.content = title
        }
        switch button.role {
        case .main:
          // A contrast theme has its own colours for each button.
          if !DesktopDisplay.shared.increasedContrast { NativeLook.apply(.accent, to: view) }
        case .plain: break
        case .quiet:
          NativeLook.makeSubtle(view)
          // Its words under the others', its face around them.
          view.margin = WinUI.Thickness(
            left: -Double(Look.buttonInset), top: 0, right: 0, bottom: 0)
        }
      }
      view.isEnabled = button.isEnabled
      if let help = button.help, button.mark == nil {
        WinUI.ToolTipService.setToolTip(view, help)
      }
      NativeAccessibility.setLabel(
        button.mark.map { mark in
          SpokenState.selected(
            [button.title, button.help].compactMap { $0 }.joined(separator: ", "), mark.isChosen)
        } ?? (isIcon ? button.help ?? button.title : button.title), of: view)
      let action = button.action
      if case .answer = action, firstAnswer == nil { firstAnswer = view }
      view.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.onAction?(action, request) }
      }
      return view
    }

    /// An option of a question: its mark, its words, and what is said of it under them.
    private func option(
      _ title: WinUI.TextBlock, mark: FloatingPanelForm.Button.Mark, detail: String?
    ) -> WinUI.Grid {
      let grid = WinUI.Grid()
      grid.columnSpacing = 10
      for isFlexible in [false, true] {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: isFlexible ? .star : .auto)
        grid.columnDefinitions.append(column)
      }
      let glyph = NativeLook.glyph(Symbol(mark: mark))
      glyph.foreground = WinUI.SolidColorBrush(
        NativeLook.color(
          mark.isChosen ? .accent : .secondary, isDark: page.actualTheme == .dark))
      grid.children.append(glyph)
      let words = WinUI.StackPanel()
      words.spacing = 2
      words.children.append(title)
      if let detail {
        let label = WinUI.TextBlock()
        label.text = detail
        label.textWrapping = .wrap
        label.fontSize = 12
        label.opacity = Self.captionOpacity
        words.children.append(label)
      }
      WinUI.Grid.setColumn(words, 1)
      grid.children.append(words)
      return grid
    }
  }
#endif
