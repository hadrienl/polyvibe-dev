#if os(Windows)
  import Foundation
  import UWP
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibePresentation
  import WinUI
  import WindowsFoundation

  /// Draws the blocks of the conversation as WinUI elements (#881), as the Mac's views do: the
  /// user's messages in a bubble on the right, tools in cards that unfold, code on its own ground,
  /// tables in cells. Prose stays one selectable `TextBlock` as long as nothing cuts it; the whole
  /// message is copied from its menu.
  @MainActor
  final class ConversationElements {
    typealias Target = ConversationFold.Target

    var theme: ConversationTheme { didSet { brushes = [:] } }
    var perform: (ConversationTextAction) -> Void = { _ in }
    /// What each block on screen is made of, by its identifier.
    private var drawn: [String: Drawn] = [:]
    /// The title just clicked, and how it had the keyboard: its block is drawn again, and the new
    /// title takes the keyboard back.
    private(set) var clicked: (target: Target, focus: WinUI.FocusState)?

    private var brushes: [String: WinUI.SolidColorBrush] = [:]
    private static let monospace = "Cascadia Mono, Consolas"
    private static let fontSize = 14.0
    private static let indentStep = 20.0

    /// Held as long as the block is shown: the page alone keeps WinUI's elements, not the objects
    /// that stand for them here.
    private final class Drawn {
      var folds: [Target: WinUI.Button] = [:]
      /// The texts of a message and their menu; a tool's have WinUI's own.
      var texts: [WinUI.TextBlock] = []
      var flyout: WinUI.MenuFlyout?
      /// The day over the message.
      var day: WinUI.FrameworkElement?
      var runs: [WinUI.Button] = []
      /// Whether the command of its code can be run now, `nil` for no button.
      var canRun: Bool?
      /// Where each passage starts (`ConversationParagraph.passage`): the text it is in, and its
      /// first words there; a table is an element whole.
      var passages: [Int: (element: WinUI.FrameworkElement, run: WinUI.Run?)] = [:]
      /// The bookmarks set, each beside its passage, and what holds them.
      var marks: [(passage: Int, button: WinUI.Button)] = []
      var root: WinUI.FrameworkElement?
      /// The room of each image, filled once it is read.
      var pictures: [(attachment: MessageAttachment, room: WinUI.Button)] = []
      /// The places of the passages, for the size the message had: read again once it has another.
      var places: (width: Double, height: Double, tops: [PassagePlace])?

      /// A passage may be several paragraphs: it starts at the first.
      func start(_ passage: Int?, at element: WinUI.FrameworkElement, _ run: WinUI.Run?) {
        guard let passage, passages[passage] == nil else { return }
        passages[passage] = (element, run)
      }
    }

    /// How far under the top of its block a passage is, and the height of its first line.
    typealias PassagePlace = (passage: Int, top: Double, height: Double)

    init(theme: ConversationTheme) { self.theme = theme }

    // MARK: - Blocks

    /// How far left of a message its bookmark is.
    static let markWidth = 26.0

    /// The room under a day.
    private static let dayMargin = 14.0

    /// How far under the top of its block a message starts: under the day it opens.
    func messageTop(of id: String) -> Double {
      drawn[id]?.day.map { $0.actualHeight + Self.dayMargin } ?? 0
    }

    /// A button that runs a command, of those drawn: for the interface's proof.
    var drawnRunButton: WinUI.Button? { drawn.values.lazy.compactMap(\.runs.first).first }

    /// Whether the commands of a block drawn can be run now, its buttons left where they are.
    func showWhetherRuns(_ block: ConversationTextBlock) {
      guard let message = drawn[block.id], let canRun = block.canRun, canRun != message.canRun
      else { return }
      message.canRun = canRun
      for button in message.runs { Self.show(button, isEnabled: canRun) }
    }

    private static func show(_ button: WinUI.Button, isEnabled: Bool) {
      button.isEnabled = isEnabled
      button.opacity = isEnabled ? 1 : 0.45
    }

    /// The passages of a message in their order, once it is laid out: none of one that is folded.
    func places(of id: String) -> [PassagePlace] {
      guard let message = drawn[id], let root = message.root, root.actualHeight > 0 else {
        return []
      }
      if let places = message.places, places.width == root.actualWidth,
        places.height == root.actualHeight
      {
        return places.tops
      }
      let tops = message.passages.compactMap { passage, start -> PassagePlace? in
        var inside = WindowsFoundation.Rect(
          x: 0, y: 0, width: 0, height: Float(start.element.actualHeight))
        if let run = start.run {
          guard let rect = try? run.contentStart.getCharacterRect(.forward) else { return nil }
          inside = rect
        }
        guard
          let point = try? start.element.transformToVisual(root)?.transformPoint(
            Point(x: 0, y: inside.y))
        else { return nil }
        return (passage, Double(point.y), Double(inside.height))
      }.sorted { $0.top < $1.top }
      message.places = (root.actualWidth, root.actualHeight, tops)
      return tops
    }

    /// The passage level with a point under the top of the block, or the one over it.
    func passage(at y: Double, of id: String) -> Int {
      let places = places(of: id)
      return (places.last { $0.top <= y } ?? places.first)?.passage ?? 0
    }

    /// The passage the selection of text starts in.
    func selectedPassage() -> (blockID: String, passage: Int)? {
      for (id, message) in drawn {
        guard let root = message.root,
          let text = message.texts.first(where: { !$0.selectedText.isEmpty }),
          let rect = try? text.selectionStart.getCharacterRect(.forward),
          let point = try? text.transformToVisual(root)?.transformPoint(
            Point(x: 0, y: rect.y + rect.height / 2))
        else { continue }
        return (id, passage(at: Double(point.y), of: id))
      }
      return nil
    }

    /// Puts each bookmark beside its passage: once the message is laid out, then each time its
    /// lines wrap otherwise.
    private func layOutMarks(of id: String) {
      guard let message = drawn[id] else { return }
      let places = places(of: id)
      let head = messageTop(of: id)
      for mark in message.marks {
        let top = places.first { $0.passage == mark.passage }.map { $0.top - head } ?? 0
        guard abs(mark.button.margin.top - top) > 0.5 else { continue }
        mark.button.margin = WinUI.Thickness(
          left: -Self.markWidth, top: max(top, 0), right: 0, bottom: 0)
      }
    }

    /// The passage the pointer is on, which the menu of its message marks.
    var pointed: (blockID: String, passage: Int)?

    func element(of block: ConversationTextBlock) -> WinUI.FrameworkElement {
      let element = whole(block)
      drawn[block.id]?.root = element
      return element
    }

    private func whole(_ block: ConversationTextBlock) -> WinUI.FrameworkElement {
      guard block.headCount > 0, let line = block.paragraphs.first else {
        return message(of: block)
      }
      var rest = block
      rest.paragraphs.removeFirst()
      let message = self.message(of: rest)
      let day = self.day(line)
      day.margin = WinUI.Thickness(left: 0, top: 4, right: 0, bottom: Self.dayMargin)
      drawn[block.id]?.day = day
      let stack = WinUI.StackPanel()
      stack.children.append(day)
      stack.children.append(message)
      return stack
    }

    private func message(of block: ConversationTextBlock) -> WinUI.FrameworkElement {
      let element = content(of: block)
      guard block.mark == .set else { return element }
      let grid = WinUI.Grid()
      grid.children.append(element)
      let id = block.id
      for passage in block.bookmarks.map(\.passage) {
        let button = mark(on: passage, of: id)
        drawn[id]?.marks.append((passage, button))
        grid.children.append(button)
      }
      grid.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.layOutMarks(of: id) }
      }
      return grid
    }

    /// A bookmark set, beside the message, out of the column: nothing in it moves.
    private func mark(on passage: Int, of id: String) -> WinUI.Button {
      let glyph = NativeLook.glyph(.bookmark, size: 14)
      glyph.foreground = brush(theme.accent)
      let button = subtleButton(name: MomentLook.removeBookmark)
      button.content = glyph
      button.padding = WinUI.Thickness(left: 4, top: 3, right: 4, bottom: 3)
      button.margin = WinUI.Thickness(left: -Self.markWidth, top: 0, right: 0, bottom: 0)
      button.horizontalAlignment = .left
      button.verticalAlignment = .top
      WinUI.ToolTipService.setToolTip(button, MomentLook.removeBookmark)
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.perform(.toggleBookmark(id, passage: passage)) }
      }
      return button
    }

    /// The block some text is selected in.
    var selectedBlockID: String? {
      drawn.first { $0.value.texts.contains { !$0.selectedText.isEmpty } }?.key
    }

    private func content(of block: ConversationTextBlock) -> WinUI.FrameworkElement {
      let pieces = ConversationPiece.pieces(of: block)
      let isStatus = block.isPageLine
      let message = Drawn()
      message.canRun = block.canRun
      // A tool's card has WinUI's own menu, which copies the text selected.
      if !isStatus, !pieces.contains(where: \.isSection) { addMenu(to: message, of: block) }
      drawn[block.id] = message
      let element = stack(pieces, in: message)
      if isStatus || block.id == "status" { element.horizontalAlignment = .center }
      if block.id == "status" {
        element.margin = WinUI.Thickness(left: 0, top: 72, right: 0, bottom: 0)
      }
      return element
    }

    /// Forgets blocks taken off the page.
    func forget(_ blocks: ArraySlice<ConversationTextBlock>) {
      for block in blocks { drawn[block.id] = nil }
    }

    func title(of target: Target) -> WinUI.Button? {
      drawn.values.lazy.compactMap { $0.folds[target] }.first
    }

    /// The title the keyboard is on in a block about to be drawn again.
    func titleWithKeyboard(in blocks: ArraySlice<ConversationTextBlock>) -> (
      target: Target, button: WinUI.Button
    )? {
      for block in blocks {
        if let fold = drawn[block.id]?.folds.first(where: { $0.value.focusState == .keyboard }) {
          return (fold.key, fold.value)
        }
      }
      return nil
    }

    func takeClicked() -> (target: Target, focus: WinUI.FocusState)? {
      defer { clicked = nil }
      return clicked
    }

    private func stack(_ pieces: [ConversationPiece], in message: Drawn, isInside: Bool = false)
      -> WinUI.StackPanel
    {
      let stack = WinUI.StackPanel()
      for (index, piece) in pieces.enumerated() {
        guard let element = self.element(of: piece, in: message, isInside: isInside) else {
          continue
        }
        var above = index == 0 ? 0 : theme.layout.paragraphSpacing
        if index > 0, piece.isItem, pieces[index - 1].isItem { above = 4 }
        if index > 0, isInside, piece.isSection, pieces[index - 1].isSection { above = 6 }
        let margin = element.margin
        element.margin = WinUI.Thickness(
          left: margin.left + Double(piece.indent) * Self.indentStep, top: above,
          right: margin.right, bottom: 0)
        stack.children.append(element)
      }
      return stack
    }

    private func element(of piece: ConversationPiece, in message: Drawn, isInside: Bool)
      -> WinUI.FrameworkElement?
    {
      switch piece.content {
      case .text(let lines): text(lines, in: message)
      case .item(let line): item(line, in: message)
      case .code(let lines): code(lines, in: message, isInside: isInside)
      case .table(let rows): table(rows, in: message)
      case .quote(let pieces): quote(pieces, in: message, isInside: isInside)
      case .rule: rule()
      case .message(let author, let pieces): self.message(author, pieces, in: message)
      case .attachment(let line): attachment(line, in: message)
      case .section(let line, let title, let pieces): section(line, title, pieces, in: message)
      case .control(let line): control(line)
      case .day(let line): day(line)
      }
    }

    // MARK: - Text

    private func text(
      _ lines: [ConversationParagraph], in message: Drawn, scale: Double = 1
    ) -> WinUI.TextBlock {
      let block = textBlock(scale: scale)
      var writer = Writer(elements: self, block: block, scale: scale)
      for (index, line) in lines.enumerated() {
        if index > 0 {
          // Two paragraphs have a line between them; the lines of a list do not.
          let isTight = line.kind == .line && lines[index - 1].kind == .line
          writer.breakLine(isTight ? 1 : 2)
        }
        writer.start()
        writer.write(line.spans)
        message.start(line.passage, at: block, writer.first)
      }
      writer.finish()
      register(block, in: message)
      return block
    }

    private func textBlock(scale: Double = 1, isCode: Bool = false) -> WinUI.TextBlock {
      let block = WinUI.TextBlock()
      block.isTextSelectionEnabled = true
      block.textWrapping = .wrap
      block.fontSize = Self.fontSize * scale
      block.fontFamily = isCode ? codeFamily : messageFamily
      // Segoe UI's own line is 1.33 times its size.
      block.lineHeight = (Self.fontSize * scale * 1.33 * max(theme.layout.lineHeight - 0.13, 1))
        .rounded()
      return block
    }

    private var messageFamily: WinUI.FontFamily {
      WinUI.FontFamily(
        theme.messageFontFamily.map(desktopFontSource) ?? "Segoe UI Variable Text, Segoe UI")
    }

    private var codeFamily: WinUI.FontFamily {
      WinUI.FontFamily(theme.codeFontFamily.map(desktopFontSource) ?? Self.monospace)
    }

    private func register(_ block: WinUI.TextBlock, in message: Drawn) {
      guard let flyout = message.flyout else { return }
      message.texts.append(block)
      block.contextFlyout = flyout
    }

    /// Writes spans into a text block, and remembers where its code is: a highlighter counts as
    /// the block does, in UTF-16 code units.
    private struct Writer {
      let elements: ConversationElements
      let block: WinUI.TextBlock
      let scale: Double
      var position = 0
      /// The first words of the line being written.
      var first: WinUI.Run?
      var code: [ConversationTextRole: [WinUI.TextRange]] = [:]

      init(elements: ConversationElements, block: WinUI.TextBlock, scale: Double = 1) {
        self.elements = elements
        self.block = block
        self.scale = scale
      }

      @MainActor
      mutating func breakLine(_ count: Int = 1) {
        let run = WinUI.Run()
        run.text = String(repeating: "\n", count: count)
        block.inlines.append(run)
        position += count
      }

      /// - Parameter isEmpty: an empty line has words of no length, which say where it is.
      @MainActor
      mutating func start(isEmpty: Bool = false) {
        first = nil
        guard isEmpty else { return }
        let run = WinUI.Run()
        block.inlines.append(run)
        first = run
      }

      @MainActor
      mutating func write(_ spans: [ConversationSpan], isInCode: Bool = false) {
        // One link however many styles its words have: each would be a stop of Tab.
        var last: (action: ConversationTextAction, link: WinUI.Hyperlink)?
        for span in spans where !span.text.isEmpty {
          let run = WinUI.Run()
          if first == nil { first = run }
          run.text = span.text
          elements.style(run, span.style, scale: scale, isInCode: isInCode)
          let length = span.text.utf16.count
          if span.style.isCode {
            code[span.style.color, default: []].append(
              WinUI.TextRange(startIndex: Int32(position), length: Int32(length)))
          }
          position += length
          guard let action = span.action else {
            last = nil
            block.inlines.append(run)
            continue
          }
          if let last, last.action == action {
            last.link.inlines.append(run)
            continue
          }
          let link = WinUI.Hyperlink()
          last = (action, link)
          link.inlines.append(run)
          link.underlineStyle = span.style.isUnderlined ? .single : .none
          link.foreground = elements.brush(elements.theme.color(span.style.color))
          link.click.addHandler { [weak elements] _, _ in
            MainActor.assumeIsolated { elements?.perform(action) }
          }
          block.inlines.append(link)
        }
      }

      /// The ground behind the words of code. In high contrast Windows gives a highlighted text a
      /// colour of its own, which could not be read on it: there is none then.
      @MainActor
      func finish() {
        guard !DesktopDisplay.shared.increasedContrast, !code.isEmpty,
          let highlighters = block.textHighlighters
        else { return }
        for (role, ranges) in code {
          let highlighter = WinUI.TextHighlighter()
          highlighter.background = elements.brush(elements.theme.codeBackground)
          // It draws its text in its own colour, black unless told, never in the run's.
          highlighter.foreground = elements.brush(elements.theme.color(role))
          guard let target = highlighter.ranges else { continue }
          for range in ranges { target.append(range) }
          highlighters.append(highlighter)
        }
      }
    }

    private func style(
      _ run: WinUI.Run, _ style: ConversationSpanStyle, scale: Double, isInCode: Bool
    ) {
      run.foreground = brush(theme.color(style.color))
      if style.isBold { run.fontWeight = UWP.FontWeight(weight: 600) }
      if style.isItalic { run.fontStyle = .italic }
      if style.isMonospaced, !isInCode {
        run.fontFamily = codeFamily
        // Cascadia is wide beside Segoe.
        run.fontSize = Self.fontSize * scale * style.scale * 0.93
      } else if style.scale != 1 {
        run.fontSize = Self.fontSize * scale * style.scale
      }
      if style.isStrikethrough { run.textDecorations = .strikethrough }
    }

    /// An item: its marker, and its text aligned beside it.
    private func item(_ line: ConversationParagraph, in message: Drawn) -> WinUI.Grid {
      let marker = line.spans.first?.text.trimmingCharacters(in: .whitespaces) ?? ""
      let grid = WinUI.Grid()
      grid.columnSpacing = 6
      grid.columnDefinitions.append(
        Self.column(max(Double(marker.count) * 8, 14), .pixel))
      grid.columnDefinitions.append(Self.column(1, .star))
      let sign = textBlock()
      sign.isTextSelectionEnabled = false
      sign.horizontalAlignment = .right
      sign.text = marker
      sign.foreground = brush(theme.color(line.spans.first?.style.color ?? .secondary))
      grid.children.append(sign)
      var rest = line
      rest.spans.removeFirst(min(1, rest.spans.count))
      let words = text([rest], in: message)
      WinUI.Grid.setColumn(words, 1)
      grid.children.append(words)
      return grid
    }

    // MARK: - Grounds

    private func quote(_ pieces: [ConversationPiece], in message: Drawn, isInside: Bool)
      -> WinUI.Border
    {
      let border = WinUI.Border()
      border.borderThickness = WinUI.Thickness(left: 3, top: 0, right: 0, bottom: 0)
      border.borderBrush = brush(theme.border)
      border.padding = WinUI.Thickness(left: 12, top: 0, right: 0, bottom: 0)
      border.child = stack(pieces, in: message, isInside: isInside)
      return border
    }

    private func rule() -> WinUI.Border {
      let line = WinUI.Border()
      line.height = 1
      line.background = brush(theme.border)
      return line
    }

    /// Lines of code, each group of neighbours on its own ground: a diff's added and removed ones.
    private func code(_ lines: [ConversationParagraph], in message: Drawn, isInside: Bool)
      -> WinUI.Border
    {
      let groups = WinUI.StackPanel()
      var rest = lines[...]
      while let first = rest.first {
        let ground = first.style.background
        let group = rest.prefix { $0.style.background == ground }
        rest = rest.dropFirst(group.count)
        let block = textBlock(scale: 0.9, isCode: true)
        block.lineHeight = 18
        var writer = Writer(elements: self, block: block, scale: 0.9)
        for (index, line) in group.enumerated() {
          if index > 0 { writer.breakLine() }
          writer.start(isEmpty: line.text.isEmpty)
          writer.write(line.spans, isInCode: true)
          message.start(line.passage, at: block, writer.first)
        }
        register(block, in: message)
        let band = WinUI.Border()
        band.padding = WinUI.Thickness(left: 12, top: 0, right: 12, bottom: 0)
        if let ground, ground != .code { band.background = self.ground(theme.color(ground)) }
        band.child = block
        groups.children.append(band)
      }
      let box = card(theme.codeBackground, radius: theme.layout.innerRadius)
      groups.margin = WinUI.Thickness(left: 0, top: 9, right: 0, bottom: 9)
      guard !isInside else {
        box.child = groups
        return box
      }
      let grid = WinUI.Grid()
      grid.columnDefinitions.append(Self.column(1, .star))
      grid.columnDefinitions.append(Self.column(1, .auto))
      grid.children.append(groups)
      let copy = copyButton(lines.map(\.text).joined(separator: "\n"))
      if let command = lines.first?.command, let canRun = message.canRun {
        let run = runButton(command, isEnabled: canRun)
        message.runs.append(run)
        let buttons = WinUI.StackPanel()
        buttons.orientation = .horizontal
        buttons.children.append(run)
        buttons.children.append(copy)
        WinUI.Grid.setColumn(buttons, 1)
        grid.children.append(buttons)
      } else {
        WinUI.Grid.setColumn(copy, 1)
        grid.children.append(copy)
      }
      box.child = grid
      return box
    }

    /// Runs the command the block shows whole (#548): the reader checks it again.
    private func runButton(_ command: String, isEnabled: Bool) -> WinUI.Button {
      let button = subtleButton(name: MomentLook.runCommand)
      button.content = label(
        .doing, String(localized: "Run", bundle: .target("VibeConversationUI")),
        theme.secondaryText)
      button.padding = WinUI.Thickness(left: 8, top: 5, right: 8, bottom: 5)
      button.margin = WinUI.Thickness(left: 0, top: 3, right: 0, bottom: 0)
      button.verticalAlignment = .top
      Self.show(button, isEnabled: isEnabled)
      WinUI.ToolTipService.setToolTip(button, MomentLook.runCommand)
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.perform(.runCommand(command)) }
      }
      return button
    }

    private func copyButton(_ code: String) -> WinUI.Button {
      let name = String(localized: "Copy the code", bundle: .target("VibeConversationUI"))
      let button = subtleButton(name: name)
      let glyph = NativeLook.glyph(.copy, size: 14)
      glyph.foreground = brush(theme.secondaryText)
      button.content = glyph
      button.padding = WinUI.Thickness(left: 8, top: 7, right: 8, bottom: 7)
      button.margin = WinUI.Thickness(left: 0, top: 3, right: 3, bottom: 0)
      button.verticalAlignment = .top
      WinUI.ToolTipService.setToolTip(button, name)
      button.click.addHandler { [glyph] _, _ in
        MainActor.assumeIsolated {
          SystemActions.hooks.copy(code)
          NativeLook.show(.done, size: 14, in: glyph)
          Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            NativeLook.show(.copy, size: 14, in: glyph)
          }
        }
      }
      return button
    }

    private func table(_ rows: [ConversationParagraph], in message: Drawn) -> WinUI.Border {
      let grid = WinUI.Grid()
      let cells = rows.map { row -> (cells: [[ConversationSpan]], isHeader: Bool) in
        guard case .row(let cells, let isHeader) = row.kind else { return ([], false) }
        return (cells, isHeader)
      }
      let columns = cells.map { $0.cells.count }.max() ?? 0
      let lengths = (0..<columns).map { column in
        cells.map { row in
          row.cells.indices.contains(column)
            ? row.cells[column].reduce(0) { $0 + $1.text.count } : 0
        }.max() ?? 0
      }
      // As wide as its words when they fit on a line, else shared by how much each column says.
      let fits = lengths.reduce(0, +) < 80
      // A narrow column keeps the width of its words, as on the Mac: shared, it would cut one.
      let narrow = lengths.filter { $0 <= 16 }
      // The sides of a cell count for four letters: the long columns keep most of the room.
      let keepsNarrow =
        narrow.count < lengths.count && narrow.reduce(0) { $0 + $1 + 4 } <= 52
      for length in lengths {
        grid.columnDefinitions.append(
          fits || (keepsNarrow && length <= 16)
            ? Self.column(1, .auto) : Self.column(Double(min(max(length, 8), 48)), .star))
      }
      for (index, row) in cells.enumerated() {
        let definition = WinUI.RowDefinition()
        definition.height = WinUI.GridLength(value: 1, gridUnitType: .auto)
        grid.rowDefinitions.append(definition)
        for (column, spans) in row.cells.enumerated() {
          let cell = WinUI.Border()
          cell.padding = WinUI.Thickness(left: 12, top: 7, right: 16, bottom: 7)
          cell.borderBrush = brush(theme.border)
          cell.borderThickness = WinUI.Thickness(
            left: 0, top: index > 0 ? 1 : 0, right: 0, bottom: 0)
          if row.isHeader { cell.background = ground(theme.surface) }
          cell.child = text([ConversationParagraph(spans: spans)], in: message, scale: 0.95)
          WinUI.Grid.setRow(cell, Int32(index))
          WinUI.Grid.setColumn(cell, Int32(column))
          grid.children.append(cell)
        }
      }
      let box = card(nil, radius: theme.layout.innerRadius)
      if fits { box.horizontalAlignment = .left }
      box.child = grid
      message.start(rows.first?.passage, at: box, nil)
      return box
    }

    private func card(_ color: ThemeColor?, radius: Double) -> WinUI.Border {
      let border = WinUI.Border()
      border.background = color.flatMap(ground)
      border.borderBrush = brush(theme.border)
      border.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      border.cornerRadius = Self.corners(radius)
      return border
    }

    // MARK: - Messages

    private func message(
      _ author: ConversationParagraph, _ pieces: [ConversationPiece], in message: Drawn
    ) -> WinUI.FrameworkElement? {
      guard author.style.background == .bubble else {
        // Polyvibe's or the coordinator's: it says who wrote it.
        let box = card(theme.surface, radius: theme.layout.blockRadius)
        box.padding = WinUI.Thickness(left: 14, top: 10, right: 14, bottom: 12)
        let content = stack(pieces, in: message)
        let label = text([author], in: message)
        label.margin = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 6)
        content.children.insertAt(0, label)
        box.child = content
        return box
      }
      guard !pieces.isEmpty else { return nil }
      let radius = theme.layout.bubbleRadius
      let bubble = WinUI.Border()
      bubble.background = ground(theme.bubble)
      if let color = theme.bubbleBorder ?? (isPlain ? theme.border : nil) {
        bubble.borderBrush = brush(color)
        bubble.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      }
      bubble.cornerRadius = WinUI.CornerRadius(
        topLeft: radius, topRight: radius, bottomRight: min(4, radius), bottomLeft: radius)
      bubble.padding = WinUI.Thickness(left: 14, top: 9, right: 14, bottom: 10)
      bubble.margin = WinUI.Thickness(left: 80, top: 0, right: 0, bottom: 0)
      bubble.horizontalAlignment = .right
      bubble.child = stack(pieces, in: message)
      // On the right without a word for the eye: said to a screen reader.
      let said = Self.said(in: pieces)
      if let first = message.texts.first, !said.isEmpty {
        WinUI.AutomationProperties.setName(
          first, String(localized: "You said: \(said)", bundle: .target("VibeConversationUI")))
        WinUI.AutomationProperties.setHeadingLevel(first, .level2)
      }
      return bubble
    }

    /// Its first words, after those it quotes, between marks: they are another's.
    private static func said(in pieces: [ConversationPiece]) -> String {
      var said: [String] = []
      for piece in pieces {
        guard let words = piece.firstWords else { continue }
        guard case .quote = piece.content else {
          said.append(words)
          break
        }
        said.append("“\(words)”")
      }
      return said.joined(separator: " ")
    }

    /// The images of the messages (#913); none in the settings' preview.
    var pictures: ConversationPictures? {
      didSet { pictures?.changed = { [weak self] in self?.pictureChanged($0) } }
    }

    /// For the interface's proof: the images drawn.
    var drawnPictures: Int {
      drawn.values.reduce(0) { $0 + $1.pictures.count(where: { $0.room.content != nil }) }
    }

    /// A file a message came with: an image over its name, the others by their name.
    private func attachment(_ line: ConversationParagraph, in message: Drawn)
      -> WinUI.FrameworkElement
    {
      let name = fileName(line)
      guard let attachment = line.attachment, let pictures,
        pictures.state(of: attachment) != .missing
      else { return name }
      let room = subtleButton(name: line.text.drop { !$0.isLetter && !$0.isNumber }.description)
      room.padding = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      room.horizontalAlignment = line.style.isTrailing ? .right : .left
      room.background = brush(theme.surface)
      room.cornerRadius = WinUI.CornerRadius(
        topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
      room.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.perform(.view(attachment)) }
      }
      message.pictures.append((attachment, room))
      fill(room, with: attachment)
      let stack = WinUI.StackPanel()
      stack.spacing = 6
      stack.children.append(room)
      stack.children.append(name)
      return stack
    }

    private func fill(_ room: WinUI.Button, with attachment: MessageAttachment) {
      guard let state = pictures?.state(of: attachment) else { return }
      if state == .missing {
        room.visibility = .collapsed
        return
      }
      let size = ConversationPictures.shownSize(of: state)
      (room.width, room.height) = (size.width, size.height)
      guard case .shown(let picture) = state, let file = picture.file else { return }
      let image = WinUI.Image()
      // Written by the application itself, whatever the image was.
      image.source = WinUI.BitmapImage(WindowsFoundation.Uri(file.absoluteString))
      image.stretch = .uniform
      room.content = image
    }

    /// Makes a change to the height of these images, and keeps what is read where it is.
    var keepingPlace: ([WinUI.FrameworkElement], () -> Void) -> Void = { $1() }

    private func pictureChanged(_ key: String) {
      let changed = drawn.values.flatMap(\.pictures).filter {
        ConversationPictures.key(of: $0.attachment) == key
      }
      guard !changed.isEmpty else { return }
      keepingPlace(changed.map(\.room)) {
        for (attachment, room) in changed { fill(room, with: attachment) }
      }
    }

    private func fileName(_ line: ConversationParagraph) -> WinUI.FrameworkElement {
      let name = line.text.drop { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "_" }
      let button = subtleButton(name: String(name))
      button.content = label(.attach, String(name), theme.text)
      button.background = ground(theme.surface)
      button.borderBrush = brush(theme.border)
      button.borderThickness = WinUI.Thickness(left: 1, top: 1, right: 1, bottom: 1)
      button.horizontalAlignment = line.style.isTrailing ? .right : .left
      if let action = line.spans.first?.action {
        button.click.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.perform(action) }
        }
      } else {
        button.isEnabled = false
      }
      return button
    }

    /// The day a message opens, between two lines.
    private func day(_ line: ConversationParagraph) -> WinUI.FrameworkElement {
      let grid = WinUI.Grid()
      grid.columnSpacing = 10
      for (column, unit) in [WinUI.GridUnitType.star, .auto, .star].enumerated() {
        grid.columnDefinitions.append(Self.column(1, unit))
        guard column != 1 else { continue }
        let side = WinUI.Border()
        side.height = 1
        side.verticalAlignment = .center
        side.background = brush(isPlain ? theme.border : theme.secondaryText.faded(0.2))
        WinUI.Grid.setColumn(side, Int32(column))
        grid.children.append(side)
      }
      let words = small(line.text)
      words.fontWeight = UWP.FontWeight(weight: 500)
      WinUI.AutomationProperties.setHeadingLevel(words, .level1)
      WinUI.Grid.setColumn(words, 1)
      grid.children.append(words)
      return grid
    }

    private func small(_ words: String) -> WinUI.TextBlock {
      let text = WinUI.TextBlock()
      text.text = words
      text.fontSize = 11
      text.foreground = brush(theme.secondaryText)
      text.verticalAlignment = .center
      return text
    }

    /// What is under a message: read an answer aloud, or stop; the time it was sent.
    private func control(_ line: ConversationParagraph) -> WinUI.FrameworkElement? {
      let row = WinUI.StackPanel()
      row.orientation = .horizontal
      row.spacing = 6
      if line.style.isTrailing { row.horizontalAlignment = .right }
      var isEmpty = true
      for span in line.spans {
        if let action = span.action {
          isEmpty = false
          row.children.append(control(span.text, action))
        } else if let date = span.tooltip {
          isEmpty = false
          let time = small(span.text)
          WinUI.ToolTipService.setToolTip(time, date)
          row.children.append(time)
        }
      }
      return isEmpty ? nil : row
    }

    private func control(_ text: String, _ action: ConversationTextAction) -> WinUI.Button {
      let words = text.drop { !$0.isLetter }
      let button = subtleButton(name: String(words))
      let symbol: Symbol =
        if case .aside = action { .aside } else { text.hasPrefix("■") ? .stop : .sound }
      button.content = label(symbol, String(words), theme.secondaryText)
      button.margin = WinUI.Thickness(left: -8, top: 0, right: 0, bottom: 0)
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.perform(action) }
      }
      return button
    }

    private func label(_ symbol: Symbol, _ words: String, _ color: ThemeColor) -> WinUI.StackPanel {
      let row = WinUI.StackPanel()
      row.orientation = .horizontal
      row.spacing = 6
      let glyph = NativeLook.glyph(symbol, size: 12)
      glyph.foreground = brush(theme.secondaryText)
      let text = WinUI.TextBlock()
      text.text = words
      text.fontSize = 12
      text.foreground = brush(color)
      row.children.append(glyph)
      row.children.append(text)
      return row
    }

    // MARK: - Titles

    private func section(
      _ line: ConversationParagraph, _ title: ConversationTitle, _ pieces: [ConversationPiece],
      in block: Drawn
    ) -> WinUI.FrameworkElement {
      let isCard = line.style.background != nil
      let header = self.header(line, title, isCard: isCard, in: block)
      let body = pieces.isEmpty ? nil : stack(pieces, in: block, isInside: true)
      let content = WinUI.StackPanel()
      content.children.append(header)
      guard isCard else {
        if let body {
          body.margin = WinUI.Thickness(left: 20, top: 6, right: 0, bottom: 0)
          content.children.append(body)
        }
        return content
      }
      let box = card(line.style.background.map(theme.color), radius: theme.layout.blockRadius)
      switch title.state {
      case .failed: box.borderBrush = brush(theme.failure)
      case .awaitingPermission: box.borderBrush = brush(theme.warning)
      default: break
      }
      if let body {
        content.children.append(rule())
        body.margin = WinUI.Thickness(left: 12, top: 12, right: 12, bottom: 12)
        content.children.append(body)
      }
      box.child = content
      return box
    }

    private func header(
      _ line: ConversationParagraph, _ title: ConversationTitle, isCard: Bool, in block: Drawn
    ) -> WinUI.FrameworkElement {
      let grid = WinUI.Grid()
      grid.columnSpacing = 8
      func add(_ element: WinUI.FrameworkElement, _ width: Double, _ unit: WinUI.GridUnitType) {
        WinUI.Grid.setColumn(element, Int32(grid.columnDefinitions.count))
        grid.columnDefinitions.append(Self.column(width, unit))
        grid.children.append(element)
      }
      if let isExpanded = title.isExpanded {
        let chevron = NativeLook.glyph(isExpanded ? .open : .closed, size: 10)
        chevron.foreground = brush(theme.secondaryText)
        add(chevron, 12, .pixel)
      }
      if let name = title.symbolName {
        let icon = NativeLook.glyph(Symbol(tool: name), size: 14)
        icon.foreground = brush(theme.secondaryText)
        add(icon, 18, .pixel)
      }
      let words = line.words(of: title)
      let text = textBlock(scale: 0.93)
      text.isTextSelectionEnabled = false
      text.textWrapping = .noWrap
      text.textTrimming = .characterEllipsis
      text.verticalAlignment = .center
      // Its actions are the title's own: the whole title is the button.
      var writer = Writer(elements: self, block: text, scale: 0.93)
      writer.write(
        words.map { span in
          var span = span
          span.action = nil
          return span
        })
      add(text, 1, .star)
      if let state = title.state { add(self.state(state), 18, .pixel) }

      let padding =
        isCard
        ? WinUI.Thickness(left: 12, top: 8, right: 12, bottom: 8)
        : WinUI.Thickness(left: 6, top: 3, right: 6, bottom: 3)
      guard let isExpanded = title.isExpanded,
        case .fold(let fold)? = line.spans.lazy.compactMap(\.action).first
      else {
        grid.padding = padding
        return grid
      }
      var name = words.map { $0.text.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.joined(separator: " ")
      if title.state == .succeeded { name += ", " + ConversationTextBuilder.label(for: .succeeded) }
      WinUI.AutomationProperties.setAccessibilityView(text, .raw)
      let button = subtleButton(name: SpokenState.expanded(name, isExpanded))
      button.content = grid
      button.padding = padding
      button.horizontalAlignment = isCard ? .stretch : .left
      button.horizontalContentAlignment = .stretch
      if isCard {
        button.cornerRadius = Self.corners(max(theme.layout.blockRadius - 1, 0))
      } else {
        button.margin = WinUI.Thickness(left: -6, top: 0, right: 0, bottom: 0)
      }
      block.folds[fold.target] = button
      button.click.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.clicked = (fold.target, self.title(of: fold.target)?.focusState ?? .programmatic)
          self.perform(.fold(fold))
        }
      }
      return button
    }

    private func state(_ state: ToolCallState) -> WinUI.FrameworkElement {
      let look: (symbol: Symbol, color: ThemeColor)
      switch state {
      case .running:
        let ring = WinUI.ProgressRing()
        ring.width = 14
        ring.height = 14
        ring.minWidth = 14
        ring.minHeight = 14
        ring.isActive = true
        WinUI.AutomationProperties.setAccessibilityView(ring, .raw)
        return ring
      case .awaitingPermission: look = (.privacy, theme.warning)
      case .succeeded: look = (.done, theme.success)
      case .failed: look = (.failed, theme.failure)
      case .refused: look = (.refused, theme.warning)
      case .interrupted: look = (.stop, theme.secondaryText)
      }
      let glyph = NativeLook.glyph(look.symbol, size: 14)
      glyph.foreground = brush(look.color)
      return glyph
    }

    // MARK: - Menus and parts

    /// Copies the text selected, or the whole message.
    private func addMenu(to message: Drawn, of block: ConversationTextBlock) {
      let flyout = WinUI.MenuFlyout()
      let copy = WinUI.MenuFlyoutItem()
      copy.text = String(localized: "Copy", bundle: .target("VibeConversationUI"))
      let whole = WinUI.MenuFlyoutItem()
      whole.text = String(localized: "Copy Message", bundle: .target("VibeConversationUI"))
      let text = block.paragraphs.filter { line in
        switch line.kind {
        case .author, .attachment, .control, .day: return false
        default: return true
        }
      }
      .map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      func selected(_ message: Drawn?) -> String {
        message?.texts.lazy.map { $0.selectedText }.first { !$0.isEmpty } ?? ""
      }
      copy.click.addHandler { [weak message] _, _ in
        MainActor.assumeIsolated {
          let words = selected(message)
          if !words.isEmpty { SystemActions.hooks.copy(words) }
        }
      }
      whole.click.addHandler { _, _ in
        MainActor.assumeIsolated { SystemActions.hooks.copy(text) }
      }
      flyout.items.append(copy)
      flyout.items.append(whole)
      if block.offersAside {
        let aside = WinUI.MenuFlyoutItem()
        aside.text = String(localized: "Ask in an Aside", bundle: .target("VibeConversationUI"))
        let id = block.id
        aside.click.addHandler { [weak self, weak message] _, _ in
          MainActor.assumeIsolated {
            // The passage selected in the message, else the whole of it.
            let words = selected(message)
            self?.perform(.aside(id, excerpt: words.isEmpty ? nil : words))
          }
        }
        flyout.items.append(aside)
      }
      if let mark = block.mark {
        let bookmark = WinUI.MenuFlyoutItem()
        bookmark.text = mark == .set ? MomentLook.removeBookmark : MomentLook.addBookmark
        let id = block.id
        // On the passage the menu opens on: the pointer's, else the one selected.
        var passage = 0
        flyout.opening.addHandler { [weak self, bookmark] _, _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            let place = [self.pointed, self.selectedPassage()].lazy.compactMap { $0 }
              .first { $0.blockID == id }
            let marked = block.bookmark(beside: place?.passage ?? 0)
            passage = marked ?? place?.passage ?? 0
            bookmark.text = marked == nil ? MomentLook.addBookmark : MomentLook.removeBookmark
          }
        }
        bookmark.click.addHandler { [weak self] _, _ in
          MainActor.assumeIsolated { self?.perform(.toggleBookmark(id, passage: passage)) }
        }
        flyout.items.append(WinUI.MenuFlyoutSeparator())
        flyout.items.append(bookmark)
      }
      flyout.opening.addHandler { [weak message, copy] _, _ in
        MainActor.assumeIsolated { copy.isEnabled = !selected(message).isEmpty }
      }
      message.flyout = flyout
    }

    private func subtleButton(name: String) -> WinUI.Button {
      let button = WinUI.Button()
      NativeLook.makeSubtle(button)
      button.borderThickness = WinUI.Thickness(left: 0, top: 0, right: 0, bottom: 0)
      button.padding = WinUI.Thickness(left: 8, top: 4, right: 8, bottom: 4)
      button.minHeight = 0
      button.minWidth = 0
      WinUI.AutomationProperties.setName(button, name)
      return button
    }

    /// A contrast theme has lines around things, not grounds behind them.
    private var isPlain: Bool { DesktopDisplay.shared.increasedContrast }

    private func ground(_ color: ThemeColor) -> WinUI.SolidColorBrush? {
      isPlain ? nil : brush(color)
    }

    func brush(_ color: ThemeColor) -> WinUI.SolidColorBrush {
      let key = color.hex + String(color.opacity)
      if let brush = brushes[key] { return brush }
      func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
      let brush = WinUI.SolidColorBrush(
        UWP.Color(
          a: byte(color.opacity), r: byte(color.red), g: byte(color.green), b: byte(color.blue)))
      brushes[key] = brush
      return brush
    }

    private static func column(_ value: Double, _ unit: WinUI.GridUnitType)
      -> WinUI.ColumnDefinition
    {
      let column = WinUI.ColumnDefinition()
      column.width = WinUI.GridLength(value: value, gridUnitType: unit)
      return column
    }

    private static func corners(_ radius: Double) -> WinUI.CornerRadius {
      WinUI.CornerRadius(
        topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }
  }

  extension ConversationPiece {
    fileprivate var isItem: Bool { if case .item = content { true } else { false } }
    fileprivate var isSection: Bool { if case .section = content { true } else { false } }
  }
#endif
