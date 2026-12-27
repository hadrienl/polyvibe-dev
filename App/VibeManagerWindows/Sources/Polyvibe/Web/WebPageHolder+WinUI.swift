#if os(Windows)
  import SwiftCrossUI
  import UWP
  import VibeBrowser
  import VibeDesktopComposition
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// Gives an element that outlives its view a new parent each time the view is made: SwiftCrossUI
  /// leaves it in the view it dropped, and an element in two parents ends Polyvibe.
  @MainActor
  final class WebElementHost {
    private var last: WinUI.Grid?

    func host(_ element: WinUI.UIElement) -> WinUI.Grid {
      last?.children.clear()
      let grid = WinUI.Grid()
      grid.children.append(element)
      last = grid
      return grid
    }
  }

  /// The grid every page is in, the one in front visible.
  @MainActor
  final class WebPageHolder {
    /// A grid of its own until the engine is there: the runtime may be missing.
    let grid = WinUI.Grid()
    let host = WebElementHost()
    /// The engine's grid, once in this one. Not asked of its `parent`, which is nil as long as the
    /// panel is out of the window: put back at launch, it was added twice, which ends Polyvibe.
    private var pages: WinUI.Grid?

    func show(_ page: (any BrowserPage)?) {
      guard let page = page as? WebView2Page else {
        pages?.visibility = .collapsed
        return
      }
      adopt(page.engine.holder)
      page.engine.show(page)
    }

    private func adopt(_ pages: WinUI.Grid) {
      pages.visibility = .visible
      guard self.pages !== pages else { return }
      self.pages = pages
      grid.children.append(pages)
    }

    func focus(_ page: (any BrowserPage)?) {
      (page as? WebView2Page)?.focus()
    }

    /// How far the page goes past the window's right side: 0 when it is whole.
    var overflow: Double? {
      guard let root = grid.xamlRoot,
        let corner = try? grid.transformToVisual(nil)?.transformPoint(
          Point(x: Float(grid.actualWidth), y: 0))
      else { return nil }
      return max(0, Double(corner.x) - Double(root.size.width))
    }
  }

  /// The address field: a `TextBox` of Polyvibe's own.
  @MainActor
  final class WebAddressField {
    let box = WinUI.TextBox()
    let host = WebElementHost()
    /// Or its menu open over it.
    private(set) var isFocused = false
    private var followsMenu = false

    init(
      placeholder: String, submit: @escaping (String) -> Void,
      focusChanged: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
      box.placeholderText = placeholder
      NativeAccessibility.setLabel(placeholder, of: box)
      box.keyDown.addHandler { [weak self] _, arguments in
        guard let arguments, arguments.key == .enter else { return }
        arguments.handled = true
        MainActor.assumeIsolated { if let self { submit(self.box.text) } }
      }
      box.gotFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, !self.isFocused else { return }
          self.isFocused = true
          focusChanged(true)
        }
      }
      box.lostFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          // Its own menu has the keyboard: a text changed under it leaves nothing selected to copy.
          if let menu = self.box.contextFlyout, menu.isOpen {
            self.follow(menu, left: { focusChanged(false) })
          } else {
            self.isFocused = false
            focusChanged(false)
          }
        }
      }
    }

    /// The field is left once its menu is closed, unless the keyboard came back to it.
    private func follow(_ menu: WinUI.FlyoutBase, left: @escaping @MainActor @Sendable () -> Void) {
      guard !followsMenu else { return }
      followsMenu = true
      menu.closed.addHandler { [weak self] _, _ in
        NativeHooks.afterIdle { [weak self] in
          guard let self, self.isFocused, self.box.focusState == .unfocused else { return }
          self.isFocused = false
          left()
        }
      }
    }

    var text: String { box.text }

    func set(_ text: String) {
      if box.text != text { box.text = text }
    }

    /// Takes the keyboard, its text selected.
    func focus() {
      _ = try? box.focus(.programmatic)
      selectAll()
    }

    func selectAll() { try? box.selectAll() }
  }

  struct WebAddressView: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      panel.startAddress()
      return panel.address.host.host(panel.address.box)
    }

    func updateWinUIElement(_: WinUI.Grid, context _: Context) {
      // The address is followed by `WebPanel`, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(max(proposal.width ?? 200, 60), 32 * DesktopDisplay.shared.textScale)
    }
  }

  struct WebPageView: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      panel.start()
      return panel.holder.host.host(panel.holder.grid)
    }

    func updateWinUIElement(_: WinUI.Grid, context _: Context) {
      // The page in front is followed by `WebPanel`, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 520, proposal.height ?? 400)
    }
  }

  /// Measures the room the session and the web view share: drawn under them, as large as it.
  struct WebRoomReporter: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      let area = WinUI.Grid()
      area.isHitTestVisible = false
      WebView2Engine.studio = area
      let desktop = panel.desktop
      area.sizeChanged.addHandler { [weak area] _, _ in
        MainActor.assumeIsolated {
          guard let width = area?.actualWidth else { return }
          // Said while WinUI lays the window out: what it changes waits for the next turn.
          Task { @MainActor in desktop.roomChanged(to: width) }
        }
      }
      return area
    }

    func updateWinUIElement(_: WinUI.Grid, context _: Context) {
      // Nothing changes on it.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 10, proposal.height ?? 10)
    }
  }

  /// The panel's left edge, dragged to resize it.
  struct WebPanelEdge: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Border {
      let edge = WinUI.Border()
      // Seen by the pointer over its whole width, its line on the panel's side, where the panel's own
      // lines start.
      edge.background = WinUI.SolidColorBrush(UWP.Color(a: 1, r: 128, g: 128, b: 128))
      let line = WinUI.Border()
      line.width = 1
      line.horizontalAlignment = .right
      line.background = WinUI.SolidColorBrush(UWP.Color(a: 56, r: 128, g: 128, b: 128))
      edge.child = line
      edge.manipulationMode = .translateX
      let panel = panel
      var start = 0.0
      var moved = 0.0
      edge.manipulationStarted.addHandler { _, _ in
        MainActor.assumeIsolated {
          start = panel.width.value
          moved = 0
        }
      }
      edge.manipulationDelta.addHandler { _, arguments in
        guard let arguments else { return }
        let step = Double(arguments.delta.translation.x)
        MainActor.assumeIsolated {
          moved += step
          panel.resize(by: moved, from: start)
        }
      }
      return edge
    }

    func updateWinUIElement(_: WinUI.Border, context _: Context) {
      // Nothing changes on it.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Border, context _: Context
    ) -> ViewSize {
      ViewSize(6, proposal.height ?? 400)
    }
  }
#endif
