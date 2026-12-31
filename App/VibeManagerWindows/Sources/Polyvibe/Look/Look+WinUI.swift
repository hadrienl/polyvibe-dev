#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import WinAppSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// What the look asks of WinUI 3 directly (#881).
  @MainActor
  enum NativeLook {
    static let symbolFont = "Segoe Fluent Icons, Segoe MDL2 Assets"

    static func color(_ color: ThemeColor) -> UWP.Color {
      func byte(_ value: Double) -> UInt8 { UInt8((value * 255).rounded()) }
      return UWP.Color(a: 255, r: byte(color.red), g: byte(color.green), b: byte(color.blue))
    }

    static func color(_ surface: DesktopSurface, isDark: Bool) -> UWP.Color {
      color(
        surface.color(
          on: .windows, isDark: isDark,
          increasedContrast: DesktopDisplay.shared.increasedContrast))
    }

    static func strokeColor(isDark: Bool) -> UWP.Color {
      color(
        DesktopSurface.stroke(
          on: .windows, isDark: isDark,
          increasedContrast: DesktopDisplay.shared.increasedContrast))
    }

    static func textColor(isDark: Bool) -> UWP.Color {
      isDark ? UWP.Color(a: 255, r: 255, g: 255, b: 255) : UWP.Color(a: 255, r: 26, g: 26, b: 26)
    }

    static func color(_ tone: SymbolTone, isDark: Bool) -> UWP.Color {
      switch tone {
      case .primary: textColor(isDark: isDark)
      case .secondary: NativePalette.color(.secondary, isDark: isDark)
      case .accent: NativePalette.color(.accent, isDark: isDark)
      case .warning: NativePalette.color(.warning, isDark: isDark)
      case .white: UWP.Color(a: 255, r: 255, g: 255, b: 255)
      case .onAccent:
        isDark ? UWP.Color(a: 255, r: 0, g: 0, b: 0) : UWP.Color(a: 255, r: 255, g: 255, b: 255)
      }
    }

    /// A glyph, left out of the tree of UI Automation: what it stands for is said beside it.
    static func glyph(_ symbol: Symbol, size: Double = 16) -> WinUI.TextBlock {
      let block = WinUI.TextBlock()
      block.fontFamily = WinUI.FontFamily(symbolFont)
      block.isTextScaleFactorEnabled = false
      block.horizontalAlignment = .center
      block.verticalAlignment = .center
      WinUI.AutomationProperties.setAccessibilityView(block, .raw)
      show(symbol, size: size, in: block)
      return block
    }

    static func show(_ symbol: Symbol, size: Double, in block: WinUI.TextBlock) {
      if block.text != symbol.glyph { block.text = symbol.glyph }
      if block.fontSize != size { block.fontSize = size }
    }

    static func apply(_ look: ButtonLook, to button: WinUI.Button) {
      switch look {
      case .standard: break
      case .accent: NativeHooks.applyAccentStyle(to: button)
      case .subtle: makeSubtle(button)
      }
    }

    /// The words of a button whose content SwiftCrossUI lays out stood a point and a half under its
    /// middle: a point higher, they are where WinUI's own buttons have theirs. An icon is a text too,
    /// in the middle already: only SwiftCrossUI's have this way of stacking lines.
    static func centerWords(of button: WinUI.Button) {
      centerWords(in: button.content as? WinUI.UIElement)
    }

    private static func centerWords(in element: WinUI.UIElement?) {
      if let words = element as? WinUI.TextBlock, words.lineStackingStrategy == .blockLineHeight {
        words.margin = WinUI.Thickness(left: 0, top: -1, right: 0, bottom: 0)
      }
      guard let children = (element as? WinUI.Panel)?.children else { return }
      for index in 0..<children.count { centerWords(in: children[index]) }
    }

    static func makeSubtle(firstButtonIn element: WinUI.FrameworkElement) {
      guard let button = button(in: element) else { return }
      makeSubtle(button)
      // SwiftCrossUI drops the fraction of a point of the width it measures, and the borders are
      // rounded to whole pixels: at 125 and 150 %, the last word gave way to an ellipsis.
      if let words = button.content as? WinUI.TextBlock {
        words.textWrapping = .noWrap
        words.textTrimming = .none
        words.margin = WinUI.Thickness(left: 0, top: 0, right: -3, bottom: 0)
      }
    }

    private static func button(in element: WinUI.UIElement?) -> WinUI.Button? {
      if let button = element as? WinUI.Button { return button }
      guard let children = (element as? WinUI.Panel)?.children else { return nil }
      for index in 0..<children.count {
        if let found = button(in: children[index]) { return found }
      }
      return nil
    }

    /// The composer's field, in the card it shares with its buttons: no box of its own, but the line
    /// that says it has the keyboard.
    static func makeFrameless(_ box: WinUI.TextBox) {
      let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      for state in ["", "PointerOver", "Focused", "Disabled"] {
        _ = box.resources.insert("TextControlBackground" + state, clear)
        _ = box.resources.insert("TextControlBorderBrush" + state, clear)
      }
      // SwiftCrossUI clears it too: WinUI's own comes back.
      box.resources.remove("TextControlBorderBrushFocused")
      box.background = clear
      box.borderBrush = clear
      box.padding = WinUI.Thickness(left: 10, top: 8, right: 10, bottom: 4)
    }

    /// WinUI's own box around a field of several lines, its margins and its colours at rest, under the
    /// pointer and with the keyboard: SwiftCrossUI takes them away, and the text touched the border.
    static func makeBoxed(_ field: WinUI.FrameworkElement) {
      // Handed the field at each update: done once.
      guard let box = field as? WinUI.TextBox, box.padding.left == 0 else { return }
      for name in [
        "TextControlBackgroundPointerOver", "TextControlBackgroundFocused",
        "TextControlBorderBrushFocused",
      ] where box.resources.hasKey(name) {
        box.resources.remove(name)
      }
      try? box.clearValue(WinUI.Control.backgroundProperty)
      try? box.clearValue(WinUI.Control.paddingProperty)
      WinUI.ScrollViewer.setVerticalScrollBarVisibility(box, .auto)
    }

    /// Bare at rest; the pointer brings WinUI's own shades back, without their border.
    static func makeSubtle(_ button: WinUI.Button) {
      let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      button.background = clear
      button.borderBrush = clear
      // At each update: `hasKey` answers for WinUI's own resources too, not for the button's alone.
      guard let resources = button.resources else { return }
      for state in ["PointerOver", "Pressed", "Disabled"] {
        _ = resources.insert("ButtonBorderBrush\(state)", clear)
      }
      _ = resources.insert("ButtonBackgroundDisabled", clear)
    }

    /// The same with the lighter shades of a toolbar's button under the pointer.
    static func makeBare(_ button: WinUI.Button) {
      makeSubtle(button)
      let isDark = button.actualTheme == .dark
      for (state, alpha) in [("PointerOver", isDark ? 15 : 9), ("Pressed", isDark ? 10 : 6)] {
        _ = button.resources?.insert(
          "ButtonBackground\(state)",
          WinUI.SolidColorBrush(ink(UInt8(alpha), isDark: isDark)))
      }
    }

    static func makeIcon(
      _ symbol: Symbol, side: Int, name: String, firstButtonIn element: WinUI.FrameworkElement
    ) {
      guard let button = button(in: element) else { return }
      makeSubtle(button)
      button.padding = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      button.minHeight = Double(side)
      button.content = glyph(symbol, size: side > Look.rowButton ? 16 : 14)
      NativeAccessibility.setLabel(name, of: button)
    }

    /// Mica behind the whole window, its title bar included, as Windows 11's applications have it.
    /// WinUI puts a plain colour in its place where the system does not draw it: transparency
    /// turned off, a remote session, Windows 10. A contrast theme keeps the plain colours.
    ///
    /// Asked at each update: SwiftCrossUI paints the window's content over it each time.
    static func dress(_ window: NativeWindow, isDark: Bool) {
      showBackdrop(of: window, isDark: isDark)
    }

    /// The colours of the window's own buttons, which stay until others are given.
    static func dressButtons(_ bar: WinAppSDK.AppWindowTitleBar, isDark: Bool) {
      let clear = UWP.Color(a: 0, r: 0, g: 0, b: 0)
      let text = textColor(isDark: isDark)
      let faded = NativePalette.color(.secondary, isDark: isDark)
      let over = ink(isDark ? 15 : 10, isDark: isDark)
      bar.buttonBackgroundColor = clear
      bar.buttonForegroundColor = text
      bar.buttonInactiveBackgroundColor = clear
      bar.buttonInactiveForegroundColor = faded
      bar.buttonHoverBackgroundColor = over
      bar.buttonHoverForegroundColor = text
      bar.buttonPressedBackgroundColor = over
      bar.buttonPressedForegroundColor = faded
    }

    private static func showBackdrop(of window: NativeWindow, isDark: Bool) {
      if window.systemBackdrop == nil { window.systemBackdrop = WinUI.MicaBackdrop() }
      if let root = window.content as? WinUI.Panel {
        root.background =
          DesktopDisplay.shared.increasedContrast
          ? WinUI.SolidColorBrush(color(.window, isDark: isDark)) : nil
      }
    }

    /// A small window, under Windows' own title bar: that one is not see-through, and takes the
    /// colour nearest to Mica's.
    static func dressSmall(_ window: NativeWindow, isDark: Bool) {
      showBackdrop(of: window, isDark: isDark)
      guard let bar = window.appWindow?.titleBar else { return }
      let behind = color(.window, isDark: isDark)
      let text = textColor(isDark: isDark)
      let faded = NativePalette.color(.secondary, isDark: isDark)
      bar.backgroundColor = behind
      bar.foregroundColor = text
      bar.inactiveBackgroundColor = behind
      bar.inactiveForegroundColor = faded
      bar.buttonBackgroundColor = behind
      bar.buttonForegroundColor = text
      bar.buttonInactiveBackgroundColor = behind
      bar.buttonInactiveForegroundColor = faded
    }

    /// The text's colour, faint: a shade over whatever is behind.
    static func ink(_ alpha: UInt8, isDark: Bool) -> UWP.Color {
      let value: UInt8 = isDark ? 255 : 0
      return UWP.Color(a: alpha, r: value, g: value, b: value)
    }

    /// What a surface is filled with. The window's and the sidebar's are Mica itself; the page over
    /// them is WinUI's `LayerFillColorDefault`, which lets it through.
    static func fill(_ surface: DesktopSurface, isDark: Bool) -> WinUI.Brush? {
      guard !DesktopDisplay.shared.increasedContrast else {
        return WinUI.SolidColorBrush(color(surface, isDark: isDark))
      }
      switch surface {
      case .window, .sidebar: return nil
      case .content:
        return WinUI.SolidColorBrush(
          isDark
            ? UWP.Color(a: 76, r: 58, g: 58, b: 58) : UWP.Color(a: 128, r: 255, g: 255, b: 255))
      case .card: return WinUI.SolidColorBrush(color(.card, isDark: isDark))
      }
    }
  }

  struct NativeSymbol: WinUIElementRepresentable {
    let latest: Latest<SymbolAppearance>

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      let box = WinUI.Grid()
      box.children.append(NativeLook.glyph(latest.value.symbol, size: latest.value.size))
      // Over a field, a click goes to the field.
      box.isHitTestVisible = false
      return box
    }

    func updateWinUIElement(_ box: WinUI.Grid, context: Context) {
      guard let block = box.children[0] as? WinUI.TextBlock else { return }
      NativeLook.show(latest.value.symbol, size: latest.value.size, in: block)
      block.foreground = WinUI.SolidColorBrush(
        NativeLook.color(latest.value.tone, isDark: context.environment.colorScheme == .dark))
      box.opacity = context.environment.isEnabled ? 1 : 0.4
    }

    func sizeThatFits(
      _: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(latest.value.size, latest.value.size)
    }
  }

  struct NativeSurface: WinUIElementRepresentable {
    let kind: Latest<SurfaceKind>

    func makeWinUIElement(context _: Context) -> WinUI.Border {
      let border = WinUI.Border()
      if kind.value == .card {
        border.cornerRadius = WinUI.CornerRadius(
          topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
        border.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      } else if kind.value == .fill(.content) {
        // A layer over the window, as WinUI's navigation view draws the page beside its list.
        border.cornerRadius = WinUI.CornerRadius(
          topLeft: 8, topRight: 0, bottomRight: 0, bottomLeft: 0)
        border.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 0, bottom: 0)
      }
      return border
    }

    func updateWinUIElement(_ border: WinUI.Border, context: Context) {
      let isDark = context.environment.colorScheme == .dark
      let stroke = NativeLook.strokeColor(isDark: isDark)
      switch kind.value {
      case .fill(let surface):
        border.background = NativeLook.fill(surface, isDark: isDark)
        border.borderBrush = WinUI.SolidColorBrush(stroke)
      case .card:
        border.background = WinUI.SolidColorBrush(NativeLook.color(.card, isDark: isDark))
        border.borderBrush = WinUI.SolidColorBrush(stroke)
      case .stroke:
        border.background = WinUI.SolidColorBrush(stroke)
      }
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Border, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 0, proposal.height ?? 0)
    }
  }

  /// WinUI's `ListView`, whose rows and selection Windows' own Settings has.
  struct NativeNavigationList: WinUIElementRepresentable {
    @MainActor
    final class Coordinator {
      var shown: [NavigationLine] = []
      var glyphs: [WinUI.TextBlock] = []
      var headers: [WinUI.TextBlock] = []
      /// The list is being changed from the model: what it says of it is not the user's.
      var applying = false
    }

    let latest: Latest<NavigationContent>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWinUIElement(context: Context) -> WinUI.ListView {
      let list = WinUI.ListView()
      list.selectionMode = .single
      list.padding = WinUI.Thickness(left: 0, top: 4, right: 0, bottom: 8)
      let coordinator = context.coordinator
      list.selectionChanged.addHandler { [latest, coordinator, weak list] _, _ in
        MainActor.assumeIsolated {
          guard let list, !coordinator.applying else { return }
          let index = Int(list.selectedIndex)
          guard coordinator.shown.indices.contains(index),
            coordinator.shown[index].symbol != nil
          else { return }
          latest.value.select(coordinator.shown[index].id)
        }
      }
      return list
    }

    func updateWinUIElement(_ list: WinUI.ListView, context: Context) {
      let coordinator = context.coordinator
      let content = latest.value
      let isDark = context.environment.colorScheme == .dark
      coordinator.applying = true
      defer { coordinator.applying = false }
      list.requestedTheme = isDark ? .dark : .light
      if WinUI.AutomationProperties.getName(list) != content.name {
        WinUI.AutomationProperties.setName(list, content.name)
      }
      if coordinator.shown != content.lines {
        coordinator.shown = content.lines
        coordinator.glyphs = []
        coordinator.headers = []
        list.items.clear()
        for line in content.lines { list.items.append(item(line, coordinator)) }
      }
      let text = WinUI.SolidColorBrush(NativeLook.textColor(isDark: isDark))
      let faded = WinUI.SolidColorBrush(NativePalette.color(.secondary, isDark: isDark))
      for glyph in coordinator.glyphs { glyph.foreground = text }
      for header in coordinator.headers { header.foreground = faded }
      let index = content.lines.firstIndex { $0.id == content.selected && $0.symbol != nil }
      let wanted = Int32(index ?? -1)
      if list.selectedIndex != wanted { list.selectedIndex = wanted }
    }

    private func item(_ line: NavigationLine, _ coordinator: Coordinator) -> WinUI.ListViewItem {
      let item = WinUI.ListViewItem()
      let title = WinUI.TextBlock()
      title.text = line.title
      title.textTrimming = .characterEllipsis
      title.verticalAlignment = .center
      WinUI.AutomationProperties.setName(item, line.title)
      guard let symbol = line.symbol else {
        title.fontSize = 12
        title.margin = WinUI.Thickness(left: 0, top: 12, right: 0, bottom: 4)
        coordinator.headers.append(title)
        item.content = title
        item.minHeight = 0
        // Skipped by the arrows, and not faded: it is a title, not a choice.
        _ = item.resources.insert("ListViewItemDisabledThemeOpacity", 1 as Double)
        item.isEnabled = false
        return item
      }
      let row = WinUI.StackPanel()
      row.orientation = .horizontal
      row.spacing = 14
      let glyph = NativeLook.glyph(symbol)
      coordinator.glyphs.append(glyph)
      row.children.append(glyph)
      row.children.append(title)
      item.content = row
      item.minHeight = 36
      return item
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.ListView, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? Double(Look.settingsSidebarWidth), proposal.height ?? 400)
    }
  }
#endif
