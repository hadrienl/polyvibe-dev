#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation
  import WinAppSDK
  import WinSDK
  import WinUI
  import WindowsFoundation
  import VibeDomain

  /// The overview beside the conversation on Windows (#903): the picture `OverviewDrawing` paints, in
  /// one `Image`, under the button of the moments' kinds; the icons of the moments and the frame of
  /// what is read over it. A slider lies over them, seen by nobody: it is what Tab stops at and what
  /// Narrator reads and sets, and it lets the pointer through.
  @MainActor
  final class WinUIOverviewBand: ConversationOverviewBand {
    /// Put over the messages, on their right.
    let element: WinUI.Grid
    /// The moments under the pointer, beside the band; over the messages too.
    let preview: WinUI.Border
    /// The messages give up some of their width, or take it back.
    var placed: (ConversationOverviewLayout.Placement?) -> Void = { _ in }

    private unowned let driver: ConversationOverviewDriver
    private let filterButton = WinUI.Button()
    private let filterGlyph = NativeLook.glyph(.filter, size: 13)
    private let flyout = WinUI.MenuFlyout()
    private var kinds: [WinUI.ToggleMenuFlyoutItem] = []
    var kindCount: Int { flyout.isOpen ? kinds.count : 0 }
    private let showAll = WinUI.MenuFlyoutItem()
    /// What the pointer is on: the picture, the icons and the frame.
    private let surface = WinUI.Grid()
    private let picture = WinUI.Grid()
    private let image = WinUI.Image()
    private let icons = WinUI.Canvas()
    private var glyphs: [(symbol: WinUI.TextBlock, count: WinUI.TextBlock)] = []
    private let frameMark = WinUI.Border()
    private let line = WinUI.Border()
    private let ring = WinUI.Border()
    private let slider = WinUI.Slider()
    private var bitmap: WinUI.WriteableBitmap?
    private var bitmapSize = (width: 0, height: 0)
    private var theme = ConversationTheme.desktop(isDark: false)
    private var brushes: [String: WinUI.SolidColorBrush] = [:]
    private var width = 0.0
    private var isHovered = false
    private var isDragged = false
    private(set) var isFocused = false
    private var root: WinUI.XamlRoot?
    private var drawnScale = 1.0
    private var isPressed = false
    private var isSettingValue = false
    private var isLink = false
    private(set) var frame: (top: Double, height: Double)?
    private(set) var progress = 1.0
    private(set) var iconPlaces: [Double] = []
    private(set) var previewCount = 0
    private(set) var drawingCount = 0
    /// Presses, moves and captures lost, for the interface's proof.
    private(set) var pointerEvents = [0, 0, 0]

    init(driver: ConversationOverviewDriver) {
      self.driver = driver
      element = WinUI.Grid()
      preview = WinUI.Border()
      element.horizontalAlignment = .right
      element.visibility = .collapsed
      let clear = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      // Seen by the pointer everywhere, between two messages too.
      element.background = clear
      for height in [ConversationOverviewDriver.filterHeight, 0] {
        let row = WinUI.RowDefinition()
        row.height =
          height > 0
          ? WinUI.GridLength(value: height, gridUnitType: .pixel)
          : WinUI.GridLength(value: 1, gridUnitType: .star)
        element.rowDefinitions.append(row)
      }

      NativeLook.makeSubtle(filterButton)
      filterButton.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      filterButton.padding = WinUI.Thickness(left: 8, top: 4, right: 8, bottom: 4)
      filterButton.minWidth = 0
      filterButton.minHeight = 0
      filterButton.horizontalAlignment = .center
      filterButton.content = filterGlyph
      NativeAccessibility.setLabel(MomentLook.filters, of: filterButton)
      WinUI.ToolTipService.setToolTip(filterButton, MomentLook.filters)
      filterButton.flyout = flyout
      element.children.append(filterButton)

      line.width = 1
      line.horizontalAlignment = .left
      line.isHitTestVisible = false
      image.stretch = .fill
      picture.children.append(image)
      picture.children.append(icons)
      picture.isHitTestVisible = false
      frameMark.verticalAlignment = .top
      frameMark.isHitTestVisible = false
      frameMark.cornerRadius = WinUI.CornerRadius(
        topLeft: 2, topRight: 2, bottomRight: 2, bottomLeft: 2)
      ring.isHitTestVisible = false
      ring.visibility = .collapsed
      ring.borderThickness = WinUI.Thickness(left: 2, top: 2, right: 2, bottom: 2)
      ring.cornerRadius = WinUI.CornerRadius(
        topLeft: 4, topRight: 4, bottomRight: 4, bottomLeft: 4)
      slider.orientation = .vertical
      slider.isDirectionReversed = true
      slider.minimum = 0
      slider.maximum = 100
      slider.opacity = 0
      slider.isHitTestVisible = false
      // Its value beside it, as the keyboard moves it: over the messages, and nothing is seen of it.
      slider.isThumbToolTipEnabled = false
      NativeAccessibility.setLabel(ConversationOverviewDriver.accessibleName, of: slider)
      surface.background = clear
      for child in [line, picture, frameMark, ring, slider] as [WinUI.UIElement] {
        surface.children.append(child)
      }
      WinUI.Grid.setRow(surface, 1)
      element.children.append(surface)

      preview.horizontalAlignment = .right
      preview.verticalAlignment = .top
      preview.maxWidth = 320
      preview.isHitTestVisible = false
      preview.visibility = .collapsed
      preview.padding = WinUI.Thickness(left: 12, top: 8, right: 12, bottom: 10)
      preview.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      preview.cornerRadius = WinUI.CornerRadius(
        topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
      WinUI.AutomationProperties.setAccessibilityView(preview, .raw)
      element.loaded.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.followScale() }
      }
      fillMenu()
      connectEvents()
    }

    func applyTheme(_ theme: ConversationTheme) {
      self.theme = theme
      brushes = [:]
      line.background = brush(theme.border)
      ring.borderBrush = brush(theme.accent)
      filterGlyph.foreground = brush(theme.secondaryText)
      preview.background = brush(theme.surface)
      preview.borderBrush = brush(theme.border)
      showLook()
    }

    private func brush(_ color: ThemeColor) -> WinUI.SolidColorBrush {
      let key = "\(color.hex) \(color.opacity)"
      if let brush = brushes[key] { return brush }
      func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
      let brush = WinUI.SolidColorBrush(
        UWP.Color(
          a: byte(color.opacity), r: byte(color.red), g: byte(color.green), b: byte(color.blue)))
      brushes[key] = brush
      return brush
    }

    /// The picture is made for the pixels of the screen the window is on.
    private func followScale() {
      guard root == nil, let root = element.xamlRoot else { return }
      self.root = root
      root.changed.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, let scale = self.root?.rasterizationScale, scale != self.drawnScale else {
            return
          }
          self.driver.scaleChanged()
        }
      }
    }

    // MARK: - What the driver shows

    func place(_ placement: ConversationOverviewLayout.Placement?) {
      width = placement?.width ?? 0
      element.width = width
      element.visibility = placement == nil ? .collapsed : .visible
      if placement == nil { showPreview(nil) }
      placed(placement)
    }

    func show(_ drawing: OverviewDrawing) {
      drawingCount += 1
      let scale = element.xamlRoot?.rasterizationScale ?? 1
      drawnScale = scale
      let size = drawing.pixelSize(scale: scale)
      if bitmap == nil || bitmapSize != size {
        let made = WinUI.WriteableBitmap(Int32(size.width), Int32(size.height))
        bitmap = made
        bitmapSize = size
        image.source = made
      }
      if let bitmap, let target = try? bitmap.pixelBuffer.buffer {
        drawing.pixels(scale: scale).withUnsafeBytes { pixels in
          guard let start = pixels.baseAddress else { return }
          UnsafeMutableRawPointer(target).copyMemory(from: start, byteCount: pixels.count)
        }
        try? bitmap.invalidate()
      }
      image.width = drawing.width
      image.height = drawing.height
      image.verticalAlignment = .top
      showIcons(drawing.icons)
    }

    /// Glyphs made once and moved: an element costs more than what it shows (#763).
    private func showIcons(_ shown: [OverviewDrawing.Icon]) {
      iconPlaces = shown.map(\.y)
      while glyphs.count < shown.count {
        let symbol = NativeLook.glyph(.bookmark, size: 11)
        let count = WinUI.TextBlock()
        count.fontSize = 8
        count.fontWeight = UWP.FontWeight(weight: 700)
        count.isTextScaleFactorEnabled = false
        WinUI.AutomationProperties.setAccessibilityView(count, .raw)
        WinUI.Canvas.setLeft(symbol, 4)
        WinUI.Canvas.setLeft(count, 15)
        icons.children.append(symbol)
        icons.children.append(count)
        glyphs.append((symbol, count))
      }
      for (index, glyph) in glyphs.enumerated() {
        guard index < shown.count else {
          glyph.symbol.visibility = .collapsed
          glyph.count.visibility = .collapsed
          continue
        }
        let icon = shown[index]
        NativeLook.show(MomentLook.symbol(of: icon.moment), size: 11, in: glyph.symbol)
        glyph.symbol.foreground = brush(MomentLook.color(of: icon.moment, theme: theme))
        WinUI.Canvas.setTop(glyph.symbol, icon.y - 5.5)
        glyph.symbol.visibility = .visible
        glyph.count.visibility = icon.count > 1 ? .visible : .collapsed
        guard icon.count > 1 else { continue }
        glyph.count.text = "\(icon.count)"
        glyph.count.foreground = brush(theme.secondaryText)
        WinUI.Canvas.setTop(glyph.count, icon.y - 10)
      }
    }

    func showFrame(_ frame: (top: Double, height: Double)?, progress: Double, isDragged: Bool) {
      let wasDragged = self.isDragged
      (self.frame, self.progress, self.isDragged) = (frame, progress, isDragged)
      placeFrame()
      if wasDragged != isDragged { showLook() }
      let value = (progress * 100).rounded()
      guard slider.value != value else { return }
      isSettingValue = true
      slider.value = value
      isSettingValue = false
    }

    private func placeFrame() {
      guard let frame else {
        frameMark.visibility = .collapsed
        return
      }
      // Inside the ring, which would hide the few points it is at an end of a long conversation.
      let inset = isFocused ? 2.0 : 0
      let lowest = max(driver.drawingHeight - inset - frame.height, inset)
      frameMark.height = frame.height
      frameMark.margin = WinUI.Thickness(
        left: 0, top: min(max(frame.top, inset), lowest), right: 0, bottom: 0)
      frameMark.visibility = .visible
    }

    private func showLook() {
      let isLit = isHovered || isDragged || isFocused
      picture.opacity = isLit || DesktopDisplay.shared.increasedContrast ? 1 : 0.55
      frameMark.background = brush(theme.text.faded(isLit ? 0.22 : 0.14))
      ring.visibility = isFocused ? .visible : .collapsed
      placeFrame()
    }

    func showPreview(_ shown: OverviewPreview?) {
      previewCount = shown?.items.count ?? 0
      guard let shown else {
        preview.visibility = .collapsed
        preview.child = nil
        return
      }
      let stack = WinUI.StackPanel()
      stack.spacing = 8
      for item in shown.items {
        let lines = WinUI.StackPanel()
        lines.spacing = 2
        lines.children.append(
          text(MomentLook.heading(of: item), theme.secondaryText, size: 12, lines: 1, isBold: true))
        let words = MomentLook.label(of: item)
        if !words.isEmpty { lines.children.append(text(words, theme.text, size: 14, lines: 3)) }
        if let answer = MomentLook.answer(of: item) {
          lines.children.append(text(answer, theme.secondaryText, size: 12, lines: 2))
        }
        stack.children.append(lines)
      }
      if shown.more > 0 {
        stack.children.append(
          text(
            "+\(shown.more.formatted(.number.locale(.interface)))", theme.secondaryText, size: 12,
            lines: 1, isBold: true))
      }
      preview.child = stack
      preview.margin = WinUI.Thickness(left: 8, top: 0, right: width + 8, bottom: 0)
      preview.visibility = .visible
      // Level with its icon, and whole on the page.
      try? preview.measure(WindowsFoundation.Size(width: 340 + Float(width), height: .infinity))
      let height = Double(preview.desiredSize.height)
      let middle = ConversationOverviewDriver.filterHeight + shown.y
      let top = max(min(middle - height / 2, element.actualHeight - height - 8), 8)
      preview.margin = WinUI.Thickness(left: 8, top: top, right: width + 8, bottom: 0)
    }

    private func text(
      _ words: String, _ color: ThemeColor, size: Double, lines: Int32, isBold: Bool = false
    ) -> WinUI.TextBlock {
      let block = WinUI.TextBlock()
      block.text = words
      block.fontSize = size
      block.foreground = brush(color)
      block.textWrapping = .wrap
      block.textTrimming = .characterEllipsis
      block.maxLines = lines
      if isBold { block.fontWeight = UWP.FontWeight(weight: 600) }
      return block
    }

    // MARK: - The kinds of moments

    private func fillMenu() {
      for kind in ConversationMomentKind.allCases {
        let item = WinUI.ToggleMenuFlyoutItem()
        item.click.addHandler { [weak self, weak item] _, _ in
          MainActor.assumeIsolated {
            guard let self, let item else { return }
            self.driver.setShown(item.isChecked, kind)
          }
        }
        kinds.append(item)
        flyout.items.append(item)
      }
      flyout.items.append(WinUI.MenuFlyoutSeparator())
      showAll.text = MomentLook.showAll
      showAll.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          for filter in self.driver.filters where !filter.isShown {
            self.driver.setShown(true, filter.kind)
          }
        }
      }
      flyout.items.append(showAll)
      // They count what the conversation holds as it opens.
      flyout.opening.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.updateMenu() }
      }
      updateMenu()
    }

    private func updateMenu() {
      let filters = driver.filters
      for (item, filter) in zip(kinds, filters) {
        item.text = MomentLook.name(of: filter)
        item.isChecked = filter.isShown
      }
      showAll.isEnabled = filters.contains { !$0.isShown }
    }

    func filtersChanged() {
      if flyout.isOpen { updateMenu() }
    }

    // MARK: - The pointer and the keyboard

    private func point(_ args: WinUI.PointerRoutedEventArgs?) -> CGPoint? {
      guard let args, let point = try? args.getCurrentPoint(surface) else { return nil }
      return CGPoint(x: Double(point.position.x), y: Double(point.position.y))
    }

    private func connectEvents() {
      surface.pointerPressed.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args, let point = self.point(args),
            (try? args.getCurrentPoint(self.surface))?.properties?.isLeftButtonPressed == true
          else { return }
          self.isPressed = true
          self.pointerEvents[0] += 1
          _ = try? self.surface.capturePointer(args.pointer)
          self.driver.pressed(at: point)
          args.handled = true
        }
      }
      surface.pointerMoved.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let point = self.point(args) else { return }
          self.pointerEvents[1] += 1
          if self.isPressed {
            self.driver.moved(to: point)
          } else {
            self.hovered(point)
          }
        }
      }
      surface.pointerReleased.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          // The capture lost tells the driver.
          try? self.surface.releasePointerCapture(args.pointer)
          self.released()
          args.handled = true
        }
      }
      surface.pointerCaptureLost.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          self?.pointerEvents[2] += 1
          self?.released()
        }
      }
      surface.pointerExited.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isHovered = false
          _ = self.driver.hovered(at: nil)
          self.showLook()
        }
      }
      element.pointerWheelChanged.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args,
            let properties = (try? args.getCurrentPoint(self.element))?.properties,
            !properties.isHorizontalMouseWheel
          else { return }
          // 120 a notch; a touchpad sends parts of one.
          self.driver.page?.scroll(
            by: -Double(properties.mouseWheelDelta) / 120 * 2
              * ConversationOverviewDriver.lineStep)
          args.handled = true
        }
      }
      slider.previewKeyDown.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args, let key = Self.key(args.key),
            GetKeyState(VK_CONTROL) >= 0, GetKeyState(VK_SHIFT) >= 0, GetKeyState(VK_MENU) >= 0
          else { return }
          self.driver.press(key)
          args.handled = true
        }
      }
      slider.gotFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.focused(true) }
      }
      slider.lostFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.focused(false) }
      }
      slider.valueChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, !self.isSettingValue else { return }
          self.driver.go(toProgress: self.slider.value / 100)
        }
      }
    }

    private static func key(_ key: UWP.VirtualKey) -> ConversationOverviewDriver.Key? {
      switch key {
      case .up: .up
      case .down: .down
      case .pageUp: .pageUp
      case .pageDown: .pageDown
      case .home: .home
      case .end: .end
      default: nil
      }
    }

    private func released() {
      guard isPressed else { return }
      isPressed = false
      driver.released()
    }

    private func hovered(_ point: CGPoint) {
      let isLink = driver.hovered(at: point)
      if isLink != self.isLink {
        self.isLink = isLink
        surface.protectedCursor = WinAppSDK.InputSystemCursor.create(isLink ? .hand : .arrow)
      }
      guard !isHovered else { return }
      isHovered = true
      showLook()
    }

    private func focused(_ isFocused: Bool) {
      self.isFocused = isFocused
      showLook()
    }

    /// For the interface's proof.
    func takeKeyboard() { _ = try? slider.focus(.keyboard) }
    var target: WinUI.FrameworkElement { surface }
  }
#endif
