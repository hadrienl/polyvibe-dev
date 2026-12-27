#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// A tab's button on Windows (#820): WinUI's own, with a plain title, which takes the colour of
  /// the button's state. SwiftCrossUI's gives its label the colour of the state it is leaving: the
  /// tab in front was black on the accent colour.
  ///
  /// A button keeps its presses from the handlers of `PointerPressed`: they are read here, where
  /// WinUI gives them to the control itself.
  final class DrawerTabControl: WinUI.ToggleButton {
    enum Pointer { case pressed, moved, released, cancelled }
    var pointer: (@MainActor (Pointer, Double) -> Void)?
    /// What `content` was given: WinUI does not give a text back as a `String`.
    var title = ""
    /// Its colours whether it is the one in front or not: the shape around it and its cross says so,
    /// not WinUI's accent. A contrast theme has no such shade: a line around the tab in front.
    let words = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    let stroke = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    let shade = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))

    func dress() {
      let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      _ = resources.insert("ToggleButtonBackground", clear)
      _ = resources.insert("ToggleButtonBackgroundChecked", clear)
      for state in ["PointerOver", "Pressed"] {
        _ = resources.insert("ToggleButtonBackground" + state, shade)
        _ = resources.insert("ToggleButtonBackgroundChecked" + state, shade)
      }
      for state in ["", "PointerOver", "Pressed"] {
        _ = resources.insert("ToggleButtonBorderBrush" + state, clear)
        _ = resources.insert("ToggleButtonBorderBrushChecked" + state, stroke)
        _ = resources.insert("ToggleButtonForeground" + state, words)
        _ = resources.insert("ToggleButtonForegroundChecked" + state, words)
      }
    }

    private func tell(_ kind: Pointer, _ args: WinUI.PointerRoutedEventArgs?) {
      // In the window's coordinates, as the middles of the tabs.
      guard let point = try? args?.getCurrentPoint(nil) else { return }
      let x = Double(point.position.x)
      if kind == .moved || kind == .pressed, point.properties?.isLeftButtonPressed != true {
        return
      }
      MainActor.assumeIsolated { pointer?(kind, x) }
    }

    override func onPointerPressed(_ e: WinUI.PointerRoutedEventArgs!) throws {
      tell(.pressed, e)
      try super.onPointerPressed(e)
    }

    override func onPointerMoved(_ e: WinUI.PointerRoutedEventArgs!) throws {
      tell(.moved, e)
      try super.onPointerMoved(e)
    }

    override func onPointerReleased(_ e: WinUI.PointerRoutedEventArgs!) throws {
      // Before the button lets go of the pointer, which cancels.
      tell(.released, e)
      try super.onPointerReleased(e)
    }

    override func onPointerCaptureLost(_ e: WinUI.PointerRoutedEventArgs!) throws {
      MainActor.assumeIsolated { pointer?(.cancelled, 0) }
      try super.onPointerCaptureLost(e)
    }
  }

  /// SwiftCrossUI keeps the first value of a native view: the tab is read by its identifier, at
  /// each update.
  struct DrawerTabToggle: WinUIElementRepresentable {
    let screen: TerminalsScreen
    let id: TerminalID
    let startRenaming: @MainActor () -> Void

    private var isActive: Bool { screen.snapshot.value?.drawer?.activeID == id }

    func makeWinUIElement(context _: Context) -> DrawerTabControl {
      let control = DrawerTabControl()
      control.dress()
      let drag = screen.tabDrag
      drag.place(id) { [weak control] in
        control.flatMap { NativeDrawerTab.point(of: $0, x: 0.5, y: 0.5) }
      }
      control.pointer = { [weak drag, id] kind, x in
        switch kind {
        case .pressed: drag?.press(id, at: x)
        case .moved: drag?.drag(id, to: x)
        case .released: drag?.release(id, at: x)
        case .cancelled: drag?.cancel()
        }
      }
      control.click.addHandler { [weak control, weak screen, id] _, _ in
        MainActor.assumeIsolated {
          guard let screen else { return }
          let isActive = screen.snapshot.value?.drawer?.activeID == id
          // The click turned it over: the tab in front stays there.
          if isActive { control?.isChecked = true }
          if !isActive { screen.model.selectedDrawer?.activate(id) }
        }
      }
      control.doubleTapped.addHandler { [startRenaming] _, _ in
        MainActor.assumeIsolated { NativeHooks.afterIdle { startRenaming() } }
      }
      NativeInput.observeFiles(of: control, zone: { nil }) { [weak screen, id] files, _ in
        screen?.dropFiles(files, on: .side(id)) ?? false
      }
      return control
    }

    func updateWinUIElement(_ control: DrawerTabControl, context: Context) {
      let isDark = context.environment.colorScheme == .dark
      control.words.color = NativeLook.textColor(isDark: isDark)
      control.shade.color = NativeLook.ink(10, isDark: isDark)
      control.stroke.color =
        DesktopDisplay.shared.increasedContrast
        ? NativeLook.strokeColor(isDark: isDark) : UWP.Color(a: 0, r: 0, g: 0, b: 0)
      guard let tab = screen.snapshot.value?.drawer?.tabs.first(where: { $0.id == id }) else {
        return
      }
      let title = DrawerSnapshot.tabTitle(tab.title) + TerminalMark.of(tab.news)
      if control.title != title {
        control.title = title
        control.content = title
      }
      // Measured next, at its own size: SwiftCrossUI may keep the one it gave the last title.
      control.width = .nan
      control.height = .nan
      if control.isChecked != isActive { control.isChecked = isActive }
      NativeAccessibility.setLabel(TerminalWords.spoken(tab), of: control)
    }

    /// The title's own size with the button's padding and border around it: WinUI measured a tab
    /// just opened or renamed about 10 points too narrow, and its last letters were cut. Never less
    /// than a tab one can aim at.
    func sizeThatFits(
      _: ProposedViewSize, winUIElement control: DrawerTabControl, context _: Context
    ) -> ViewSize {
      let title = TextBlock()
      title.text = control.title
      title.fontSize = control.fontSize
      title.fontWeight = control.fontWeight
      try? title.measure(WindowsFoundation.Size(width: .infinity, height: .infinity))
      let size = title.desiredSize
      // WinUI's own values, which a button does not give before it is drawn.
      return ViewSize(
        max(Double(size.width).rounded(.up) + 11 + 11 + 2, 88),
        Double(size.height).rounded(.up) + 5 + 6 + 2)
    }
  }

  @MainActor
  enum NativeDrawerTab {
    /// Where a script puts the pointer to be over a tab: in the screen's pixels.
    static func pointer(at place: (x: Double, y: Double), in window: NativeWindow) -> [Double] {
      guard let handle = window.getHWND() else { return [] }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      var origin = POINT()
      ClientToScreen(handle, &origin)
      return [Double(origin.x) + place.x * scale, Double(origin.y) + place.y * scale]
    }

    static func windowHeight(of element: WinUI.FrameworkElement) -> Double? {
      element.xamlRoot.map { Double($0.size.height) }
    }

    /// A point of the element, as fractions of its size, in the window's coordinates.
    static func point(
      of element: WinUI.FrameworkElement, x: Double, y: Double
    ) -> (x: Double, y: Double)? {
      guard element.xamlRoot != nil,
        let point = try? element.transformToVisual(nil)?.transformPoint(
          Point(x: Float(element.actualWidth * x), y: Float(element.actualHeight * y)))
      else { return nil }
      return (Double(point.x), Double(point.y))
    }
  }
#endif
