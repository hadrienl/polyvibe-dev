#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeDesktopComposition
  import WinUI
  import WindowsFoundation

  /// The aside: its name and its buttons, the messages, and the field under them (#921). What is
  /// around the messages has the colours of the session's theme, as they do.
  @MainActor
  final class WinUIAsideView {
    let element: WinUI.FrameworkElement
    private let editing: AsideEditing
    private let conversation: WinUIConversationView
    private let isDetached: Bool
    private let grid = WinUI.Grid()
    /// In the theme's own scheme, light or dark: the grid keeps the system's, and tells it.
    private let page = WinUI.Grid()
    private let title = WinUILinesView.label("")
    private let eraseButton: WinUI.Button
    private let empty = WinUILinesView.label(AsidePane.emptyText)
    private let waiting = WinUI.ProgressRing()
    private let failure: WinUI.Grid
    private let warning = NativeLook.glyph(.warning)
    private let reason = WinUILinesView.label("")
    private let retryButton = WinUI.Button()
    private let unavailable = WinUILinesView.label("")
    private let card = WinUI.Grid()
    private let quote: WinUI.Grid
    private let quoteTitle = WinUILinesView.label("")
    private let quoteExcerpt = WinUILinesView.label("")
    private let removeGlyph = NativeLook.glyph(.dismiss, size: 12)
    private let field = WinUI.TextBox()
    private let sendButton = WinUI.Button()
    private let sendGlyph = NativeLook.glyph(.send, size: 14)
    /// WinUI looks a button's resources up once: their colour follows the theme.
    private let sendFill = WinUI.SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    private var themes: DesktopConversationThemes?
    /// Its view is going away: nothing more is the user's.
    private var isEnded = false

    init(
      editing: AsideEditing, conversation: WinUIConversationView, isDetached: Bool,
      move: @escaping @MainActor () -> Void, leave: @escaping @MainActor () -> Void
    ) {
      self.editing = editing
      self.conversation = conversation
      self.isDetached = isDetached
      element = grid
      eraseButton = Self.button(NativeLook.glyph(.erase), AsidePane.eraseTitle)
      let moveButton = Self.button(
        NativeLook.glyph(isDetached ? .reattach : .detach),
        isDetached ? AsidePane.attachTitle : AsidePane.detachTitle)
      let removeButton = Self.button(removeGlyph, AsidePane.removeQuoteTitle)
      failure = WinUILinesView.row([warning, reason, retryButton], stretching: 1)
      let quoted = WinUI.StackPanel()
      quoted.children.append(quoteTitle)
      quoted.children.append(quoteExcerpt)
      quote = WinUILinesView.row([quoted, removeButton], stretching: 0)

      grid.rowSpacing = 8
      if isDetached {
        grid.padding = WinUI.Thickness(left: 16, top: 12, right: 16, bottom: 16)
      }
      title.fontWeight = UWP.FontWeight(weight: 600)
      title.textWrapping = .noWrap
      title.textTrimming = .characterEllipsis
      title.verticalAlignment = .center
      let top = WinUILinesView.row([title, eraseButton, moveButton], stretching: 0)
      Self.stack([top, page], stretching: 1, in: grid)

      for words in [empty, unavailable] {
        words.textAlignment = .center
        words.verticalAlignment = .center
      }
      empty.margin = WinUI.Thickness(left: 24, top: 24, right: 24, bottom: 24)
      unavailable.margin = WinUI.Thickness(left: 12, top: 12, right: 12, bottom: 12)
      let messages = WinUI.Grid()
      messages.children.append(conversation.page)
      messages.children.append(empty)
      waiting.width = 16
      waiting.height = 16
      waiting.minWidth = 16
      waiting.minHeight = 16
      waiting.horizontalAlignment = .left
      waiting.margin = WinUI.Thickness(left: 12, top: 8, right: 12, bottom: 4)
      NativeAccessibility.setLabel(AsidePane.waitingTitle, of: waiting)
      reason.isTextSelectionEnabled = true
      reason.verticalAlignment = .center
      warning.verticalAlignment = .top
      warning.margin = WinUI.Thickness(left: 0, top: 6, right: 0, bottom: 0)
      retryButton.content = AsidePane.retryTitle
      retryButton.verticalAlignment = .top
      failure.margin = WinUI.Thickness(left: 12, top: 8, right: 12, bottom: 4)
      page.cornerRadius = Self.corners(8)
      dressComposer()
      Self.stack([messages, waiting, failure, unavailable, card], stretching: 0, in: page)

      moveButton.click.addHandler { _, _ in NativeHooks.afterIdle { move() } }
      onClick(eraseButton) { $0.erase() }
      onClick(removeButton) { $0.removeQuote() }
      onClick(retryButton) { $0.retry() }
      onClick(sendButton) { $0.press() }
      field.textChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.commit() }
      }
      NativeInput.observeKeys(of: field) { [weak self] key in
        switch key.name {
        case .enter where !key.shift && !key.alt:
          // Held since the menu or the button the aside was opened from, it sends nothing.
          if !key.isRepeat { self?.act { $0.send() } }
          return true
        case .escape where key.isPlain:
          NativeHooks.afterIdle { leave() }
          return true
        default: return false
        }
      }
      // Before it is in a window, the grid does not know the scheme.
      grid.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.paint() } }
      grid.actualThemeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.paint() }
      }
      writeField()
    }

    private func dressComposer() {
      field.acceptsReturn = true
      field.textWrapping = .wrap
      field.placeholderText = AsidePane.placeholder
      NativeLook.makeFrameless(field)
      // One line at first, six at most.
      let line = 20 * DesktopDisplay.shared.textScale
      field.maxHeight = 6 * line + 14
      WinUI.ScrollViewer.setVerticalScrollBarVisibility(field, .auto)
      NativeAccessibility.setLabel(AsidePane.fieldLabel, of: field)

      sendButton.content = sendGlyph
      sendButton.width = 28
      sendButton.height = 28
      sendButton.minWidth = 0
      sendButton.minHeight = 0
      sendButton.padding = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      sendButton.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      sendButton.cornerRadius = Self.corners(14)
      sendButton.verticalAlignment = .bottom
      sendButton.margin = WinUI.Thickness(left: 0, top: 0, right: 4, bottom: 3)
      sendButton.background = sendFill
      if let resources = sendButton.resources {
        for state in ["PointerOver", "Pressed", "Disabled"] {
          _ = resources.insert("ButtonBackground\(state)", sendFill)
        }
      }

      for words in [quoteTitle, quoteExcerpt] {
        words.fontSize = 12
        words.textWrapping = .noWrap
        words.textTrimming = .characterEllipsis
      }
      quote.margin = WinUI.Thickness(left: 6, top: 0, right: 0, bottom: 4)
      let row = WinUILinesView.row([field, sendButton], stretching: 0)
      Self.stack([quote, row], stretching: 1, in: card)
      card.padding = WinUI.Thickness(left: 4, top: 4, right: 4, bottom: 4)
      card.margin = WinUI.Thickness(left: 10, top: 10, right: 10, bottom: 10)
      card.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
    }

    // MARK: - Pieces

    private static func button(_ glyph: WinUI.TextBlock, _ title: String) -> WinUI.Button {
      let button = WinUI.Button()
      button.content = glyph
      button.padding = WinUI.Thickness(left: 8, top: 7, right: 8, bottom: 7)
      button.verticalAlignment = .center
      NativeLook.makeSubtle(button)
      WinUI.ToolTipService.setToolTip(button, title)
      NativeAccessibility.setLabel(title, of: button)
      return button
    }

    private static func corners(_ radius: Double) -> WinUI.CornerRadius {
      WinUI.CornerRadius(
        topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    /// One under the other, the one at `stretching` taking the room left.
    private static func stack(
      _ parts: [WinUI.FrameworkElement], stretching: Int, in grid: WinUI.Grid
    ) {
      for (index, part) in parts.enumerated() {
        let row = WinUI.RowDefinition()
        row.height = WinUI.GridLength(
          value: 1, gridUnitType: index == stretching ? .star : .auto)
        grid.rowDefinitions.append(row)
        WinUI.Grid.setRow(part, Int32(index))
        grid.children.append(part)
      }
    }

    private func onClick(
      _ button: WinUI.Button, _ work: @escaping @MainActor (AsideEditing) -> Void
    ) {
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.act(work) }
      }
    }

    // MARK: - What it shows

    func show(_ contents: AsideEditing.Contents) {
      // Its own window says it already.
      title.text = isDetached ? "" : contents.title
      eraseButton.isEnabled = contents.canErase
      (eraseButton.content as? WinUI.TextBlock)?.opacity = contents.canErase ? 1 : 0.4
      Self.setShown(conversation.page, !contents.isEmpty)
      Self.setShown(empty, contents.isEmpty)
      Self.setShown(waiting, contents.isWaiting)
      waiting.isActive = contents.isWaiting
      Self.setShown(failure, contents.failure != nil)
      reason.text = contents.failure ?? ""
      retryButton.isEnabled = contents.unavailable == nil
      Self.setShown(unavailable, contents.unavailable != nil)
      unavailable.text = contents.unavailable ?? ""
      Self.setShown(card, contents.unavailable == nil)
      Self.setShown(quote, contents.quote != nil)
      quoteTitle.text = contents.quote?.title ?? ""
      quoteExcerpt.text = contents.quote?.excerpt ?? ""
      let action = contents.isAnswering ? AsidePane.stopTitle : AsidePane.sendTitle
      NativeLook.show(contents.isAnswering ? .stop : .send, size: 14, in: sendGlyph)
      WinUI.ToolTipService.setToolTip(sendButton, action)
      NativeAccessibility.setLabel(action, of: sendButton)
      sendButton.isEnabled = contents.canPress
      sendButton.opacity = contents.canPress ? 1 : 0.4
    }

    private static func setShown(_ element: WinUI.FrameworkElement, _ isShown: Bool) {
      element.visibility = isShown ? .visible : .collapsed
    }

    func applyThemes(_ themes: DesktopConversationThemes) {
      self.themes = themes
      paint()
    }

    private func paint() {
      guard !isEnded,
        let theme = themes.map({ grid.actualTheme == .dark ? $0.dark : $0.light })
      else { return }
      func brush(_ color: ThemeColor) -> WinUI.SolidColorBrush {
        WinUI.SolidColorBrush(NativeLook.color(color))
      }
      page.requestedTheme = theme.isDark ? .dark : .light
      page.background = brush(theme.background)
      let quiet = brush(theme.secondaryText)
      for words in [empty, unavailable, quoteTitle, quoteExcerpt] { words.foreground = quiet }
      warning.foreground = brush(theme.warning)
      reason.foreground = brush(theme.warning)
      removeGlyph.foreground = brush(theme.text)
      field.foreground = brush(theme.text)
      field.placeholderForeground = quiet
      if let family = theme.messageFontFamily { field.fontFamily = WinUI.FontFamily(family) }
      card.background = brush(theme.raised)
      card.borderBrush = brush(theme.border)
      card.cornerRadius = Self.corners(theme.layout.innerRadius)
      sendFill.color = NativeLook.color(theme.accent)
      sendGlyph.foreground = brush(theme.onAccent)
      // The page is a third of the session's: the margins of a wide one would take it all.
      var narrow = theme
      narrow.layout.sideMargin = min(theme.layout.sideMargin, 14)
      narrow.layout.topPadding = min(theme.layout.topPadding, 14)
      conversation.applyTheme(narrow)
    }

    // MARK: - The field

    /// A button's work, or the field's Return: the keyboard goes back to the field.
    private func act(_ work: @MainActor (AsideEditing) -> Void) {
      guard !isEnded else { return }
      // `TextChanged` comes on a later turn: what was typed last is read from the box.
      commit()
      work(editing)
      writeField()
      focus()
    }

    /// XAML ends its lines with a carriage return alone.
    private var written: String {
      field.text.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    }

    /// What was typed, unless the draft changed meanwhile without the field: that is what is kept.
    private func commit() {
      guard !isEnded else { return }
      guard editing.draft == lastDraft else { return writeField() }
      let text = written
      lastDraft = text
      editing.draft = text
    }

    /// The draft as the field last had it.
    private lazy var lastDraft = editing.draft

    /// The draft changed: written in the field, unless it came from there.
    func followDraft() {
      if !isEnded, editing.draft != lastDraft { writeField() }
    }

    private func writeField() {
      let wanted = editing.draft
      lastDraft = wanted
      guard wanted != written else { return }
      field.text = wanted.replacingOccurrences(of: "\n", with: "\r")
      NativeInput.moveCaretToEnd(of: field)
    }

    func focus() {
      // Once its flyout or its window is on screen.
      NativeHooks.afterIdle { [weak self] in
        guard let self, !self.isEnded else { return }
        _ = try? self.field.focus(.programmatic)
      }
    }

    func setSize(_ size: (width: Double, height: Double)) {
      // Inside the flyout's own padding and its greatest size.
      grid.width = min(size.width, 420)
      grid.height = min(size.height, 700)
    }

    /// The element may live until its flyout has closed.
    func end() {
      commit()
      isEnded = true
    }

    var fieldForProof: String { written }
    var blocksForProof: Int { conversation.blocks.count }
    var hasKeyboardForProof: Bool { field.focusState != .unfocused }
  }
#endif
