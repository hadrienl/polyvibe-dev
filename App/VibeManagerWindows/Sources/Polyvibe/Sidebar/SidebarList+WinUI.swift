#if os(Windows)
  import Foundation
  import SwiftCrossUI
  import UWP
  import VibeDesktopComposition
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// The sidebar's list on Windows (#494): WinUI's `ListView`, in its extended selection — Ctrl and
  /// Shift with a click or the arrows, Ctrl+A — with a row of its own per line, kept while the line
  /// stays: a change of words is written into it, a move takes it out and puts it back.
  @MainActor
  final class WinUISidebarList: SidebarNativeList {
    /// A line's row: its item, and what it shows.
    private final class Row {
      let item = WinUI.ListViewItem()
      /// The badge or the icon, the texts in what is left, the shortcut at the end.
      let panel = WinUI.Grid()
      let badge = WinUI.Border()
      let badgeText = WinUI.TextBlock()
      /// The project's icon, on a group's header.
      let groupIcon = WinUI.Image()
      let texts = WinUI.StackPanel()
      let title = WinUI.TextBlock()
      /// The state, then the agent.
      let words = WinUI.TextBlock()
      let trailing = WinUI.TextBlock()
      /// Made for a coordinator's row, then kept (#914).
      var children: Children?
      var line: SidebarNativeRow?
    }

    /// Under a coordinator's state, how many children it has and what folds them away: the Mac's
    /// capsule (#387). Only its words change: it is never made again.
    @MainActor
    private final class Children {
      let button = WinUI.Button()
      let mark = NativeLook.glyph(.people, size: 12)
      let words = WinUI.TextBlock()
      let arrow = NativeLook.glyph(.closed, size: 8)
      /// In place of the button, for a coordinator without children: there is nothing to press.
      let note = WinUI.TextBlock()
      var tooltip = ""
    }

    let list = WinUI.ListView()
    private weak var driver: SidebarListDriver?
    private var rows: [String: Row] = [:]
    private var tokens: [String] = []
    /// The lines selected, as the model last had them: the list scrolls to them when they change,
    /// not when a move put them back after their rows were spliced.
    private var selection: Set<String> = []
    /// The list is being changed from the model: what it says of it is not the user's.
    private var applying = false
    /// The line being dragged.
    private var dragged: String?
    /// When a key went down last: a selection that follows it closely came from the keyboard.
    private var lastKey: Date = .distantPast
    private var contrast: ModelWatch<Bool>?

    init(driver: SidebarListDriver, name: String) {
      self.driver = driver
      list.selectionMode = .extended
      list.isItemClickEnabled = false
      AutomationProperties.setName(list, name)
      list.actualThemeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.redraw() }
      }
      contrast = ModelWatch({ DesktopDisplay.shared.increasedContrast }) { [weak self] _ in
        self?.redraw()
      }
      list.selectionChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.selectionChanged() }
      }
      list.previewKeyDown.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          if let key = Self.listKey(args.key) {
            args.handled = true
            self.driver?.key(key)
          } else if !Self.isModifier(args.key) {
            // Ctrl and Shift, held for a click, do not make it the keyboard's.
            self.lastKey = Date()
          }
        }
      }
    }

    /// The keys the driver takes: F2, Escape, Ctrl+Shift+Page Up and Page Down.
    private static func listKey(_ key: UWP.VirtualKey) -> SidebarListKey? {
      let control = GetKeyState(VK_CONTROL) < 0
      let shift = GetKeyState(VK_SHIFT) < 0
      let alt = GetKeyState(VK_MENU) < 0
      switch key {
      case .f2 where !control && !shift && !alt: return .rename
      case .escape where !control && !shift && !alt: return .collapse
      case .pageUp where control && shift && !alt: return .moveUp
      case .pageDown where control && shift && !alt: return .moveDown
      default: return nil
      }
    }

    private static func isModifier(_ key: UWP.VirtualKey) -> Bool {
      switch key {
      case .shift, .control, .menu, .leftShift, .rightShift, .leftControl, .rightControl,
        .leftMenu, .rightMenu, .leftWindows, .rightWindows:
        return true
      default:
        return false
      }
    }

    // MARK: - From the model

    func setRows(_ lines: [String: SidebarNativeRow]) {
      for (token, line) in lines {
        let row = rows[token] ?? makeRow(token)
        rows[token] = row
        guard row.line != line else { continue }
        row.line = line
        apply(line, to: row, token)
      }
    }

    func setOrder(_ next: [String]) {
      var prefix = 0
      while prefix < tokens.count, prefix < next.count, tokens[prefix] == next[prefix] {
        prefix += 1
      }
      var suffix = 0
      while suffix < tokens.count - prefix, suffix < next.count - prefix,
        tokens[tokens.count - 1 - suffix] == next[next.count - 1 - suffix]
      {
        suffix += 1
      }
      let removed = tokens.count - prefix - suffix
      let added = next[prefix..<(next.count - suffix)]
      applying = true
      defer { applying = false }
      guard let items = list.items else { return }
      let coordinator = leaveFoldedChildren(
        tokens[prefix..<(prefix + removed)], under: prefix - 1, in: next)
      let held = coordinator ?? keyboardRow
      // A row taken out loses the focus with it: the one that had it, moved, gets it back.
      let focused = tokens[prefix..<(prefix + removed)].first { token in
        rows[token].map { $0.item.focusState != .unfocused } ?? false
      }
      for _ in 0..<removed { items.removeAt(UInt32(prefix)) }
      for (offset, token) in added.enumerated() {
        let row = rows[token] ?? makeRow(token)
        rows[token] = row
        items.insertAt(UInt32(prefix + offset), row.item)
      }
      tokens = next
      if let focused, next.contains(focused), let item = rows[focused]?.item {
        _ = try? item.focus(.keyboard)
      }
      if let held, next.contains(held) {
        keepKeyboard(on: held)
        keepKeyboard(
          on: held, after: Date(), wherever: coordinator != nil, turns: coordinator == nil ? 2 : 6)
      }
    }

    /// The list may move the keyboard once it has laid the rows out, and again after that: looked at
    /// on the next turns, then for a fifth of a second when its row was taken out. A key pressed
    /// since decides.
    private func keepKeyboard(on token: String, after splice: Date, wherever: Bool, turns: Int) {
      guard turns > 0 else { return }
      let look: @MainActor @Sendable () -> Void = { [weak self] in
        guard let self, self.lastKey <= splice else { return }
        self.keepKeyboard(on: token, wherever: wherever)
        self.keepKeyboard(on: token, after: splice, wherever: wherever, turns: turns - 1)
      }
      if wherever, turns <= 4 {
        NativeHooks.afterDelay(seconds: 0.05, look)
      } else {
        NativeHooks.afterIdle(look)
      }
    }

    /// The row that has the keyboard.
    private var keyboardRow: String? {
      tokens.first { token in rows[token].map { $0.item.focusState != .unfocused } ?? false }
    }

    /// Rows put in or taken out above the selected one change its place, and the list then gives it
    /// the keyboard, which may be on another: a coordinator that Left and Right fold. Given back
    /// only from the list: a field or a button that took it since keeps it. `wherever`, when it has
    /// just left a row taken out: also from a button, since XAML sends it past the list, to what Tab
    /// reaches next. A field or a terminal still keeps it.
    private func keepKeyboard(on token: String, wherever: Bool = false) {
      guard let item = rows[token]?.item, tokens.contains(token), item.focusState == .unfocused,
        keyboardRow != nil || list.focusState != .unfocused || (wherever && isOnButtonOrNothing)
      else { return }
      let wasApplying = applying
      applying = true
      defer { applying = wasApplying }
      _ = try? item.focus(.programmatic)
    }

    private var isOnButtonOrNothing: Bool {
      guard let root = list.xamlRoot else { return false }
      let focused: Any? = WinUI.FocusManager.getFocusedElement(root)
      return focused == nil || focused is WinUI.Button
    }

    /// The keyboard on a child about to be folded away goes to its coordinator, before the row is
    /// taken out: left there, it would go wherever XAML sends it. The coordinator's line, if so.
    private func leaveFoldedChildren(
      _ leaving: ArraySlice<String>, under parent: Int, in next: [String]
    ) -> String? {
      guard !leaving.isEmpty, tokens.indices.contains(parent), let above = rows[tokens[parent]],
        above.line?.children?.isExpanded == false,
        let focused = leaving.first(where: {
          rows[$0].map { $0.item.focusState != .unfocused } ?? false
        }), !next.contains(focused)
      else { return nil }
      _ = try? above.item.focus(.programmatic)
      return tokens[parent]
    }

    /// Where a line is: its row, or the list when it is not in it.
    func anchor(of token: String) -> PopoverAnchor {
      PopoverAnchor(element: rows[token]?.item ?? list)
    }

    /// The keyboard goes to the line selected, without moving the selection.
    func takeKeyboard() {
      let selected = tokens.first { selection.contains($0) }
      guard let item = selected.flatMap({ rows[$0]?.item }) else { return }
      applying = true
      defer { applying = false }
      _ = try? item.focus(.programmatic)
    }

    func setSelection(_ wanted: Set<String>) {
      let changed = wanted != selection
      selection = wanted
      let positions = tokens.indices.filter { wanted.contains(tokens[$0]) }
      guard positions != selectedPositions() else {
        showSelection(wanted)
        return
      }
      applying = true
      defer { applying = false }
      if !tokens.isEmpty {
        try? list.deselectRange(WinUI.ItemIndexRange(0, UInt32(tokens.count)))
      }
      // Contiguous runs, one range each.
      var start: Int?
      var previous = -2
      for position in positions + [Int.max] {
        if position != previous + 1 {
          if let start {
            try? list.selectRange(WinUI.ItemIndexRange(Int32(start), UInt32(previous - start + 1)))
          }
          start = position
        }
        previous = position
      }
      showSelection(wanted)
      if changed, let first = positions.first, let item = rows[tokens[first]]?.item {
        try? list.scrollIntoView(item)
        // A line just added, a draft, is not selected until the list has laid it out.
        NativeHooks.afterIdle { [weak self] in
          guard let self, self.selection == wanted else { return }
          self.setSelection(wanted)
        }
      }
    }

    /// The rows drawn as the list's ranges have them: around a row just added, they are not always.
    private func showSelection(_ wanted: Set<String>) {
      let wasApplying = applying
      applying = true
      defer { applying = wasApplying }
      for token in tokens {
        guard let item = rows[token]?.item, item.isSelected != wanted.contains(token) else {
          continue
        }
        item.isSelected = wanted.contains(token)
      }
    }

    private func selectedPositions() -> [Int] {
      guard let ranges = list.selectedRanges else { return [] }
      var positions: [Int] = []
      for range in ranges {
        guard let range else { continue }
        let first = Int(range.firstIndex)
        positions += first..<(first + Int(range.length))
      }
      return positions.sorted()
    }

    func showMenu(_ entries: [SidebarMenuEntry], at place: SidebarMenuPlace) {
      let flyout = WinUI.MenuFlyout()
      var index = 0
      for item in Self.menuItems(
        entries, from: &index,
        chosen: { [weak self] in
          self?.driver?.menuChosen($0)
        })
      {
        flyout.items.append(item)
      }
      switch place {
      case .point(let x, let y):
        try? flyout.showAt(list, WindowsFoundation.Point(x: Float(x), y: Float(y)))
      case .row(let token):
        let target: WinUI.UIElement = rows[token]?.item ?? list
        try? flyout.showAt(target, WindowsFoundation.Point(x: 16, y: 16))
      }
    }

    /// The entries from `index` to the end of their submenu, as XAML's menu items.
    static func menuItems(
      _ entries: [SidebarMenuEntry], from index: inout Int,
      chosen: @escaping @MainActor (Int) -> Void
    ) -> [WinUI.MenuFlyoutItemBase] {
      var items: [WinUI.MenuFlyoutItemBase] = []
      while index < entries.count {
        let entry = entries[index]
        index += 1
        switch entry.kind {
        case .action:
          let item = WinUI.MenuFlyoutItem()
          item.text = entry.title
          item.isEnabled = entry.isEnabled
          let identifier = entry.identifier
          item.click.addHandler { _, _ in MainActor.assumeIsolated { chosen(identifier) } }
          items.append(item)
        case .toggle(let isOn):
          let item = WinUI.ToggleMenuFlyoutItem()
          item.text = entry.title
          item.isChecked = isOn
          item.isEnabled = entry.isEnabled
          let identifier = entry.identifier
          item.click.addHandler { _, _ in MainActor.assumeIsolated { chosen(identifier) } }
          items.append(item)
        case .separator:
          items.append(WinUI.MenuFlyoutSeparator())
        case .submenuStart:
          let submenu = WinUI.MenuFlyoutSubItem()
          submenu.text = entry.title
          submenu.isEnabled = entry.isEnabled
          for child in menuItems(entries, from: &index, chosen: chosen) {
            submenu.items.append(child)
          }
          items.append(submenu)
        case .submenuEnd:
          return items
        }
      }
      return items
    }

    // MARK: - From the user

    private func selectionChanged() {
      guard !applying else { return }
      let byKeyboard = Date().timeIntervalSince(lastKey) < 0.5
      let selected = selectedPositions().map { tokens[$0] }
      selection = Set(selected)
      driver?.userSelected(selected, byKeyboard: byKeyboard)
    }

    private func makeRow(_ token: String) -> Row {
      let row = Row()
      row.badge.width = 32
      row.badge.height = 32
      row.badge.cornerRadius = WinUI.CornerRadius(
        topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
      row.badge.verticalAlignment = .center
      row.badgeText.horizontalAlignment = .center
      row.badgeText.verticalAlignment = .center
      row.badgeText.fontSize = 14
      row.badgeText.fontWeight = UWP.FontWeight(weight: 600)
      row.badgeText.foreground = WinUI.SolidColorBrush(UWP.Color(a: 255, r: 255, g: 255, b: 255))
      row.badge.child = row.badgeText
      for label in [row.title, row.words, row.trailing] {
        label.textTrimming = .characterEllipsis
        label.textWrapping = .noWrap
      }
      row.words.fontSize = 12
      row.trailing.fontSize = 11
      row.trailing.verticalAlignment = .center
      // Fluent's own line heights. Left to the font, a row was a fraction of a point short, and the
      // state's descenders were cut.
      row.title.lineHeight = 20
      row.words.lineHeight = 16
      row.texts.orientation = .vertical
      row.texts.children.append(row.title)
      row.texts.children.append(row.words)
      row.panel.columnSpacing = 10
      for unit in [WinUI.GridUnitType.auto, .star, .auto] {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: unit)
        row.panel.columnDefinitions.append(column)
      }
      row.texts.verticalAlignment = .center
      row.panel.margin = WinUI.Thickness(left: 0, top: 4, right: 0, bottom: 4)
      row.groupIcon.width = 18
      row.groupIcon.height = 18
      row.groupIcon.verticalAlignment = .center
      let mark = WinUI.StackPanel()
      mark.orientation = .horizontal
      mark.spacing = 6
      mark.children.append(row.badge)
      mark.children.append(row.groupIcon)
      for (index, part) in [mark, row.texts, row.trailing].enumerated() {
        WinUI.Grid.setColumn(part, Int32(index))
        row.panel.children.append(part)
      }
      // The shortcut is beside the title alone: under it, the state and the agent have the row.
      WinUI.Grid.setColumnSpan(row.texts, 2)
      row.item.horizontalContentAlignment = .stretch
      row.item.padding = WinUI.Thickness(left: 10, top: 0, right: 10, bottom: 0)
      row.item.content = row.panel
      row.item.contextRequested.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          args.handled = true
          var point = WindowsFoundation.Point()
          // False for Shift+F10 and the menu key: the menu goes under the row.
          let byPointer = (try? args.tryGetPosition(self.list, &point)) == true
          self.driver?.menuRequested(
            on: token, at: byPointer ? (Double(point.x), Double(point.y)) : nil)
        }
      }
      row.item.tapped.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, let line = self.rows[token]?.line, line.kind != .session else { return }
          self.driver?.activated(token)
        }
      }
      row.item.doubleTapped.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.rows[token]?.line?.kind == .session else { return }
          self.driver?.activated(token)
        }
      }
      addDragging(to: row, token)
      row.item.previewKeyDown.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          switch args.key {
          case .enter:
            args.handled = true
            self.driver?.activated(token)
          case .left, .right:
            // As in a tree of Windows: Left folds a coordinator's children, Right shows them.
            guard GetKeyState(VK_CONTROL) >= 0, GetKeyState(VK_SHIFT) >= 0,
              GetKeyState(VK_MENU) >= 0,
              self.driver?.showChildren(args.key == .right, of: token) == true
            else { return }
            args.handled = true
          default: break
          }
        }
      }
      return row
    }

    private func makeChildren(_ token: String, in row: Row) -> Children {
      let children = Children()
      // The words give way when the column is narrow, not the arrow.
      let content = WinUI.Grid()
      content.columnSpacing = 5
      children.words.fontSize = 12
      children.words.lineHeight = 16
      children.words.textWrapping = .noWrap
      children.words.textTrimming = .characterEllipsis
      children.words.verticalAlignment = .center
      for (index, part) in [children.mark, children.words, children.arrow].enumerated() {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(value: 1, gridUnitType: index == 1 ? .star : .auto)
        content.columnDefinitions.append(column)
        WinUI.Grid.setColumn(part, Int32(index))
        content.children.append(part)
      }
      let button = children.button
      button.content = content
      button.horizontalAlignment = .left
      button.minHeight = 0
      button.minWidth = 0
      button.padding = WinUI.Thickness(left: 6, top: 1, right: 8, bottom: 1)
      // Its words in line with the row's other lines.
      button.margin = WinUI.Thickness(left: -6, top: 2, right: 0, bottom: 0)
      button.cornerRadius = WinUI.CornerRadius(
        topLeft: 9, topRight: 9, bottomRight: 9, bottomLeft: 9)
      // The keyboard stays on the rows, whose Left and Right do the same.
      button.isTabStop = false
      button.allowFocusOnInteraction = false
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.driver?.childrenToggled(token) }
      }
      // Two quick clicks fold and unfold: they do not open the session.
      button.doubleTapped.addHandler { _, args in
        MainActor.assumeIsolated { args?.handled = true }
      }
      children.note.fontSize = 12
      children.note.lineHeight = 16
      children.note.textWrapping = .noWrap
      children.note.textTrimming = .characterEllipsis
      row.texts.children.append(button)
      row.texts.children.append(children.note)
      return children
    }

    private func applyChildren(_ line: SidebarNativeRow, to row: Row, _ token: String) {
      guard let shown = line.children else {
        row.children?.button.visibility = .collapsed
        row.children?.note.visibility = .collapsed
        return
      }
      let children = row.children ?? makeChildren(token, in: row)
      row.children = children
      let isDark = list.actualTheme == .dark
      let hasContrast = DesktopDisplay.shared.increasedContrast
      let brush: WinUI.Brush? =
        hasContrast
        ? nil
        : WinUI.SolidColorBrush(
          NativePalette.color(shown.needsAttention ? .warning : .secondary, isDark: isDark))
      for block in [children.mark, children.words, children.arrow, children.note] {
        Self.setForeground(block, brush)
      }
      let weight = UWP.FontWeight(weight: shown.needsAttention ? 600 : 400)
      children.words.fontWeight = weight
      children.note.fontWeight = weight
      if children.tooltip != shown.tooltip {
        children.tooltip = shown.tooltip
        let tooltip: Any? = shown.tooltip.isEmpty ? nil : shown.tooltip
        ToolTipService.setToolTip(children.button, tooltip)
        ToolTipService.setToolTip(children.note, tooltip)
      }
      guard let action = shown.action else {
        children.button.visibility = .collapsed
        children.note.text = shown.words
        children.note.visibility = .visible
        return
      }
      children.note.visibility = .collapsed
      children.words.text = shown.words
      children.arrow.text = (shown.isExpanded ? Symbol.open : .closed).glyph
      let button = children.button
      // Seen without the pointer over it, so that it reads as a control. A contrast theme keeps the
      // system's own button.
      button.borderThickness = WinUI.Thickness(
        left: hasContrast ? 1 : 0, top: hasContrast ? 1 : 0, right: hasContrast ? 1 : 0,
        bottom: hasContrast ? 1 : 0)
      if hasContrast {
        try? button.clearValue(WinUI.Control.backgroundProperty)
      } else {
        button.background = WinUI.SolidColorBrush(NativeLook.ink(isDark ? 24 : 15, isDark: isDark))
      }
      if let resources = button.resources {
        for (state, alpha) in [("PointerOver", isDark ? 40 : 30), ("Pressed", isDark ? 18 : 12)] {
          let key = "ButtonBackground" + state
          if hasContrast {
            resources.remove(key)
          } else {
            _ = resources.insert(
              key, WinUI.SolidColorBrush(NativeLook.ink(UInt8(alpha), isDark: isDark)))
          }
        }
      }
      AutomationProperties.setName(button, action)
      AutomationProperties.setHelpText(button, shown.words)
      button.visibility = .visible
    }

    /// Arranging the rows by dragging one (#44): the driver says what can be picked up and where
    /// it can go. The list's own reordering is not used: it moves its items by itself, headers
    /// included, and in the order of its selection.
    private func addDragging(to row: Row, _ token: String) {
      let item = row.item
      item.canDrag = true
      item.allowDrop = true
      item.dragStarting.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          guard self.driver?.canDrag(token) == true else {
            args.cancel = true
            return
          }
          self.dragged = token
          args.allowedOperations = .move
          // A format of our own, not text: a text field or another application would take it.
          try? args.data.setData("com.hadrienl.VibeManager.row", token)
        }
      }
      item.dropCompleted.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.dragged = nil }
      }
      item.dragOver.addHandler { [weak self, weak item] _, args in
        MainActor.assumeIsolated {
          guard let self, let item, let args else { return }
          args.handled = true
          let after = Self.isInLowerHalf(args, of: item)
          let accepts =
            self.dragged.map { self.driver?.canDrop($0, on: token, after: after) == true } ?? false
          args.acceptedOperation = accepts ? .move : UWP.DataPackageOperation.none
          Self.mark(item, accepts ? after : nil)
        }
      }
      item.dragLeave.addHandler { [weak item] _, _ in
        MainActor.assumeIsolated { if let item { Self.mark(item, nil) } }
      }
      item.drop.addHandler { [weak self, weak item] _, args in
        MainActor.assumeIsolated {
          guard let self, let item, let args else { return }
          args.handled = true
          Self.mark(item, nil)
          guard let dragged = self.dragged else { return }
          self.dragged = nil
          let after = Self.isInLowerHalf(args, of: item)
          // Once the drop has ended: the move takes the row out of the list and puts it back.
          NativeHooks.afterIdle { [weak self] in
            self?.driver?.dropped(dragged, on: token, after: after)
          }
        }
      }
    }

    private static func isInLowerHalf(_ args: WinUI.DragEventArgs, of item: WinUI.ListViewItem)
      -> Bool
    {
      guard let point = try? args.getPosition(item) else { return false }
      return Double(point.y) > item.actualHeight / 2
    }

    /// The line where the row would land: over it, under it, or none.
    private static func mark(_ item: WinUI.ListViewItem, _ after: Bool?) {
      item.borderThickness = WinUI.Thickness(
        left: 0, top: after == false ? 2 : 0, right: 0, bottom: after == true ? 2 : 0)
      item.borderBrush =
        after == nil
        ? nil : WinUI.SolidColorBrush(UWP.Color(a: 255, r: 0, g: 120, b: 212))
    }

    /// What is said beside a title: fainter, but not where the user asked for contrast.
    private var dimmed: Double { DesktopDisplay.shared.increasedContrast ? 1 : 0.7 }

    /// The rows drawn again: light, dark or high contrast, their colours are not XAML's.
    private func redraw() {
      for (token, row) in rows { if let line = row.line { apply(line, to: row, token) } }
    }

    private func apply(_ line: SidebarNativeRow, to row: Row, _ token: String) {
      AutomationProperties.setName(row.item, line.accessibilityLabel)
      row.trailing.opacity = dimmed
      row.panel.margin = WinUI.Thickness(
        left: Double(line.indent) * 16, top: 6, right: 0, bottom: 6)
      if line.kind == .group, let icon = line.icon,
        FileManager.default.fileExists(atPath: icon.path)
      {
        row.groupIcon.source = WinUI.BitmapImage(WindowsFoundation.Uri(icon.absoluteString))
        row.groupIcon.visibility = .visible
      } else {
        row.groupIcon.visibility = .collapsed
      }
      switch line.kind {
      case .session:
        row.badge.visibility = .visible
        (row.badge.width, row.badge.height) = (32, 32)
        row.badgeText.fontFamily = WinUI.FontFamily(
          line.symbol == nil ? "Segoe UI Variable, Segoe UI" : NativeLook.symbolFont)
        row.badgeText.fontSize = line.symbol == nil ? 14 : 16
        row.badge.background = WinUI.SolidColorBrush(Self.color(line.colorHex))
        if let icon = line.icon, FileManager.default.fileExists(atPath: icon.path) {
          let image = WinUI.Image()
          image.source = WinUI.BitmapImage(WindowsFoundation.Uri(icon.absoluteString))
          row.badge.child = image
        } else {
          row.badge.child = row.badgeText
        }
        row.badgeText.text = line.symbol?.glyph ?? line.monogram
        row.badgeText.foreground = WinUI.SolidColorBrush(
          UWP.Color(a: 255, r: 255, g: 255, b: 255))
        row.title.fontWeight = UWP.FontWeight(weight: 400)
        row.title.opacity = 1
      case .group:
        row.badge.visibility = .visible
        row.badge.background = nil
        row.badge.child = row.badgeText
        // Segoe Fluent Icons' chevrons, down and right.
        (row.badge.width, row.badge.height) = (12, 20)
        row.badgeText.fontFamily = WinUI.FontFamily(NativeLook.symbolFont)
        row.badgeText.fontSize = 10
        row.badgeText.text = line.isExpanded ? "\u{E70D}" : "\u{E76C}"
        Self.setForeground(row.badgeText, nil)
        row.title.fontWeight = UWP.FontWeight(weight: 600)
        row.title.opacity = 1
      case .fold:
        row.badge.visibility = .collapsed
        row.title.fontWeight = UWP.FontWeight(weight: 400)
        row.title.opacity = dimmed
      }
      Self.set(row.title, line.title)
      Self.set(row.trailing, line.trailing)
      let isAlone = line.status.isEmpty && line.detail.isEmpty
      row.trailing.verticalAlignment = isAlone ? .center : .top
      row.trailing.margin = WinUI.Thickness(left: 0, top: isAlone ? 0 : 2, right: 0, bottom: 0)
      row.title.margin = WinUI.Thickness(
        left: 0, top: 0, right: line.trailing.isEmpty ? 0 : 48, bottom: 0)
      write(line, in: row.words)
      applyChildren(line, to: row, token)
    }

    /// "● Needs attention · Claude Code": the state in its colour, marked when it is more than idle,
    /// and bold when it waits for the user.
    private func write(_ line: SidebarNativeRow, in block: WinUI.TextBlock) {
      block.inlines.clear()
      block.visibility = line.status.isEmpty && line.detail.isEmpty ? .collapsed : .visible
      func append(_ text: String, _ brush: WinUI.Brush?, isBold: Bool = false) {
        let run = WinUI.Run()
        run.text = text
        if let brush { run.foreground = brush }
        if isBold { run.fontWeight = UWP.FontWeight(weight: 600) }
        block.inlines.append(run)
      }
      let faded: WinUI.Brush? =
        DesktopDisplay.shared.increasedContrast
        ? nil
        : WinUI.SolidColorBrush(NativePalette.color(.secondary, isDark: list.actualTheme == .dark))
      // A group has one word, the most pressing of its sessions' states.
      let state = line.kind == .group ? line.detail : line.status
      let agent = line.kind == .group ? "" : line.detail
      if !state.isEmpty {
        append(
          (line.tone == 0 ? "" : "\u{25CF} ") + state, toneBrush(line.tone) ?? faded,
          isBold: line.needsAttention)
      }
      if !agent.isEmpty { append((state.isEmpty ? "" : " \u{00B7} ") + agent, faded) }
    }

    /// A brush, or the theme's text: a foreground set to nil paints nothing in XAML, it does not
    /// fall back to the theme's.
    private static func setForeground(_ block: WinUI.TextBlock, _ brush: WinUI.Brush?) {
      if let brush {
        block.foreground = brush
      } else {
        try? block.clearValue(WinUI.TextBlock.foregroundProperty)
      }
    }

    private static func set(_ block: WinUI.TextBlock, _ text: String) {
      block.text = text
      block.visibility = text.isEmpty ? .collapsed : .visible
    }

    /// "#RRGGBB", or a grey for anything else.
    static func color(_ hex: String) -> UWP.Color {
      let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
      guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
        return UWP.Color(a: 255, r: 142, g: 142, b: 147)
      }
      return UWP.Color(
        a: 255, r: UInt8((value >> 16) & 0xFF), g: UInt8((value >> 8) & 0xFF),
        b: UInt8(value & 0xFF))
    }

    /// The state's colour, after its words: the theme's text for the rest, and in high contrast,
    /// where a selected row takes the user's own colours.
    private func toneBrush(_ tone: Int32) -> WinUI.Brush? {
      let role: DesktopPalette.Role
      switch tone {
      case 1: role = .accent
      case 2: role = .warning
      case 3: role = .error
      default: return nil
      }
      guard !DesktopDisplay.shared.increasedContrast else { return nil }
      return WinUI.SolidColorBrush(NativePalette.color(role, isDark: list.actualTheme == .dark))
    }
  }

  /// The list, as SwiftCrossUI places it: as large as the sidebar leaves it.
  struct SidebarListView: WinUIElementRepresentable {
    let list: WinUISidebarList

    func makeWinUIElement(context _: Context) -> WinUI.ListView {
      list.list
    }

    func updateWinUIElement(_: WinUI.ListView, context _: Context) {}

    func sizeThatFits(
      _ proposal: ProposedViewSize, winUIElement _: WinUI.ListView, context _: Context
    ) -> ViewSize {
      ViewSize(proposal.width ?? 260, proposal.height ?? 400)
    }
  }
#endif
