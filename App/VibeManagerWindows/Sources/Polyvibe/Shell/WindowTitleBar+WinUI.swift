#if os(Windows)
  import SwiftCrossUI
  import UWP
  import VibeDesktopComposition
  import VibePresentation
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// A title bar drawn in the window's content (#881), and the part of it that moves the window,
  /// which WinUI is told of. Its elements are made when the window draws them: a view is made
  /// before WinUI runs.
  @MainActor
  final class TitleBarParts {
    static let height = 48.0
    /// What the window's content leaves bare at the bottom, for the interface proof (#896).
    static var bareBand: () -> Double? = { nil }

    private(set) lazy var root = WinUI.Grid()
    /// Beside the bar's controls, not under them: WinUI keeps the pointer from what is in it.
    private(set) lazy var drag = WinUI.Grid()
    /// The room of the window's own buttons.
    private lazy var buttons = WinUI.ColumnDefinition()
    var buttonsWidth: Double { buttons.width.value }
    private weak var window: NativeWindow?
    /// What `keepBottom(of:)` was given, before the window or after it.
    private weak var content: WinUI.FrameworkElement?
    /// The width at which the window was last laid out again to fill it, and whether it is about to.
    private var filledWidth: Double?
    private var isFilling = false
    /// What the window's buttons were last coloured for.
    private var dressed: (isDark: Bool, increasedContrast: Bool)?

    /// The columns before the part that moves the window, and those after it.
    func arrange(leading: [WinUI.FrameworkElement], trailing: [WinUI.FrameworkElement]) {
      func column(_ value: Double, _ unit: WinUI.GridUnitType) -> WinUI.ColumnDefinition {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: value, gridUnitType: unit)
        return column
      }
      root.height = Self.height
      let parts = leading + [drag] + trailing
      for (index, part) in parts.enumerated() {
        WinUI.Grid.setColumn(part, Int32(index))
        root.columnDefinitions.append(
          index == leading.count ? column(1, .star) : column(1, .auto))
        root.children.append(part)
      }
      // Three buttons of 46 points, until the window says.
      buttons.width = WinUI.GridLength(value: 138, gridUnitType: .pixel)
      root.columnDefinitions.append(buttons)
      root.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.fitButtons() }
      }
    }

    func attach(to window: NativeWindow) {
      guard self.window !== window else { return }
      self.window = window
      dressed = nil
      window.extendsContentIntoTitleBar = true
      window.appWindow?.titleBar?.preferredHeightOption = .tall
      try? window.setTitleBar(drag)
      fitButtons()
      window.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.alignBottom() }
      }
      // Run on the window's own thread, the main one.
      nonisolated(unsafe) let target = window
      _ = try? window.dispatcherQueue.tryEnqueue(.low) {
        MainActor.assumeIsolated { Self.layOutAgain(target) }
      }
    }

    /// After `attach(to:)`. The buttons' colours are given when they change, and not each time the
    /// window is laid out: that was a tenth of the time it takes (#924).
    func dress(_ window: NativeWindow, isDark: Bool) {
      NativeLook.dress(window, isDark: isDark)
      let contrast = DesktopDisplay.shared.increasedContrast
      if let dressed, dressed == (isDark, contrast) { return }
      guard let bar = window.appWindow?.titleBar else { return }
      NativeLook.dressButtons(bar, isDark: isDark)
      dressed = (isDark, contrast)
    }

    /// The system's title bar leaves its height to the content while SwiftCrossUI lays the window
    /// out for the first time: it keeps the height from before, and a band stays bare at the bottom
    /// until the window is resized. A window restored maximised is resized by that.
    private static func layOutAgain(_ window: NativeWindow) {
      guard let hwnd = window.getHWND(), !IsZoomed(hwnd), !IsIconic(hwnd) else { return }
      var frame = RECT()
      guard GetWindowRect(hwnd, &frame) else { return }
      let (width, height) = (frame.right - frame.left, frame.bottom - frame.top)
      let flags = UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)
      SetWindowPos(hwnd, nil, 0, 0, width, height - 1, flags)
      SetWindowPos(hwnd, nil, 0, 0, width, height, flags)
    }

    /// Keeps the bottom of the window's content in the window. Without the system's title bar, its
    /// first line of pixels is the border's: WinUI draws one fewer than the client area has.
    /// SwiftCrossUI lays out for the first count when the window is resized, for the second when
    /// the content changes, and the bar at the bottom then loses its last line. The line goes at
    /// the top instead, where the title bar is empty.
    func keepBottom(of content: WinUI.FrameworkElement) {
      self.content = content
      Self.bareBand = { [weak content] in
        guard let content, let root = content.xamlRoot else { return nil }
        return Double(root.size.height) - content.actualHeight
      }
      content.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.alignBottom() }
      }
    }

    private func alignBottom() {
      guard let content, let root = content.xamlRoot else { return }
      let excess = content.actualHeight - Double(root.size.height)
      if filledWidth != Double(root.size.width) { filledWidth = nil }
      if excess < -2 { fillLater() }
      // More than the border: a window narrower than its content, cut as it always was.
      let top = excess > 0 && excess <= 2 ? -excess : 0
      guard content.margin.top != top else { return }
      content.margin = WinUI.Thickness(left: 0, top: top, right: 0, bottom: 0)
    }

    /// A window made narrower than its content is widened by SwiftCrossUI, which counts a title bar
    /// of the system's: the window ends that much higher than what was laid out in it, a bare band
    /// at the bottom. Seen when the web view beside the session leaves its place to one in turn.
    /// Once by width: a window widened again each time would grow without end.
    private func fillLater() {
      guard !isFilling, filledWidth == nil, let window else { return }
      isFilling = true
      // Run on the window's own thread, the main one.
      nonisolated(unsafe) let target = window
      let isQueued = try? window.dispatcherQueue.tryEnqueue(.low) { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isFilling = false
          guard let content = self.content, let root = content.xamlRoot else { return }
          guard content.actualHeight < Double(root.size.height) - 2 else { return }
          self.filledWidth = Double(root.size.width)
          Self.layOutAgain(target)
        }
      }
      if isQueued != true { isFilling = false }
    }

    private func fitButtons() {
      guard let inset = window?.appWindow?.titleBar?.rightInset, inset > 0,
        let scale = root.xamlRoot?.rasterizationScale, scale > 0
      else { return }
      let width = Double(inset) / scale
      guard abs(buttons.width.value - width) >= 1 else { return }
      buttons.width = WinUI.GridLength(value: width, gridUnitType: .pixel)
    }
  }

  struct ShellTitleBarContent {
    var isSidebarShown: Bool
    var toggleSidebar: @MainActor () -> Void
    var search: @MainActor () -> Void
    var openSettings: @MainActor () -> Void
  }

  /// The main window's title bar: the sidebar's button, the requests it hides while it is folded
  /// (#922), the menus, Open Quickly, every account's quotas (#920), the aside's button (#921), the
  /// web view's (#918) and the settings, on one row with the window's own buttons.
  struct ShellTitleBar: WinUIElementRepresentable {
    @MainActor
    final class Coordinator {
      let sidebar = WinUI.Button()
      let search = WinUI.Button()
      let settings = WinUI.Button()
      let web = WinUI.Button()
      var webView: WebViewButton?
      let gauge = WinUI.Button()
      var quotas: QuotasButton?
      let asideButton = WinUI.Button()
      var aside: AsideButton?
      let hand = WinUI.Button()
      var requests: RequestsButton?
      let searchWords = WinUI.TextBlock()
      let searchKeys = WinUI.TextBlock()
      var glyphs: [WinUI.TextBlock] = []
    }

    /// Below it, Open Quickly is its icon alone; above it too, without the room for its words.
    private static let wideEnough = 944.0
    private static let searchWidth = 260.0

    let parts: TitleBarParts
    let shell: Shell
    let latest: Latest<ShellTitleBarContent>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWinUIElement(context: Context) -> WinUI.Grid {
      let coordinator = context.coordinator
      let menu = ShellMenuBar.make(menus: shell.menus)
      menu.verticalAlignment = .center

      icon(.sidebar, in: coordinator.sidebar, coordinator) { [latest] in
        latest.value.toggleSidebar()
      }
      coordinator.sidebar.margin = WinUI.Thickness(left: 6, top: 0, right: 4, bottom: 0)
      icon(.settings, in: coordinator.settings, coordinator) { [latest] in
        latest.value.openSettings()
      }
      coordinator.settings.margin = WinUI.Thickness(left: 4, top: 0, right: 4, bottom: 0)
      name(coordinator.settings, SettingsForm.windowTitle.string)

      fillSearch(coordinator)
      var trailing: [WinUI.FrameworkElement] = [coordinator.search, coordinator.settings]
      let model = shell.environment.appModel
      if shell.web != nil {
        icon(.web, in: coordinator.web, coordinator) { model.toggleWebView() }
        coordinator.web.margin = WinUI.Thickness(left: 4, top: 0, right: 0, bottom: 0)
        coordinator.webView = WebViewButton(coordinator.web, shell: shell)
        trailing.insert(coordinator.web, at: 1)
      }
      Self.shape(coordinator.asideButton)
      let asideSlot = WinUI.Grid()
      asideSlot.verticalAlignment = .center
      asideSlot.margin = WinUI.Thickness(left: 4, top: 0, right: 0, bottom: 0)
      coordinator.aside = AsideButton(
        coordinator.asideButton, in: asideSlot, screen: shell.aside)
      trailing.insert(asideSlot, at: 1)
      if let quotas = QuotasButton.make(coordinator.gauge, model: model) {
        Self.shape(coordinator.gauge)
        coordinator.gauge.margin = WinUI.Thickness(left: 4, top: 0, right: 0, bottom: 0)
        coordinator.quotas = quotas
        trailing.insert(coordinator.gauge, at: 1)
      }
      let requests = RequestsButton(coordinator.hand, model: model)
      coordinator.hand.margin = WinUI.Thickness(left: 0, top: 0, right: 4, bottom: 0)
      coordinator.requests = requests
      parts.arrange(
        leading: [coordinator.sidebar, coordinator.hand, menu], trailing: trailing)
      let share: @MainActor () -> Void = { [weak coordinator, weak menu, weak parts] in
        guard let coordinator, let menu, let parts, parts.root.actualWidth > 0 else { return }
        Self.fit(
          coordinator, to: parts.root.actualWidth, menus: menu.actualWidth,
          buttons: parts.buttonsWidth)
      }
      parts.root.sizeChanged.addHandler { _, _ in MainActor.assumeIsolated { share() } }
      // Its titles are measured after the first size of the bar.
      menu.sizeChanged.addHandler { _, _ in MainActor.assumeIsolated { share() } }
      requests.resized = share
      return parts.root
    }

    private func icon(
      _ symbol: Symbol, in button: WinUI.Button, _ coordinator: Coordinator,
      _ action: @escaping @MainActor () -> Void
    ) {
      let glyph = NativeLook.glyph(symbol)
      coordinator.glyphs.append(glyph)
      button.content = glyph
      Self.shape(button)
      button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
    }

    private static func shape(_ button: WinUI.Button) {
      button.width = 40
      button.height = 36
      button.padding = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      button.verticalAlignment = .center
    }

    /// Drawn as a search box, which it opens.
    private func fillSearch(_ coordinator: Coordinator) {
      let glyph = NativeLook.glyph(.search, size: 14)
      coordinator.glyphs.append(glyph)
      coordinator.searchWords.text = QuickOpenForm.title
      coordinator.searchKeys.text = DesktopShortcut.command("p").description
      coordinator.searchKeys.fontSize = 12
      for block in [coordinator.searchWords, coordinator.searchKeys] {
        block.verticalAlignment = .center
        block.textTrimming = .characterEllipsis
      }
      let row = WinUI.Grid()
      row.columnSpacing = 10
      for unit in [WinUI.GridUnitType.auto, .star, .auto] {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: unit)
        row.columnDefinitions.append(column)
      }
      for (index, part) in [glyph, coordinator.searchWords, coordinator.searchKeys].enumerated() {
        WinUI.Grid.setColumn(part, Int32(index))
        row.children.append(part)
      }
      let button = coordinator.search
      button.content = row
      button.height = 32
      button.width = Self.searchWidth
      button.padding = WinUI.Thickness(left: 11, top: 0, right: 11, bottom: 0)
      button.horizontalContentAlignment = .stretch
      button.verticalAlignment = .center
      name(button, QuickOpenForm.title)
      button.click.addHandler { [latest] _, _ in
        MainActor.assumeIsolated { latest.value.search() }
      }
    }

    /// The least left to move the window by.
    private static let dragWidth = 24.0

    /// Where the menus of a long language would push the last buttons under the window's own: Open
    /// Quickly loses its words, then the requests theirs, whose count stays; then Open Quickly goes,
    /// then the web view's button, both in the menus. Last, while requests wait, the sidebar's: it is
    /// in the menus, and the requests' button unfolds the sidebar. The quotas, the aside and the
    /// settings are nowhere else.
    private static func fit(
      _ coordinator: Coordinator, to width: Double, menus: Double, buttons: Double
    ) {
      // The sidebar's, the settings', the aside's and the quotas' buttons with their margins.
      let kept = 50.0 + 48 + 44 + (coordinator.quotas == nil ? 0 : 44)
      var room = width - buttons - menus - kept - dragWidth
      let web = coordinator.webView == nil ? 0.0 : 44
      if let requests = coordinator.requests, requests.isShown {
        let full = requests.fullWidth
        let hasWords = room >= full + 40 + web
        requests.setCompact(!hasWords)
        room -= hasWords ? full : requests.compactWidth
      }
      let isTight = room < 0 && coordinator.requests?.isShown == true
      let sidebar: WinUI.Visibility = isTight ? .collapsed : .visible
      if coordinator.sidebar.visibility != sidebar { coordinator.sidebar.visibility = sidebar }
      let search: WinUI.Visibility = room >= 40 + web ? .visible : .collapsed
      if coordinator.search.visibility != search { coordinator.search.visibility = search }
      let webShown: WinUI.Visibility = room >= web ? .visible : .collapsed
      if coordinator.web.visibility != webShown { coordinator.web.visibility = webShown }

      let isWide = width >= wideEnough && room >= searchWidth + web
      let words: WinUI.Visibility = isWide ? .visible : .collapsed
      guard coordinator.searchWords.visibility != words else { return }
      coordinator.searchWords.visibility = words
      coordinator.searchKeys.visibility = words
      coordinator.search.width = isWide ? searchWidth : 40
    }

    private func name(_ button: WinUI.Button, _ title: String) {
      NativeAccessibility.setLabel(title, of: button)
      WinUI.ToolTipService.setToolTip(button, title)
    }

    func updateWinUIElement(_: WinUI.Grid, context: Context) {
      let coordinator = context.coordinator
      let isDark = context.environment.colorScheme == .dark
      name(
        coordinator.sidebar, DesktopMenus.sidebarTitle(isShown: latest.value.isSidebarShown))
      let buttons = [
        coordinator.sidebar, coordinator.hand, coordinator.gauge, coordinator.asideButton,
        coordinator.web, coordinator.settings,
      ]
      for button in buttons { NativeLook.makeSubtle(button) }
      coordinator.quotas?.paint(isDark: isDark)
      coordinator.aside?.paint(isDark: isDark)
      coordinator.requests?.paint(isDark: isDark)
      let text = WinUI.SolidColorBrush(NativeLook.textColor(isDark: isDark))
      let faded = WinUI.SolidColorBrush(NativePalette.color(.secondary, isDark: isDark))
      for glyph in coordinator.glyphs { glyph.foreground = text }
      coordinator.searchWords.foreground = faded
      coordinator.searchKeys.foreground = faded
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, TitleBarParts.height)
    }
  }

  /// A window's title alone, over its own surface.
  struct PlainTitleBar: WinUIElementRepresentable {
    let parts: TitleBarParts
    let title: String

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      let words = WinUI.TextBlock()
      words.text = title
      words.fontSize = 12
      words.verticalAlignment = .center
      words.margin = WinUI.Thickness(left: 16, top: 0, right: 16, bottom: 0)
      // The window has that name already.
      WinUI.AutomationProperties.setAccessibilityView(words, .raw)
      parts.drag.children.append(words)
      parts.arrange(leading: [], trailing: [])
      return parts.root
    }

    func updateWinUIElement(_: WinUI.Grid, context: Context) {
      (parts.drag.children[0] as? WinUI.TextBlock)?.foreground = WinUI.SolidColorBrush(
        NativeLook.textColor(isDark: context.environment.colorScheme == .dark))
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, TitleBarParts.height)
    }
  }
#endif
