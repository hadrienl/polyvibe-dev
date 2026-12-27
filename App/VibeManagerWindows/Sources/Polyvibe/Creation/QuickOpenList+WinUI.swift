#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeDomain
  import VibeDesktopComposition
  import VibePresentation
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// Open Quickly's panel on Windows, and what it found: ten rows made once, whose words are changed
  /// at each letter. As tall as its rows, in an element as tall as the main area. Laid out by SwiftCrossUI, they took more than 100 ms a letter on Linux (#497).
  @MainActor
  final class QuickOpenList {
    @MainActor private final class Row {
      let button = WinUI.Button()
      /// Beside the row Enter opens, as in the sidebar: a shade alone would not say it.
      let mark = WinUI.Border()
      let badge = WinUI.Border()
      let letter = WinUI.TextBlock()
      let name = WinUI.TextBlock()
      let reason = QuickOpenList.caption()
      let state = QuickOpenList.caption()
      var line: QuickOpenForm.Row?
    }

    let element = WinUI.Grid()
    private let panel = WinUI.Border()
    /// Around the panel, one in the other: its shadow.
    private let rings: [WinUI.Border]
    private(set) var shown: QuickOpenForm?
    private let position = QuickOpenList.caption()
    private let header = QuickOpenList.caption()
    private let rows: [Row]
    private let notice = WinUI.TextBlock()
    private let indexing = QuickOpenList.caption()
    private let help = QuickOpenList.caption()

    init(choose: @escaping @MainActor (SessionID) -> Void, close: @escaping @MainActor () -> Void) {
      var rings: [WinUI.Border] = []
      for _ in 0..<Self.shades.count { rings.append(WinUI.Border()) }
      self.rings = rings
      var rows: [Row] = []
      for _ in 0..<QuickOpenForm.visibleRows { rows.append(Row()) }
      self.rows = rows
      let column = WinUI.StackPanel()
      column.spacing = 2
      column.margin = WinUI.Thickness(left: 6, top: 0, right: 6, bottom: 6)
      column.children.append(position)
      column.children.append(header)
      for row in rows {
        row.button.content = Self.content(of: row)
        row.button.horizontalAlignment = .stretch
        row.button.horizontalContentAlignment = .stretch
        row.button.padding = WinUI.Thickness(left: 0, top: 6, right: 10, bottom: 6)
        // The keyboard stays in the field.
        row.button.isTabStop = false
        row.button.allowFocusOnInteraction = false
        row.button.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
        row.button.click.addHandler { [weak row] _, _ in
          MainActor.assumeIsolated {
            if let line = row?.line { choose(line.sessionID) }
          }
        }
        column.children.append(row.button)
      }
      for label in [notice, indexing, help] {
        label.textWrapping = .wrap
        column.children.append(label)
      }
      for label in [position, header, notice, indexing, help] {
        label.margin = WinUI.Thickness(left: 10, top: 4, right: 10, bottom: 4)
      }
      let scroller = WinUI.ScrollViewer()
      scroller.content = column
      scroller.margin = WinUI.Thickness(
        left: 0, top: Double(QuickOpenView.fieldHeight), right: 0, bottom: 0)
      panel.child = scroller
      panel.cornerRadius = Self.corners(8)
      panel.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      // The panel stays at its width: the shadow is drawn beyond it.
      var inner = panel
      for (index, ring) in rings.enumerated() {
        ring.child = inner
        ring.cornerRadius = Self.corners(Double(9 + index))
        ring.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
        inner = ring
      }
      let beyond = Double(rings.count)
      inner.verticalAlignment = .top
      inner.margin = WinUI.Thickness(
        left: -beyond, top: Double(QuickOpenView.top) - beyond, right: -beyond, bottom: 16)
      element.children.append(inner)
      // Over and under the panel, a click closes it.
      element.background = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
      element.pointerPressed.addHandler { _, _ in MainActor.assumeIsolated { close() } }
      inner.pointerPressed.addHandler { _, args in args?.handled = true }
      element.actualThemeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.paint() }
      }
      paint()
    }

    private static let shades: [UInt8] = [28, 16, 9, 5, 2]

    private static func corners(_ radius: Double) -> WinUI.CornerRadius {
      WinUI.CornerRadius(
        topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    /// The badge, the name over why it is there, then the state.
    private static func content(of row: Row) -> WinUI.Grid {
      row.mark.width = 3
      row.mark.height = 16
      row.mark.cornerRadius = corners(1.5)
      row.mark.verticalAlignment = .center
      row.badge.width = 32
      row.badge.height = 32
      row.badge.cornerRadius = corners(6)
      row.letter.horizontalAlignment = .center
      row.letter.verticalAlignment = .center
      row.letter.fontWeight = UWP.FontWeight(weight: 600)
      row.letter.foreground = WinUI.SolidColorBrush(UWP.Color(a: 255, r: 255, g: 255, b: 255))
      row.name.textTrimming = .characterEllipsis
      row.name.textWrapping = .noWrap
      row.state.verticalAlignment = .center
      let texts = WinUI.StackPanel()
      texts.spacing = 1
      texts.verticalAlignment = .center
      texts.margin = WinUI.Thickness(left: 4, top: 0, right: 4, bottom: 0)
      texts.children.append(row.name)
      texts.children.append(row.reason)
      let grid = WinUI.Grid()
      grid.columnSpacing = 6
      let parts: [(WinUI.FrameworkElement, WinUI.GridUnitType)] = [
        (row.mark, .auto), (row.badge, .auto), (texts, .star), (row.state, .auto),
      ]
      for (index, part) in parts.enumerated() {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: part.1)
        grid.columnDefinitions.append(column)
        WinUI.Grid.setColumn(part.0, Int32(index))
        grid.children.append(part.0)
      }
      return grid
    }

    private var isDark: Bool { element.actualTheme == .dark }

    /// Light, dark or high contrast: these colours are not XAML's.
    private func paint() {
      panel.background = WinUI.SolidColorBrush(NativeLook.color(.card, isDark: isDark))
      panel.borderBrush = WinUI.SolidColorBrush(NativeLook.strokeColor(isDark: isDark))
      for (ring, shade) in zip(rings, Self.shades) {
        ring.borderBrush = WinUI.SolidColorBrush(
          UWP.Color(a: isDark ? shade * 3 : shade, r: 0, g: 0, b: 0))
      }
      for row in rows { if let line = row.line { mark(line, in: row) } }
    }

    private func mark(_ line: QuickOpenForm.Row, in row: Row) {
      let clear = UWP.Color(a: 0, r: 0, g: 0, b: 0)
      row.button.background = WinUI.SolidColorBrush(
        line.isSelected ? NativeLook.ink(isDark ? 20 : 12, isDark: isDark) : clear)
      row.mark.background = WinUI.SolidColorBrush(
        line.isSelected ? NativeLook.color(.accent, isDark: isDark) : clear)
    }

    /// Its picture, else its symbol, else its letter on its colour.
    private func showBadge(of line: QuickOpenForm.Row, in row: Row) {
      if let file = line.iconID.flatMap({ Shell.shared.sidebarDriver.file(of: $0) }) {
        let image = WinUI.Image()
        image.source = WinUI.BitmapImage(WindowsFoundation.Uri(file.absoluteString))
        row.badge.background = nil
        row.badge.child = image
        return
      }
      let symbol = Symbol(session: line.symbolName)
      row.letter.fontFamily = WinUI.FontFamily(
        symbol == nil ? "Segoe UI Variable, Segoe UI" : NativeLook.symbolFont)
      row.letter.fontSize = symbol == nil ? 14 : 16
      row.letter.text = symbol?.glyph ?? line.monogram
      row.badge.background = WinUI.SolidColorBrush(NativeSidebarList.color(line.colorHex))
      row.badge.child = row.letter
    }

    func show(_ form: QuickOpenForm) {
      guard form != shown else { return }
      shown = form
      Self.set(position, to: form.position)
      Self.set(header, to: form.header)
      for (index, row) in rows.enumerated() {
        show(index < form.rows.count ? form.rows[index] : nil, in: row)
      }
      Self.set(notice, to: form.notice)
      Self.set(indexing, to: form.indexing)
      Self.set(help, to: form.help)
    }

    private func show(_ line: QuickOpenForm.Row?, in row: Row) {
      guard let line else {
        row.line = nil
        row.button.visibility = .collapsed
        return
      }
      guard line != row.line else { return }
      row.line = line
      row.button.visibility = .visible
      row.name.text = line.name
      Self.set(row.reason, to: line.reason)
      Self.set(row.state, to: line.state)
      showBadge(of: line, in: row)
      mark(line, in: row)
      NativeAccessibility.setLabel(line.accessibilityLabel, of: row.button)
    }

    /// For the interface proof: a frame, even when the letter typed changed no row. XAML tells of
    /// one only when something is to be drawn: an opacity nobody can tell from the other.
    func requestFrame() { element.opacity = element.opacity == 1 ? 0.999 : 1 }

    /// Whether `observeFrameStarts` tells anything.
    static let tellsFrameStarts = true

    /// For the interface proof: calls `handler` as each frame starts, before it is laid out.
    static func observeFrameStarts(_ handler: @escaping @MainActor () -> Void) {
      WinUI.CompositionTarget.rendering.addHandler { _, _ in
        MainActor.assumeIsolated { handler() }
      }
    }

    private static func set(_ label: WinUI.TextBlock, to text: String?) {
      label.visibility = text == nil ? .collapsed : .visible
      if let text { label.text = text }
      label.opacity = captionOpacity
    }

    private static var captionOpacity: Double {
      DesktopDisplay.shared.increasedContrast ? 1 : 0.7
    }

    private static func caption() -> WinUI.TextBlock {
      let label = WinUI.TextBlock()
      label.fontSize = 12
      label.opacity = captionOpacity
      label.textTrimming = .characterEllipsis
      return label
    }
  }

  /// The list, as large as the stage leaves it: a letter typed changes nothing here.
  struct QuickOpenListView: WinUIElementRepresentable {
    let screen: CreationScreen

    func makeWinUIElement(context _: Context) -> WinUI.Grid {
      screen.makeQuickOpenList().element
    }

    func updateWinUIElement(_: WinUI.Grid, context _: Context) {
      // Its words are given by the screen, not by SwiftCrossUI.
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
  }
#endif
