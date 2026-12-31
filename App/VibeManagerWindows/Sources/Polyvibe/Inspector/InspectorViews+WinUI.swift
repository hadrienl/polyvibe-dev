#if os(Windows)
  import Foundation
  import UWP
  import VibeDesktopComposition
  import VibePresentation
  import WinAppSDK
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// What a screen reader calls an element, when it is not what the element shows.
  @MainActor
  enum NativeAccessibility {
    static func setLabel(_ label: String, of element: WinUI.FrameworkElement) {
      AutomationProperties.setName(element, label)
    }
  }

  /// `DesktopPalette`, for the elements the application makes itself.
  @MainActor
  enum NativePalette {
    /// In the application's own scheme, for an element not in the window yet.
    static func color(_ role: DesktopPalette.Role, isDark: Bool? = nil) -> UWP.Color {
      let color = DesktopPalette.color(
        role, isDark: isDark ?? (WinUI.Application.current?.requestedTheme == .dark),
        increasedContrast: DesktopDisplay.shared.increasedContrast)
      func byte(_ value: Double) -> UInt8 { UInt8((value * 255).rounded()) }
      return UWP.Color(a: 255, r: byte(color.red), g: byte(color.green), b: byte(color.blue))
    }
  }

  /// A WinUI `Flyout` pointing at an element SwiftCrossUI or the sidebar made.
  @MainActor
  final class WinUIPopover {
    var onClosed: (@MainActor () -> Void)?
    private var flyout: WinUI.Flyout?

    func open(_ content: WinUI.FrameworkElement, at anchor: PopoverAnchor) {
      close()
      let flyout = WinUI.Flyout()
      flyout.content = content
      self.flyout = flyout
      flyout.closed.addHandler { [weak self, weak flyout] _, _ in
        MainActor.assumeIsolated {
          // The content goes to the next one.
          flyout?.content = nil
          guard let self, let flyout, self.flyout === flyout else { return }
          self.flyout = nil
          self.onClosed?()
        }
      }
      do {
        try flyout.showAt(anchor.element)
      } catch {
        // Its anchor is not in a window: nothing was shown.
        flyout.content = nil
        self.flyout = nil
        let closed = onClosed
        NativeHooks.afterIdle { closed?() }
      }
    }

    func close() {
      guard let flyout else { return }
      try? flyout.hide()
    }
  }

  /// `InspectorLine`s in a column that scrolls past its greatest height.
  @MainActor
  final class WinUILinesView {
    let element: WinUI.FrameworkElement
    private let column = WinUI.StackPanel()
    private let viewer: WinUI.ScrollViewer?
    private let width: Int
    private let perform: @MainActor (InspectorCommand) -> Void
    private var buttons: [InspectorCommand: WinUI.Button] = [:]

    init(
      scrolls: Bool = true, width: Int = InspectorLine.width,
      perform: @escaping @MainActor (InspectorCommand) -> Void
    ) {
      self.perform = perform
      self.width = width
      column.orientation = .vertical
      column.spacing = 6
      if scrolls {
        column.width = Double(width)
        let viewer = WinUI.ScrollViewer()
        viewer.horizontalScrollBarVisibility = .disabled
        viewer.verticalScrollBarVisibility = .auto
        viewer.maxHeight = Double(InspectorLine.maximumHeight)
        viewer.content = column
        self.viewer = viewer
        element = viewer
      } else {
        viewer = nil
        element = column
      }
    }

    /// A flyout is never taller than 758 points: past that it would scroll what scrolls already.
    func setMaximumHeight(_ height: Int) { viewer?.maxHeight = Double(min(height, 720)) }

    func show(_ lines: [InspectorLine]) {
      let focused = buttons.first { $0.value.focusState != .unfocused }?.key
      guard let children = column.children else { return }
      children.clear()
      buttons = [:]
      for line in lines {
        let made = make(line)
        made.margin = WinUI.Thickness(
          left: Double(line.indent) * 12, top: 0, right: 0, bottom: 0)
        // An account's is its cost's.
        if let help = line.help, !line.isAccount {
          ToolTipService.setToolTip(made, help)
          AutomationProperties.setHelpText(made, help)
        }
        children.append(made)
      }
      // The button pressed is drawn again: the keyboard stays on it.
      if let focused, let button = buttons[focused] { _ = try? button.focus(.programmatic) }
    }

    private func make(_ line: InspectorLine) -> WinUI.FrameworkElement {
      switch line.kind {
      case .heading(let text):
        let label = Self.label(text)
        label.fontWeight = UWP.FontWeight(weight: 600)
        return label
      case .caption(let text):
        let label = Self.label(text, tone: line.tone)
        label.fontSize = 12
        return label
      case .value(let title, let value):
        let name = Self.label(title, tone: line.tone == .secondary ? .secondary : .primary)
        let figure = Self.label(value, tone: line.tone)
        if let spoken = line.spoken { AutomationProperties.setName(figure, spoken) }
        if line.isStacked(in: width) {
          let box = WinUI.StackPanel()
          box.children.append(name)
          box.children.append(figure)
          return box
        }
        return Self.row([name, figure], stretching: 0)
      case .gauge(let fraction):
        let bar = WinUI.ProgressBar()
        bar.maximum = 1
        bar.value = fraction
        if let colour = Self.colour(line.tone) {
          bar.foreground = WinUI.SolidColorBrush(colour)
        }
        return bar
      case .separator:
        let rule = WinUI.Border()
        rule.height = 1
        rule.background = WinUI.SolidColorBrush(UWP.Color(a: 64, r: 128, g: 128, b: 128))
        return rule
      case .button(let title, let command):
        let button = WinUI.Button()
        button.content = title
        connect(button, command)
        return button
      case .link(let title, let command):
        let words = Self.label(title)
        words.fontSize = 12
        if !DesktopDisplay.shared.increasedContrast {
          words.foreground = WinUI.SolidColorBrush(NativePalette.color(.accent))
        }
        let button = WinUI.Button()
        button.content = words
        button.padding = WinUI.Thickness(left: 0, top: 2, right: 0, bottom: 2)
        NativeLook.makeSubtle(button)
        AutomationProperties.setName(button, title)
        connect(button, command)
        return button
      case .account(let name, let symbolName, let plan, let value):
        // The name and the plan in one text, which wraps by words before a long cost.
        let title = Self.label("")
        let words = WinUI.Run()
        words.text = name
        words.fontWeight = UWP.FontWeight(weight: 600)
        title.inlines.append(words)
        if let plan {
          let detail = WinUI.Run()
          detail.text = "  " + plan
          detail.fontSize = 12
          if !DesktopDisplay.shared.increasedContrast {
            detail.foreground = WinUI.SolidColorBrush(NativePalette.color(.secondary))
          }
          title.inlines.append(detail)
        }
        let cost = Self.label(value, tone: line.tone)
        cost.maxWidth = Double(width) / 2
        if let help = line.help {
          ToolTipService.setToolTip(cost, help)
          AutomationProperties.setHelpText(cost, help)
        }
        return Self.row(
          [NativeLook.glyph(Symbol(agent: symbolName), size: 14), title, cost], stretching: 1)
      case .disclosure(let title, let summary, let isExpanded, let command):
        var parts: [WinUI.FrameworkElement] = [
          NativeLook.glyph(isExpanded ? .open : .closed, size: 12), Self.label(title),
        ]
        if let summary { parts.append(Self.label(summary, tone: .secondary)) }
        let button = WinUI.Button()
        button.content = Self.row(parts, stretching: 1)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.background = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
        button.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.padding = WinUI.Thickness(left: 0, top: 4, right: 0, bottom: 4)
        // swift-winui projects no expand pattern: the state is in the name.
        AutomationProperties.setName(
          button,
          SpokenState.expanded(
            line.spoken ?? [title, summary].compactMap { $0 }.joined(separator: ", "), isExpanded))
        connect(button, command)
        return button
      }
    }

    private func connect(_ button: WinUI.Button, _ command: InspectorCommand) {
      buttons[command] = button
      button.click.addHandler { [weak self] _, _ in
        // Its lines are drawn again, this button with them: once WinUI is done with the click.
        NativeHooks.afterIdle { self?.perform(command) }
      }
    }

    /// Elements on a line, one of them taking what the others leave.
    static func row(_ elements: [WinUI.FrameworkElement], stretching: Int) -> WinUI.Grid {
      let grid = WinUI.Grid()
      grid.columnSpacing = 8
      for (index, element) in elements.enumerated() {
        let column = WinUI.ColumnDefinition()
        column.width = WinUI.GridLength(
          value: 1, gridUnitType: index == stretching ? .star : .auto)
        grid.columnDefinitions.append(column)
        WinUI.Grid.setColumn(element, Int32(index))
        grid.children.append(element)
      }
      return grid
    }

    static func label(_ text: String, tone: InspectorLine.Tone = .primary) -> WinUI.TextBlock {
      let label = WinUI.TextBlock()
      label.text = text
      label.textWrapping = .wrap
      if tone == .secondary, !DesktopDisplay.shared.increasedContrast { label.opacity = 0.7 }
      if tone == .critical { label.fontWeight = UWP.FontWeight(weight: 600) }
      if let colour = colour(tone) { label.foreground = WinUI.SolidColorBrush(colour) }
      return label
    }

    private static func colour(_ tone: InspectorLine.Tone) -> UWP.Color? {
      // Windows' contrast theme has its own, whatever the application's scheme says.
      guard !DesktopDisplay.shared.increasedContrast else { return nil }
      return switch tone {
      case .primary, .secondary: nil
      case .good: NativePalette.color(.good)
      case .warning: NativePalette.color(.warning)
      case .critical: NativePalette.color(.error)
      }
    }
  }

  /// The notes of a session: their header, what went wrong, and the text, a `TextBox` with WinUI's
  /// own undo. A `TextBox` draws no link: the "Links" button lists the addresses of the notes.
  @MainActor
  final class WinUINotesView {
    let element: WinUI.FrameworkElement
    private let editing: NotesEditing
    private let grid = WinUI.Grid()
    private let title: WinUI.TextBlock
    private let state: WinUI.TextBlock
    private let lines: WinUILinesView
    private let links = WinUI.Button()
    private let text = WinUI.TextBox()
    /// The model is writing the text: it is not the user's.
    private var applying = false

    private let isDetached: Bool

    init(
      editing: NotesEditing, isDetached: Bool, move: @escaping @MainActor () -> Void,
      leave: @escaping @MainActor () -> Void
    ) {
      self.editing = editing
      self.isDetached = isDetached
      element = grid
      grid.rowSpacing = 8
      if isDetached {
        grid.padding = WinUI.Thickness(left: 16, top: 12, right: 16, bottom: 16)
      }
      title = WinUILinesView.label("")
      title.fontWeight = UWP.FontWeight(weight: 600)
      title.textWrapping = .noWrap
      title.textTrimming = .characterEllipsis
      title.verticalAlignment = .center
      state = WinUILinesView.label("", tone: .secondary)
      state.verticalAlignment = .center
      links.content = NotesPane.linksTitle
      NativeLook.makeSubtle(links)
      links.flyout = WinUI.MenuFlyout()
      let moveButton = WinUI.Button()
      let moveTitle = isDetached ? NotesPane.attachTitle : NotesPane.detachTitle
      moveButton.content = NativeLook.glyph(isDetached ? .reattach : .detach)
      moveButton.padding = WinUI.Thickness(left: 8, top: 7, right: 8, bottom: 7)
      NativeLook.makeSubtle(moveButton)
      ToolTipService.setToolTip(moveButton, moveTitle)
      AutomationProperties.setName(moveButton, moveTitle)
      lines = WinUILinesView(scrolls: false) { [weak editing] in editing?.perform($0) }

      text.acceptsReturn = true
      text.textWrapping = .wrap
      text.placeholderText = NotesEditing.placeholder
      text.verticalAlignment = .stretch
      WinUI.ScrollViewer.setVerticalScrollBarVisibility(text, .auto)
      AutomationProperties.setName(text, editing.accessibilityLabel)

      let top = WinUILinesView.row([title, state, links, moveButton], stretching: 0)
      for (index, part) in [top, lines.element, text].enumerated() {
        let row = WinUI.RowDefinition()
        row.height = WinUI.GridLength(value: 1, gridUnitType: index == 2 ? .star : .auto)
        grid.rowDefinitions.append(row)
        WinUI.Grid.setRow(part, Int32(index))
        grid.children.append(part)
      }

      moveButton.click.addHandler { _, _ in NativeHooks.afterIdle { move() } }
      text.textChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.changed() }
      }
      text.selectionChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.keepSelection() }
      }
      text.lostFocus.addHandler { [weak editing] _, _ in
        MainActor.assumeIsolated { editing?.save() }
      }
      text.previewKeyDown.addHandler { _, args in
        guard let args, args.key == .escape else { return }
        args.handled = true
        NativeHooks.afterIdle { leave() }
      }
      editing.onTextReplaced { [weak self] in self?.writeText() }
      writeText()
      restoreSelection()
    }

    /// `TextChanged` comes on a later turn: what was typed last is read from the box.
    func commit() { changed() }

    func end() {
      commit()
      keepSelection()
      editing.onTextReplaced {}
      // Nothing more is the user's: the element may live until its flyout has closed.
      applying = true
    }

    func setSize(_ size: (width: Double, height: Double)) {
      // Inside the flyout's own padding and its greatest size.
      grid.width = min(size.width, 420)
      grid.height = min(size.height, 700)
    }

    func focus() {
      // Once its flyout or its window is on screen.
      NativeHooks.afterIdle { [weak self] in _ = try? self?.text.focus(.programmatic) }
    }

    func show(_ header: NotesEditing.Header) {
      // Its own window says it already.
      title.text = isDetached ? "" : header.title
      state.text = header.state
      ToolTipService.setToolTip(state, header.help)
      AutomationProperties.setName(state, header.spoken)
      lines.show(header.lines)
      lines.element.visibility = header.lines.isEmpty ? .collapsed : .visible
      // The notes were read, or could not be.
      text.isReadOnly = !editing.isEditable
    }

    // MARK: - The text

    /// What the box shows, for the interface proof.
    var shownText: String { current }

    func type(_ string: String) { text.text = string }

    /// XAML ends its lines with a carriage return alone: one unit, as the model's line feed, so
    /// that positions are the same in both.
    private var current: String {
      text.text.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    }

    /// The model's text into the box: not an edit to undo.
    private func writeText() {
      let wanted = editing.text
      if wanted != current {
        text.text = wanted.replacingOccurrences(of: "\n", with: "\r")
        try? text.clearUndoRedoHistory()
      }
      restoreSelection()
      showLinks()
    }

    private func changed() {
      // Raised after the text was set, on a later turn: what is the model's already is no edit.
      let typed = current
      guard !applying, typed != editing.text else { return }
      editing.edited(typed)
      showLinks()
    }

    private func showLinks() {
      let found = editing.links()
      links.visibility = found.isEmpty ? .collapsed : .visible
      let menu = WinUI.MenuFlyout()
      for link in found {
        let item = WinUI.MenuFlyoutItem()
        item.text = link.url.absoluteString
        item.click.addHandler { [weak editing] _, _ in
          MainActor.assumeIsolated { editing?.open(link) }
        }
        menu.items.append(item)
      }
      links.flyout = menu
    }

    // MARK: - The cursor

    private func keepSelection() {
      guard !applying, current == editing.text else { return }
      editing.selection = NSRange(
        location: Int(text.selectionStart), length: Int(text.selectionLength))
    }

    private func restoreSelection() {
      let count = editing.text.utf16.count
      let selection = editing.selection
      let start = min(max(selection.location, 0), count)
      let length = min(max(selection.length, 0), count - start)
      applying = true
      try? text.select(Int32(start), Int32(length))
      applying = false
    }
  }

  extension WinUI.Window {
    /// Brings the application's window forward, with the keyboard.
    func takeKeyboard() { try? activate() }
  }

  /// The notes, or the aside (#921), in a window of their own, above Polyvibe's.
  @MainActor
  final class WinUINotesWindow {
    var onClosed: (@MainActor () -> Void)?
    var onActive: (@MainActor (Bool) -> Void)?
    private(set) var isActive = false
    private var window: WinUI.Window?
    private let page = WinUI.Grid()

    init(size: (width: Double, height: Double), above main: WinUI.Window?) {
      let window = WinUI.Window()
      self.window = window
      window.content = page
      WindowPlacement.showIcon(on: window)
      dress()
      // Its text follows the scheme by itself: so does what is behind it.
      page.actualThemeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.dress() }
      }
      if let handle = window.getHWND() {
        // Owned by the application's window: above it, minimized and closed with it.
        if let owner = main?.getHWND() {
          SetWindowLongPtrW(handle, GWLP_HWNDPARENT, LONG_PTR(Int(bitPattern: owner)))
        }
        let scale = Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI)
        try? window.appWindow.resizeClient(
          UWP.SizeInt32(
            width: Int32(size.width * max(scale, 1)), height: Int32(size.height * max(scale, 1))))
      }
      window.closed.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.window != nil else { return }
          self.window = nil
          self.page.children.clear()
          self.onClosed?()
        }
      }
      window.activated.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let args else { return }
          self?.isActive = args.windowActivationState != .deactivated
          self?.onActive?(args.windowActivationState != .deactivated)
        }
      }
    }

    var size: (width: Double, height: Double)? {
      guard let window, let handle = window.getHWND() else { return nil }
      let scale = max(Double(GetDpiForWindow(handle)) / Double(USER_DEFAULT_SCREEN_DPI), 1)
      let size = window.appWindow.clientSize
      return (Double(size.width) / scale, Double(size.height) / scale)
    }

    private func dress() {
      guard let window else { return }
      NativeLook.dressSmall(window, isDark: page.actualTheme == .dark)
    }

    func setTitle(_ title: String) { window?.title = title }

    func open(_ content: WinUI.FrameworkElement, takesKeyboard: Bool) {
      guard let window else { return }
      page.children.clear()
      page.children.append(content)
      if takesKeyboard {
        try? window.activate()
      } else {
        try? window.appWindow.show(false)
      }
    }

    func takeKeyboard() { window?.takeKeyboard() }

    func close() {
      guard let window else { return }
      self.window = nil
      onClosed = nil
      onActive = nil
      page.children.clear()
      try? window.close()
    }
  }
#endif
