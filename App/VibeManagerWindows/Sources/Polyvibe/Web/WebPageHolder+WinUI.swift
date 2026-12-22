#if os(Windows)
  import SwiftCrossUI
  import UWP
  import VibeBrowser
  import WinUI
  import WinUIBackend

  /// The grid every page is in, the one in front visible.
  @MainActor
  final class WebPageHolder {
    /// A grid of its own until the engine is there: the runtime may be missing.
    let grid = WinUI.Grid()

    func show(_ page: (any BrowserPage)?) {
      let page = page as? WebView2Page
      if let page { adopt(page.engine.holder) }
      page?.engine.show(page)
      if page == nil {
        for index in 0..<(grid.children?.size ?? 0) {
          (grid.children.getAt(index) as? WinUI.Grid)?.visibility = .collapsed
        }
      }
    }

    private func adopt(_ pages: WinUI.Grid) {
      pages.visibility = .visible
      guard pages.parent == nil else { return }
      grid.children.append(pages)
    }

    func focus(_ page: (any BrowserPage)?) {
      (page as? WebView2Page)?.focus()
    }
  }

  /// The address field: a `TextBox` of Polyvibe's own.
  @MainActor
  final class WebAddressField {
    let box = WinUI.TextBox()
    private(set) var isFocused = false

    init(
      placeholder: String, submit: @escaping (String) -> Void,
      focusChanged: @escaping (Bool) -> Void
    ) {
      box.placeholderText = placeholder
      box.keyDown.addHandler { [weak self] _, arguments in
        guard let arguments, arguments.key == .enter else { return }
        arguments.handled = true
        MainActor.assumeIsolated { if let self { submit(self.box.text) } }
      }
      box.gotFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.isFocused = true
          focusChanged(true)
        }
      }
      box.lostFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.isFocused = false
          focusChanged(false)
        }
      }
    }

    func set(_ text: String) {
      if box.text != text { box.text = text }
    }

    /// Takes the keyboard, its text selected.
    func focus() {
      _ = try? box.focus(.programmatic)
      try? box.selectAll()
    }
  }

  struct WebAddressView: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.TextBox {
      panel.startAddress()
      return panel.address.box
    }

    func updateWinUIElement(_: WinUI.TextBox, context _: Context) {
      // The address is followed by `WebPanel`, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.TextBox, context _: Context
    ) -> ViewSize {
      ViewSize(max(proposal.width ?? 200, 60), 32)
    }
  }

  struct WebPageView: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      panel.start()
      return panel.holder.grid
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

  /// The panel's left edge, dragged to resize it.
  struct WebPanelEdge: WinUIElementRepresentable {
    let panel: WebPanel

    func makeWinUIElement(context _: Context) -> WinUI.Border {
      let edge = WinUI.Border()
      edge.background = WinUI.SolidColorBrush(UWP.Color(a: 40, r: 128, g: 128, b: 128))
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
