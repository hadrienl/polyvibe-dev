#if os(Windows)
  import CWinRT
  import Foundation
  import SwiftTerm
  import UWP
  import VibeApplication
  import VibeTerminalScreen
  import WinAppSDK
  import WinSDK
  @_spi(WinRTInternal) import WinUI
  import WindowsFoundation

  /// The terminal's view on Windows (#503): SwiftTerm's screen, through `TerminalScreen`, drawn as
  /// XAML elements — a row of text blocks and rectangles per line, which XAML renders with
  /// DirectWrite in its compositor — with the keyboard, the mouse, the selection, the clipboard and
  /// the links of the Mac's view.
  ///
  /// A row is rebuilt only when its runs change; plain ASCII side by side is one text block,
  /// spaced to the cell's pitch; any other glyph is a block of its own, centred in its cells; box
  /// characters are rectangles, as `TerminalBoxDrawing` has them.
  @MainActor
  final class WindowsTerminalView {
    /// What the panel holds: focusable, so that it receives the keyboard.
    let root = TerminalRootControl()
    /// The text Narrator reads, and what a program writes announced (#744).
    let accessibility: WindowsTerminalAccessibility
    /// The terminal's rows and cursor; the accessibility probe borrows it (#744).
    let canvas = WinUI.Canvas()
    private let cursorLayer = WinUI.Canvas()
    private var rowViews: [RowView] = []

    private let model: TerminalPanelModel
    private var screen: TerminalScreen { model.screen }
    private let linkClicks = TerminalLinkClicks()
    /// The cursor's blinking, at Windows' caret rhythm: the cursor's layer shown or hidden alone.
    let blink = TerminalCursorBlink()
    /// Changes of the cursor's phase: shown or hidden, a restart's showing included.
    private(set) var blinkPhases = 0
    private let font = WinUI.FontFamily("Cascadia Mono, Consolas")
    private let fontSize = 14.0

    /// The cell's size in device-independent pixels, a whole number of the screen's.
    private var cellWidth = 8.0
    private var cellHeight = 17.0
    /// What XAML adds between the letters of an ASCII text block, in thousandths of an em, for its
    /// pitch to be the cell's.
    private var asciiSpacing: Int32 = 0
    private var measuredFor = 0.0
    private(set) var currentScale = 1.0

    /// Called after each frame, with how long it took.
    var onDraw: ((Double) -> Void)?

    /// What the proof counts of the view's work (#763).
    struct Counters {
      /// Rows whose elements were changed to show other runs.
      var rowsBuilt = 0
      /// Rows shown again elsewhere: the screen scrolled.
      var rowsMoved = 0
      /// Text blocks and rectangles made.
      var elementsMade = 0
      /// `SizeChanged` events of the view.
      var sizeEvents = 0
      /// Changes of the grid's columns or rows, each a reflow of the screen and its history.
      var gridChanges = 0
      /// Time spent fitting the grid to the view's size, reflow included.
      var regridSeconds = 0.0
    }
    private(set) var counters = Counters()

    init(model: TerminalPanelModel) {
      self.model = model
      accessibility = WindowsTerminalAccessibility(screen: model.screen)
      root.isTabStop = true
      root.useSystemFocusVisuals = false
      root.horizontalContentAlignment = .stretch
      root.verticalContentAlignment = .stretch
      root.content = canvas
      canvas.children.append(cursorLayer)
      Canvas.setZIndex(cursorLayer, 1)
      AutomationProperties.setName(root, "Terminal")
      AutomationProperties.setAutomationId(root, "PolyvibeTerminal")
      root.makePeer = { [weak self] standard in
        // XAML makes peers on its thread; elsewhere, XAML's own.
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { self?.accessibility.makePeer(standard: standard) }
      }
      model.requestDraw = { [weak self] in self?.setNeedsDisplay() }
      linkClicks.interval = { .milliseconds(Int(GetDoubleClickTime())) }
      // The window's queue runs the wait; the main actor's tasks are not run by WinUI's loop.
      linkClicks.schedule = { delay, work in NativeHooks.afterDelay(seconds: delay.seconds, work) }
      // Read at each start: the user can change it in Settings while the window is open.
      blink.rhythm = { .windows(caretBlinkTime: GetCaretBlinkTime()) }
      blink.schedule = { delay, work in NativeHooks.afterDelay(seconds: delay.seconds, work) }
      blink.onChange = { [weak self] shown in
        guard let self else { return }
        self.cursorLayer.opacity = shown ? 1 : 0
        self.blinkPhases += 1
      }
      connectEvents()
    }

    /// Takes the keyboard; again once the view is in the window, if it was not yet.
    func focus() {
      wantsFocus = true
      _ = try? root.focus(.programmatic)
    }

    private var wantsFocus = false

    /// Light or dark as the system is: SwiftCrossUI follows Windows' theme for applications.
    func follow(dark: Bool) {
      guard dark != isDark else { return }
      isDark = dark
      screen.setTheme(dark ? .dark : .light)
      setNeedsDisplay()
    }

    private var isDark: Bool?

    // MARK: - Cells

    /// The cell's size from the font: the width of a digit and the height of a line, each rounded
    /// to whole pixels of the screen, so that rows and columns meet without seams at 125 % or
    /// 150 % as at 100 %.
    private func measureCells() {
      let scale = root.xamlRoot?.rasterizationScale ?? 1
      guard scale != measuredFor else { return }
      let isChange = measuredFor != 0
      measuredFor = scale
      currentScale = scale
      let probe = WinUI.TextBlock()
      probe.fontFamily = font
      probe.fontSize = fontSize
      // Unrounded, and long: a width rounded to whole pixels would put the glyphs a few pixels off
      // the grid by the end of a line.
      probe.useLayoutRounding = false
      probe.text = String(repeating: "0", count: 200)
      _ = try? probe.measure(WindowsFoundation.Size(width: .infinity, height: .infinity))
      let digit = Double(probe.desiredSize.width) / 200
      let line = Double(probe.desiredSize.height)
      cellWidth = max(1, (digit * scale).rounded(.up) / scale)
      cellHeight = max(1, (line * scale).rounded(.up) / scale)
      asciiSpacing = Int32(((cellWidth - digit) / fontSize * 1000).rounded())
      // Every element was laid out for the old cell.
      for row in rowViews { row.reset() }
      shownCursor = nil
      if isChange { regrid() }
    }

    /// The grid the view's size holds at the cell's size.
    var fittedGrid: (columns: Int, rows: Int)? {
      let width = root.actualWidth
      let height = root.actualHeight
      guard width > 0, height > 0 else { return nil }
      return (max(2, Int(width / cellWidth)), max(1, Int(height / cellHeight)))
    }

    private var lastRegrid: ContinuousClock.Instant?
    private var lastRegridCost = 0.0
    private var regridScheduled = false

    /// The view's size changed: the clip follows at once; the grid at once too if it last changed
    /// long enough ago, or else once that time has passed, with the size the view has then. A
    /// window's edge dragged sends a size at each move of the mouse, and each change of the grid
    /// reflows the screen and its history and has the shell draw again (#763).
    private func sizeChanged() {
      counters.sizeEvents += 1
      clipToSize()
      guard !regridScheduled else { return }
      let since = lastRegrid.map { (ContinuousClock.now - $0).seconds } ?? .infinity
      // At most every 100 ms, and never more than a quarter of the time when a change costs more.
      let wait = max(0.1, 4 * lastRegridCost) - since
      guard wait > 0 else {
        regrid()
        return
      }
      regridScheduled = true
      NativeHooks.afterDelay(seconds: wait) { [weak self] in
        guard let self else { return }
        self.regridScheduled = false
        self.regrid()
      }
    }

    private func clipToSize() {
      let width = root.actualWidth
      let height = root.actualHeight
      guard width > 0, height > 0 else { return }
      let clip = WinUI.RectangleGeometry()
      clip.rect = WindowsFoundation.Rect(x: 0, y: 0, width: Float(width), height: Float(height))
      canvas.clip = clip
    }

    private func regrid() {
      let width = root.actualWidth
      let height = root.actualHeight
      guard width > 0, height > 0 else { return }
      let began = ContinuousClock.now
      lastRegrid = began
      defer {
        lastRegridCost = (ContinuousClock.now - began).seconds
        counters.regridSeconds += lastRegridCost
      }
      measureCells()
      let columns = max(2, Int(width / cellWidth))
      let rows = max(1, Int(height / cellHeight))
      if columns != screen.terminal.cols || rows != screen.terminal.rows {
        counters.gridChanges += 1
      }
      model.resize(columns: columns, rows: rows)
      clipToSize()
      setNeedsDisplay()
    }

    /// The cell under a point. A drag passes `clampsRows: false`: a row above or below the view
    /// scrolls the history, as on the Mac.
    private func cell(atX x: Double, y: Double, clampsRows: Bool = true) -> Position {
      let column = min(max(0, Int(x / cellWidth)), max(0, screen.terminal.cols - 1))
      let row = Int((y / cellHeight).rounded(.down))
      return Position(
        col: column, row: clampsRows ? min(max(0, row), max(0, screen.terminal.rows - 1)) : row)
    }

    // MARK: - Drawing

    private var drawScheduled = false
    private var scheduledAt: ContinuousClock.Instant?
    /// The frame asked for last: one asked for again, the first request no longer draws.
    private var drawRequest = 0
    private var lastDraw: ContinuousClock.Instant?
    /// The output the screen had read at the last frame: its pace since tells a flood.
    private var fedAtLastDraw = 0

    /// A frame at most every 16 ms, or every 50 ms while output floods — read faster than
    /// 256 KiB a second, or waiting to be read: each frame is laid out again by XAML on this
    /// thread, and fewer frames leave it to the output (#763).
    func setNeedsDisplay() {
      accessibility.screenChanged()
      // A frame asked for and not drawn within a second was lost on the way: ask again.
      if drawScheduled, let scheduledAt, (ContinuousClock.now - scheduledAt).seconds < 1 { return }
      drawScheduled = true
      scheduledAt = .now
      drawRequest &+= 1
      let request = drawRequest
      let since = lastDraw.map { (ContinuousClock.now - $0).seconds } ?? 1
      let wait = max(0, (isFlooding(since: since) ? 0.05 : 0.016) - since)
      if wait > 0 {
        NativeHooks.afterDelay(seconds: wait) { [weak self] in self?.draw(request) }
      } else {
        NativeHooks.afterIdle { [weak self] in self?.draw(request) }
      }
    }

    private func isFlooding(since seconds: Double) -> Bool {
      let fed = Double(model.fedBytes - fedAtLastDraw)
      return model.isBehind || fed > 256 * 1024 * max(seconds, 0.016)
    }

    private func draw(_ request: Int) {
      guard request == drawRequest else { return }
      drawScheduled = false
      let began = ContinuousClock.now
      lastDraw = began
      fedAtLastDraw = model.fedBytes
      measureCells()
      let frame = screen.frame()
      if frame.background != shownBackground {
        shownBackground = frame.background
        canvas.background = brush(frame.background)
      }
      place(frame.rows)
      drawCursor(frame)
      onDraw?((ContinuousClock.now - began).seconds)
    }

    private var shownBackground: TerminalRGB?

    /// A row of the screen on the canvas, with its elements, kept from one frame to the next: a
    /// row that scrolled is moved, and a row that changed has its elements changed, not made
    /// again (#763).
    private final class RowView {
      let canvas = WinUI.Canvas()
      /// Backgrounds, under the text.
      let backgrounds = WinUI.Canvas()
      /// Text, box characters and lines.
      let foreground = WinUI.Canvas()
      /// The runs it shows, `nil` once its elements no longer show them.
      var runs: [TerminalRun]?
      var plan = RowPlan()
      var backgroundBars: [WinUI.Rectangle] = []
      var lineBars: [WinUI.Rectangle] = []
      var texts: [(block: WinUI.TextBlock, spans: [WinUI.Run])] = []
      var top: Double?
      var isHidden = false

      init() {
        canvas.isHitTestVisible = false
        canvas.children.append(backgrounds)
        canvas.children.append(foreground)
      }

      /// Forgets its elements: the next frame makes them again.
      func reset() {
        backgrounds.children.clear()
        foreground.children.clear()
        backgroundBars = []
        lineBars = []
        texts = []
        runs = nil
        plan = RowPlan()
        top = nil
      }
    }

    /// What a row shows, in the view's units: the elements its canvas is changed to.
    struct RowPlan: Equatable {
      var backgrounds: [Bar] = []
      var texts: [TextPiece] = []
      var lines: [Bar] = []
    }

    /// A rectangle: a background, a box character's part, a line.
    struct Bar: Equatable {
      var left: Double
      var top: Double
      var width: Double
      var height: Double
      var color: TerminalRGB
    }

    /// A text block: plain ASCII side by side, spaced to the cell's pitch, its styles as runs of
    /// text; or another glyph, centred in its cells.
    struct TextPiece: Equatable {
      var column: Int
      /// The cells a glyph is centred in; `nil` for plain ASCII.
      var centredIn: Int?
      var spans: [Span]
    }

    struct Span: Equatable {
      var text: String
      var color: TerminalRGB
      var bold: Bool
      var italic: Bool
    }

    /// Each row of the frame on a row of the canvas: one that showed it already, where it was or
    /// elsewhere — the screen scrolled —, or else one whose elements are changed to it.
    private func place(_ rows: [[TerminalRun]]) {
      while rowViews.count < rows.count {
        let view = RowView()
        canvas.children.append(view.canvas)
        rowViews.append(view)
      }
      var placed = [RowView?](repeating: nil, count: rows.count)
      var free: [RowView] = []
      for (index, view) in rowViews.enumerated() {
        if index < rows.count, !view.isHidden, view.runs == rows[index] {
          placed[index] = view
        } else {
          free.append(view)
        }
      }
      // Rows that moved: the screen scrolled, or a program redrew it elsewhere.
      var showing: [[TerminalRun]: [Int]] = [:]
      for (index, view) in free.enumerated() {
        if let runs = view.runs { showing[runs, default: []].append(index) }
      }
      var taken = Set<Int>()
      for index in rows.indices where placed[index] == nil {
        guard var candidates = showing[rows[index]], let found = candidates.popLast() else {
          continue
        }
        showing[rows[index]] = candidates
        placed[index] = free[found]
        taken.insert(found)
        counters.rowsMoved += 1
      }
      var others = free.indices.filter { !taken.contains($0) }.map { free[$0] }
      for index in rows.indices where placed[index] == nil {
        // There are enough: as many rows of the canvas as of the screen, at least.
        let view = others.removeLast()
        show(rows[index], on: view)
        placed[index] = view
      }
      var ordered: [RowView] = []
      for (index, view) in placed.enumerated() {
        guard let view else { continue }
        if view.isHidden {
          view.isHidden = false
          view.canvas.visibility = .visible
        }
        let top = Double(index) * cellHeight
        if view.top != top {
          view.top = top
          Canvas.setTop(view.canvas, top)
        }
        ordered.append(view)
      }
      // Rows past the screen's, after the cell grew or the view shrank: hidden, kept for later.
      for view in others where !view.isHidden {
        view.isHidden = true
        view.canvas.visibility = .collapsed
      }
      rowViews = ordered + others
    }

    /// Changes a row's elements to show `runs`: those it has are changed in place, made only if
    /// it has too few, and hidden if it has too many.
    private func show(_ runs: [TerminalRun], on row: RowView) {
      row.runs = runs
      let plan = plan(for: runs)
      guard plan != row.plan else { return }
      counters.rowsBuilt += 1
      update(
        &row.backgroundBars, shown: row.plan.backgrounds, to: plan.backgrounds, in: row.backgrounds)
      update(&row.lineBars, shown: row.plan.lines, to: plan.lines, in: row.foreground)
      for (index, piece) in plan.texts.enumerated() {
        let old = index < row.plan.texts.count ? row.plan.texts[index] : nil
        if index < row.texts.count {
          update(&row.texts[index], to: piece, from: old)
        } else {
          var text = (block: makeTextBlock(), spans: [WinUI.Run]())
          update(&text, to: piece, from: nil)
          row.foreground.children.append(text.block)
          row.texts.append(text)
        }
      }
      for index in plan.texts.count..<max(plan.texts.count, row.plan.texts.count)
      where index < row.texts.count {
        row.texts[index].block.visibility = .collapsed
      }
      row.plan = plan
    }

    private func update(
      _ rectangles: inout [WinUI.Rectangle], shown: [Bar], to bars: [Bar], in layer: WinUI.Canvas
    ) {
      for (index, bar) in bars.enumerated() {
        let old = index < shown.count ? shown[index] : nil
        if index < rectangles.count {
          update(rectangles[index], to: bar, from: old)
        } else {
          let shape = makeRectangle()
          update(shape, to: bar, from: nil)
          layer.children.append(shape)
          rectangles.append(shape)
        }
      }
      for index in bars.count..<max(bars.count, shown.count) where index < rectangles.count {
        rectangles[index].visibility = .collapsed
      }
    }

    /// Sets what differs from `old`, everything when there is none: the element was hidden or new.
    private func update(_ shape: WinUI.Rectangle, to bar: Bar, from old: Bar?) {
      if old == nil { shape.visibility = .visible }
      if old?.left != bar.left { Canvas.setLeft(shape, bar.left) }
      if old?.top != bar.top { Canvas.setTop(shape, bar.top) }
      if old?.width != bar.width { shape.width = max(0, bar.width) }
      if old?.height != bar.height { shape.height = max(0, bar.height) }
      if old?.color != bar.color { shape.fill = brush(bar.color) }
    }

    private func update(
      _ text: inout (block: WinUI.TextBlock, spans: [WinUI.Run]), to piece: TextPiece,
      from old: TextPiece?
    ) {
      let block = text.block
      if old == nil { block.visibility = .visible }
      if old?.column != piece.column { Canvas.setLeft(block, Double(piece.column) * cellWidth) }
      if old == nil || old?.centredIn != piece.centredIn {
        if let cells = piece.centredIn {
          block.width = Double(cells) * cellWidth
          block.textAlignment = .center
          block.characterSpacing = 0
        } else {
          block.width = .nan
          block.textAlignment = .left
          block.characterSpacing = asciiSpacing
        }
      }
      if let old, old.spans.count == piece.spans.count, text.spans.count == piece.spans.count {
        for (index, span) in piece.spans.enumerated() where span != old.spans[index] {
          update(text.spans[index], to: span, from: old.spans[index])
        }
        return
      }
      block.inlines.clear()
      text.spans = piece.spans.map { span in
        let run = WinUI.Run()
        update(run, to: span, from: nil)
        block.inlines.append(run)
        return run
      }
    }

    private func update(_ run: WinUI.Run, to span: Span, from old: Span?) {
      if old?.text != span.text { run.text = span.text }
      if old?.color != span.color { run.foreground = brush(span.color) }
      if old?.bold != span.bold {
        run.fontWeight = UWP.FontWeight(weight: span.bold ? 700 : 400)
      }
      if old?.italic != span.italic { run.fontStyle = span.italic ? .italic : .normal }
    }

    /// What a row of runs shows: plain ASCII, across runs and blank cells, in one text block until
    /// another glyph.
    private func plan(for runs: [TerminalRun]) -> RowPlan {
      var plan = RowPlan()
      var stretch: TextPiece?
      var stretchEnd = 0
      func endStretch() {
        // Spaces alone show nothing.
        if let piece = stretch, piece.spans.contains(where: { $0.text.contains { $0 != " " } }) {
          plan.texts.append(piece)
        }
        stretch = nil
      }
      for run in runs {
        let left = Double(run.column) * cellWidth
        let width = Double(run.width) * cellWidth
        let style = run.style
        if let background = style.background {
          plan.backgrounds.append(
            Bar(left: left, top: 0, width: width, height: cellHeight, color: background))
        }
        let span = Span(text: "", color: style.foreground, bold: style.bold, italic: style.italic)
        for glyph in run.glyphs {
          if Self.isPlainASCII(glyph) {
            if var piece = stretch, glyph.column >= stretchEnd {
              // Blank cells between, which have no glyph: spaces, the block goes on.
              piece.spans[piece.spans.count - 1].text += String(
                repeating: " ", count: glyph.column - stretchEnd)
              if var last = piece.spans.last, last.color == span.color, last.bold == span.bold,
                last.italic == span.italic
              {
                last.text += glyph.text
                piece.spans[piece.spans.count - 1] = last
              } else {
                var next = span
                next.text = glyph.text
                piece.spans.append(next)
              }
              stretch = piece
            } else {
              endStretch()
              var first = span
              first.text = glyph.text
              stretch = TextPiece(column: glyph.column, centredIn: nil, spans: [first])
            }
            stretchEnd = glyph.column + 1
            continue
          }
          endStretch()
          if boxBars(glyph, color: style.foreground, into: &plan.lines) { continue }
          guard glyph.text != " " else { continue }
          var only = span
          only.text = glyph.text
          plan.texts.append(TextPiece(column: glyph.column, centredIn: glyph.width, spans: [only]))
        }
        lineBars(of: run, left: left, width: width, into: &plan.lines)
      }
      endStretch()
      return plan
    }

    private func makeTextBlock() -> WinUI.TextBlock {
      counters.elementsMade += 1
      let block = WinUI.TextBlock()
      block.fontFamily = font
      block.fontSize = fontSize
      block.textWrapping = .noWrap
      block.lineHeight = cellHeight
      block.lineStackingStrategy = .blockLineHeight
      block.isHitTestVisible = false
      return block
    }

    private func makeRectangle() -> WinUI.Rectangle {
      counters.elementsMade += 1
      let shape = WinUI.Rectangle()
      shape.isHitTestVisible = false
      return shape
    }

    /// Lines and blocks as rectangles of the cell, so that they meet from one row to the next.
    private func boxBars(_ glyph: TerminalGlyph, color: TerminalRGB, into bars: inout [Bar]) -> Bool
    {
      guard let shape = TerminalBoxDrawing.shape(of: glyph) else { return false }
      let left = Double(glyph.column) * cellWidth
      func bar(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        bars.append(Bar(left: x, top: y, width: width, height: height, color: color))
      }
      switch shape {
      case .block(let top, let height):
        let y = (cellHeight * top * currentScale).rounded() / currentScale
        let bottom = (cellHeight * (top + height) * currentScale).rounded() / currentScale
        bar(left, y, cellWidth, bottom - y)
      case .lines(let toLeft, let toRight, let up, let down):
        let pixel = 1 / currentScale
        let middleX = left + ((cellWidth / 2) * currentScale).rounded(.down) / currentScale
        let middleY = ((cellHeight / 2) * currentScale).rounded(.down) / currentScale
        func thickness(_ weight: Int) -> Double { weight == 2 ? 2 * pixel : pixel }
        if toLeft > 0 {
          let t = thickness(toLeft)
          bar(left, middleY, middleX - left + t, t)
        }
        if toRight > 0 {
          let t = thickness(toRight)
          bar(middleX, middleY, left + cellWidth - middleX, t)
        }
        if up > 0 {
          let t = thickness(up)
          bar(middleX, 0, t, middleY + t)
        }
        if down > 0 {
          let t = thickness(down)
          bar(middleX, middleY, t, cellHeight - middleY)
        }
      }
      return true
    }

    private func lineBars(of run: TerminalRun, left: Double, width: Double, into bars: inout [Bar])
    {
      let style = run.style
      let pixel = 1 / currentScale
      func bar(_ x: Double, _ y: Double, _ width: Double, _ color: TerminalRGB) {
        bars.append(Bar(left: x, top: y, width: width, height: pixel, color: color))
      }
      if let underline = style.underline ?? (run.isLink ? .single : nil) {
        let color = style.underlineColor ?? style.foreground
        let y = cellHeight - 2 * pixel
        switch underline {
        case .single:
          bar(left, y, width, color)
        case .double:
          bar(left, y - 2 * pixel, width, color)
          bar(left, y, width, color)
        case .dotted, .dashed, .curly:
          // Dashes of the line: dots of one pixel, dashes of three, and a curl as two steps.
          let (on, off, step): (Double, Double, Double) =
            switch underline {
            case .dotted: (1, 2, 0)
            case .dashed: (3, 2, 0)
            default: (2, 0, 1.5)
            }
          var x = left
          var high = false
          while x < left + width {
            let length = min(on * pixel, left + width - x)
            bar(x, high ? y - step * pixel : y, length, color)
            x += (on + off) * pixel
            if step > 0 { high.toggle() }
          }
        }
      }
      if style.strikethrough {
        let y = ((cellHeight / 2) * currentScale).rounded() / currentScale
        bar(left, y, width, style.foreground)
      }
    }

    /// The cursor as last drawn, and the cell's size then: drawn again only when either changes.
    private var shownCursor: (cursor: TerminalCursor?, background: TerminalRGB, cell: Double)?

    private func drawCursor(_ frame: TerminalFrame) {
      blink.update(cursor: frame.cursor)
      if let shown = shownCursor, shown.cursor == frame.cursor,
        shown.background == frame.background, shown.cell == cellWidth * 1000 + cellHeight
      {
        return
      }
      shownCursor = (frame.cursor, frame.background, cellWidth * 1000 + cellHeight)
      cursorLayer.children.clear()
      guard let cursor = frame.cursor else { return }
      let left = Double(cursor.column) * cellWidth
      let top = Double(cursor.row) * cellHeight
      let width = Double(cursor.glyph?.width ?? 1) * cellWidth
      let pixel = 1 / currentScale
      if cursor.isHollow {
        cursorLayer.children.append(rectangle(left, top, width, pixel, cursor.color))
        cursorLayer.children.append(
          rectangle(left, top + cellHeight - pixel, width, pixel, cursor.color))
        cursorLayer.children.append(rectangle(left, top, pixel, cellHeight, cursor.color))
        cursorLayer.children.append(
          rectangle(left + width - pixel, top, pixel, cellHeight, cursor.color))
        return
      }
      switch cursor.shape {
      case .block:
        cursorLayer.children.append(rectangle(left, top, width, cellHeight, cursor.color))
        if let glyph = cursor.glyph, glyph.text != " " {
          let block = makeTextBlock()
          block.text = glyph.text
          block.foreground = brush(frame.background)
          block.width = width
          block.textAlignment = .center
          Canvas.setLeft(block, left)
          Canvas.setTop(block, top)
          cursorLayer.children.append(block)
        }
      case .underline:
        cursorLayer.children.append(
          rectangle(left, top + cellHeight - 2 * pixel, width, 2 * pixel, cursor.color))
      case .bar:
        cursorLayer.children.append(rectangle(left, top, 2 * pixel, cellHeight, cursor.color))
      }
    }

    private func rectangle(
      _ left: Double, _ top: Double, _ width: Double, _ height: Double, _ color: TerminalRGB
    ) -> WinUI.Rectangle {
      let shape = makeRectangle()
      update(
        shape, to: Bar(left: left, top: top, width: width, height: height, color: color), from: nil)
      return shape
    }

    private var brushes: [TerminalRGB: WinUI.SolidColorBrush] = [:]

    private func brush(_ color: TerminalRGB) -> WinUI.SolidColorBrush {
      if let brush = brushes[color] { return brush }
      // Pictures drawn in half blocks have thousands of colours: the cache starts over.
      if brushes.count >= 4096 { brushes.removeAll(keepingCapacity: true) }
      let brush = WinUI.SolidColorBrush(
        UWP.Color(a: 255, r: color.red, g: color.green, b: color.blue))
      brushes[color] = brush
      return brush
    }

    private static func isPlainASCII(_ glyph: TerminalGlyph) -> Bool {
      guard glyph.width == 1, glyph.text.utf8.count == 1, let byte = glyph.text.utf8.first else {
        return false
      }
      return byte >= 0x20 && byte < 0x7F
    }

    // MARK: - Events

    private var watchesXamlRoot = false

    /// Whether XAML's focus is in the view. XAML keeps it when the window goes to the background,
    /// and says nothing then: the view holds the keyboard only while its window is the active one
    /// too, as the Mac's holds it only in the key window (#744).
    private var hasXamlFocus = false
    private var isWatchingActivation = false

    /// The focus told to the screen — its cursor hollow and steady without it —, and, while XAML's
    /// is in the view, the window's activation looked at twice a second.
    private func followActivation() {
      let focused = hasXamlFocus && GetActiveWindow() != nil
      if focused != screen.isFocused {
        screen.setFocused(focused)
        setNeedsDisplay()
      }
      guard hasXamlFocus, !isWatchingActivation else { return }
      isWatchingActivation = true
      NativeHooks.afterDelay(seconds: 0.5) { [weak self] in
        guard let self else { return }
        self.isWatchingActivation = false
        self.followActivation()
      }
    }

    private func connectEvents() {
      root.sizeChanged.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.sizeChanged() }
      }
      root.loaded.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          // Another monitor, or its scale changed: the cell follows. Once, though the panel can
          // be shown again.
          if !self.watchesXamlRoot, let xamlRoot = self.root.xamlRoot {
            self.watchesXamlRoot = true
            xamlRoot.changed.addHandler { [weak self] _, _ in
              MainActor.assumeIsolated { self?.measureCells() }
            }
          }
          self.regrid()
          if self.wantsFocus { self.focus() }
        }
      }
      root.gotFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.hasXamlFocus = true
          self.followActivation()
        }
      }
      // XAML's keyboard navigation takes Tab and the arrows before any key event reaches the
      // view: the focus stays, and the key goes to the program, as in every terminal.
      root.losingFocus.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          // Ctrl+Tab leaves the terminal: the only key that does.
          guard let self, let args, args.focusState == .keyboard,
            let key = Self.navigationKey(args.direction),
            !Self.currentModifiers().contains(.control)
          else { return }
          args.cancel = true
          args.handled = true
          // Already given to the program by its key event, if it had one.
          if self.pressedKeys.contains(Self.virtualKey(of: key)) { return }
          var modifiers = Self.currentModifiers()
          if args.direction == .previous { modifiers.insert(.shift) }
          _ = self.screen.key(TerminalKeyEvent(key: key, modifiers: modifiers))
          self.setNeedsDisplay()
        }
      }
      root.lostFocus.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.hasXamlFocus = false
          self.followActivation()
          // A key held as the focus left is never released here.
          self.pressedKeys.removeAll()
          self.pendingKey = nil
          self.setNeedsDisplay()
        }
      }
      // Before XAML's focus navigation, which would take Tab and the arrows away from the shell.
      root.previewKeyDown.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          if self.keyDown(Int(args.key.rawValue), status: args.keyStatus) { args.handled = true }
        }
      }
      root.previewKeyUp.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.keyUp(Int(args.key.rawValue), status: args.keyStatus)
        }
      }
      root.characterReceived.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.received(Self.unit(of: args))
          args.handled = true
        }
      }
      root.pointerPressed.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.pointerPressed(args)
          args.handled = true
        }
      }
      root.pointerMoved.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.pointerMoved(args)
        }
      }
      root.pointerReleased.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.pointerReleased(args)
          args.handled = true
        }
      }
      // A drag cut short, by another window or a dialog: no release follows.
      root.pointerCaptureLost.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.pointerLost() }
      }
      root.pointerExited.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, !self.buttonDown else { return }
          self.screen.pointerMoved(to: nil)
          self.setNeedsDisplay()
        }
      }
      root.pointerWheelChanged.addHandler { [weak self] _, args in
        MainActor.assumeIsolated {
          guard let self, let args else { return }
          self.wheel(args)
          args.handled = true
        }
      }
    }

    // MARK: Keyboard

    private var pressedKeys: Set<Int> = []
    /// A key that types, between its `KeyDown` and the character Windows then sends for it.
    private var pendingKey:
      (key: TerminalKeyEvent.Key, modifiers: TerminalModifiers, isRepeat: Bool)?
    /// A key already told to the program, whose character Windows sends anyway.
    private var swallowsCharacter = false
    private var highSurrogate: UInt16?

    private func keyDown(_ virtualKey: Int, status: UWP.CorePhysicalKeyStatus) -> Bool {
      let modifiers = Self.currentModifiers()
      let isRepeat = !pressedKeys.insert(virtualKey).inserted || status.wasKeyDown
      blink.restart()
      accessibility.lastKey = .now
      accessibility.keysSinceUpdate += 1
      pendingKey = nil
      swallowsCharacter = false

      // Copy and paste as Windows Terminal has them besides Ctrl+C and Ctrl+V, which stay the
      // program's: with Shift, and Ctrl+Insert and Shift+Insert.
      if modifiers == [.control, .shift], virtualKey == 0x43 {  // C
        copySelection()
        pressedKeys.remove(virtualKey)
        return true
      }
      if modifiers == [.control, .shift], virtualKey == 0x56 {  // V
        pasteClipboard()
        pressedKeys.remove(virtualKey)
        return true
      }
      if virtualKey == Int(VK_INSERT), modifiers == .shift {
        pasteClipboard()
        pressedKeys.remove(virtualKey)
        return true
      }
      if virtualKey == Int(VK_INSERT), modifiers == .control {
        copySelection()
        pressedKeys.remove(virtualKey)
        return true
      }

      if Self.isLeftToWindows(virtualKey, modifiers: modifiers, status: status) {
        pressedKeys.remove(virtualKey)
        return false
      }
      if let key = Self.namedKey(virtualKey) {
        let used = screen.key(TerminalKeyEvent(key: key, modifiers: modifiers, isRepeat: isRepeat))
        setNeedsDisplay()
        return used
      }
      guard var base = Self.character(of: virtualKey, scanCode: status.scanCode, withState: false)
      else { return false }
      let typed = Self.character(of: virtualKey, scanCode: status.scanCode, withState: true)
      let typesText =
        typed.map { $0.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F } } ?? false
      let altAlone = modifiers.contains(.alt) && !modifiers.contains(.control)
      if (modifiers.contains(.control) || modifiers.contains(.alt)) && !typesText || altAlone {
        // Ctrl or Alt with a key that types nothing so, and Alt alone, whose character Windows
        // sends as a menu's, if at all: the keyboard protocol's, now. On a Cyrillic or Greek
        // layout, Ctrl's letter is the key's Latin one, as in Windows Terminal: Ctrl+C stops.
        if !base.isASCII, (0x41...0x5A).contains(virtualKey),
          let scalar = Unicode.Scalar(UInt32(virtualKey + 0x20))
        {
          base = Character(scalar)
        }
        swallowsCharacter = true
        var text: String?
        if altAlone, typesText, let typed { text = String(typed) }
        let used = screen.key(
          TerminalKeyEvent(
            key: .character(base), modifiers: modifiers, text: text,
            isRepeat: isRepeat))
        setNeedsDisplay()
        return used
      }
      // The character follows, composed with a dead key or AltGr as the layout has it.
      pendingKey = (.character(base), modifiers, isRepeat)
      return false
    }

    private func keyUp(_ virtualKey: Int, status: UWP.CorePhysicalKeyStatus) {
      // Only a key whose press the program was told of is released to it.
      guard pressedKeys.remove(virtualKey) != nil else { return }
      guard screen.terminal.keyboardEnhancementFlags.contains(.reportEvents) else { return }
      let key: TerminalKeyEvent.Key
      if let named = Self.namedKey(virtualKey) {
        key = named
      } else if let base = Self.character(
        of: virtualKey, scanCode: status.scanCode, withState: false)
      {
        key = .character(base)
      } else {
        return
      }
      _ = screen.key(
        TerminalKeyEvent(key: key, modifiers: Self.currentModifiers(), isRelease: true))
    }

    /// A UTF-16 unit Windows sends for what was typed: a key's, an input method's, or the emoji
    /// panel's, a surrogate pair in two.
    private func received(_ unit: UInt16) {
      if UTF16.isLeadSurrogate(unit) {
        highSurrogate = unit
        return
      }
      var units = [unit]
      if UTF16.isTrailSurrogate(unit) {
        guard let high = highSurrogate else { return }
        units = [high, unit]
      }
      highSurrogate = nil
      let text = String(decoding: units, as: UTF16.self)
      let isControl = units.count == 1 && (unit < 0x20 || unit == 0x7F)
      if isControl || swallowsCharacter {
        // Enter, Tab, Backspace, Escape, and Ctrl's and Alt's letters went with their key.
        swallowsCharacter = false
        return
      }
      if let pending = pendingKey {
        pendingKey = nil
        var modifiers = pending.modifiers
        // AltGr is Ctrl and Alt on Windows: what it types is text.
        if modifiers.isSuperset(of: [.control, .alt]) { modifiers.subtract([.control, .alt]) }
        _ = screen.key(
          TerminalKeyEvent(
            key: pending.key, modifiers: modifiers, text: text, isRepeat: pending.isRepeat))
      } else {
        // An input method's or the emoji panel's text, no key of its own.
        screen.insert(text: text)
      }
      setNeedsDisplay()
    }

    /// The character's unit as Windows sent it. Read from the interface itself: its Swift
    /// binding makes a `Character` of each unit, and fails on half of a surrogate pair.
    private static func unit(of args: WinUI.CharacterReceivedRoutedEventArgs) -> UInt16 {
      let abi:
        UnsafeMutablePointer<
          __x_ABI_CMicrosoft_CUI_CXaml_CInput_CICharacterReceivedRoutedEventArgs
        >? =
          args._getABI()
      guard let abi else { return 0 }
      var value: WCHAR = 0
      _ = abi.pointee.lpVtbl.pointee.get_Character(abi, &value)
      return value
    }

    private static func currentModifiers() -> TerminalModifiers {
      func isDown(_ key: Int32) -> Bool { GetKeyState(key) < 0 }
      var modifiers: TerminalModifiers = []
      if isDown(VK_SHIFT) { modifiers.insert(.shift) }
      if isDown(VK_CONTROL) { modifiers.insert(.control) }
      if isDown(VK_MENU) { modifiers.insert(.alt) }
      if isDown(VK_LWIN) || isDown(VK_RWIN) { modifiers.insert(.super) }
      return modifiers
    }

    /// The character a key types on the layout: unmodified, or with the keys held now. Asked
    /// without changing the keyboard's state, so that a dead key still composes.
    private static func character(of virtualKey: Int, scanCode: UInt32, withState: Bool)
      -> Character?
    {
      var state = [UInt8](repeating: 0, count: 256)
      if withState { _ = GetKeyboardState(&state) }
      var buffer = [WCHAR](repeating: 0, count: 8)
      // 4: leave the keyboard's state as it is (Windows 10 1607).
      let count = ToUnicodeEx(
        UINT(virtualKey), scanCode, state, &buffer, Int32(buffer.count), 4, GetKeyboardLayout(0))
      guard count > 0 else { return nil }
      let text = String(decoding: buffer[0..<Int(count)], as: UTF16.self)
      guard let character = text.first, text.count == 1 else { return nil }
      if !withState, character.isLetter { return Character(character.lowercased()) }
      return character
    }

    /// The keys Windows keeps: Alt+F4 closes the window, Alt+Space opens its menu, Ctrl+Tab
    /// leaves the terminal, and Alt with the numeric keypad types a character by its code.
    private static func isLeftToWindows(
      _ virtualKey: Int, modifiers: TerminalModifiers, status: UWP.CorePhysicalKeyStatus
    ) -> Bool {
      let alt = modifiers.contains(.alt) && !modifiers.contains(.control)
      if alt, virtualKey == Int(VK_F4) { return true }
      if modifiers == .alt, virtualKey == Int(VK_SPACE) { return true }
      if modifiers.contains(.control), virtualKey == Int(VK_TAB) { return true }
      guard modifiers == .alt else { return false }
      if (Int(VK_NUMPAD0)...Int(VK_NUMPAD9)).contains(virtualKey) { return true }
      // The keypad's digits with Num Lock off: the same keys as the arrows, but not extended.
      let keypad = [
        VK_INSERT, VK_END, VK_DOWN, VK_NEXT, VK_LEFT, VK_CLEAR, VK_RIGHT, VK_HOME, VK_UP, VK_PRIOR,
      ].map { Int($0) }
      return !status.isExtendedKey && keypad.contains(virtualKey)
    }

    /// The key behind a move of XAML's keyboard navigation.
    private static func navigationKey(_ direction: WinUI.FocusNavigationDirection)
      -> TerminalKeyEvent.Key?
    {
      switch direction {
      case .next, .previous: .tab
      case .up: .up
      case .down: .down
      case .left: .left
      case .right: .right
      default: nil
      }
    }

    private static func virtualKey(of key: TerminalKeyEvent.Key) -> Int {
      switch key {
      case .up: Int(VK_UP)
      case .down: Int(VK_DOWN)
      case .left: Int(VK_LEFT)
      case .right: Int(VK_RIGHT)
      default: Int(VK_TAB)
      }
    }

    /// The keys that type nothing, by their virtual-key code.
    static func namedKey(_ virtualKey: Int) -> TerminalKeyEvent.Key? {
      switch virtualKey {
      case Int(VK_ESCAPE): .escape
      case Int(VK_RETURN): .enter
      case Int(VK_TAB): .tab
      case Int(VK_BACK): .backspace
      case Int(VK_INSERT): .insert
      case Int(VK_DELETE): .delete
      case Int(VK_UP): .up
      case Int(VK_DOWN): .down
      case Int(VK_LEFT): .left
      case Int(VK_RIGHT): .right
      case Int(VK_HOME): .home
      case Int(VK_END): .end
      case Int(VK_PRIOR): .pageUp
      case Int(VK_NEXT): .pageDown
      case Int(VK_F1)...Int(VK_F24): .function(virtualKey - Int(VK_F1) + 1)
      case Int(VK_SHIFT), Int(VK_LSHIFT), Int(VK_RSHIFT): .modifier(.shift)
      case Int(VK_CONTROL), Int(VK_LCONTROL), Int(VK_RCONTROL): .modifier(.control)
      case Int(VK_MENU), Int(VK_LMENU), Int(VK_RMENU): .modifier(.alt)
      case Int(VK_LWIN), Int(VK_RWIN): .modifier(.super)
      default: nil
      }
    }

    // MARK: Mouse

    private var buttonDown = false
    private var clickCount = 1
    private var lastPress: (time: UInt64, cell: Position)?
    private var wheelRemainder = 0.0

    private func pointerPressed(_ args: WinUI.PointerRoutedEventArgs) {
      guard let point = try? args.getCurrentPoint(root), let properties = point.properties else {
        return
      }
      focus()
      _ = try? root.capturePointer(args.pointer)
      linkClicks.pointerDown()
      buttonDown = true
      let x = Double(point.position.x)
      let y = Double(point.position.y)
      let at = cell(atX: x, y: y)
      // The clicks of a double or triple one: within the system's interval, on the same cell.
      let now = GetTickCount64()
      if let last = lastPress, now - last.time <= UInt64(GetDoubleClickTime()),
        last.cell == at
      {
        // A fourth click and beyond keep the line, as on the Mac.
        clickCount = min(clickCount + 1, 3)
      } else {
        clickCount = 1
      }
      lastPress = (now, at)
      let button: TerminalMouseButton =
        properties.isRightButtonPressed
        ? .right : properties.isMiddleButtonPressed ? .middle : .left
      screen.pointerDown(
        at: at, pixel: (Int(x), Int(y)), button: button,
        modifiers: Self.modifiers(args.keyModifiers), clickCount: clickCount)
      setNeedsDisplay()
    }

    /// Where the pointer was last seen over the view.
    private var lastPointer = (cell: Position(col: 0, row: 0), pixel: (x: 0, y: 0))

    /// A drag cut short, by another window or a dialog: no release follows, so the program that
    /// follows the mouse, and the selection, are told of one where the pointer was last.
    private func pointerLost() {
      guard buttonDown else { return }
      buttonDown = false
      _ = screen.pointerUp(
        at: lastPointer.cell, pixel: lastPointer.pixel, button: .left,
        modifiers: Self.currentModifiers())
      setNeedsDisplay()
    }

    private func pointerReleased(_ args: WinUI.PointerRoutedEventArgs) {
      // Before the capture is released, which tells `pointerLost` of a capture lost.
      let wasDown = buttonDown
      buttonDown = false
      try? root.releasePointerCapture(args.pointer)
      // A press elsewhere, released here, is not a click: not on a link either.
      guard wasDown, let point = try? args.getCurrentPoint(root) else { return }
      let x = Double(point.position.x)
      let y = Double(point.position.y)
      let kind = point.properties?.pointerUpdateKind
      let button: TerminalMouseButton =
        kind == .rightButtonReleased ? .right : kind == .middleButtonReleased ? .middle : .left
      let outcome = screen.pointerUp(
        at: cell(atX: x, y: y), pixel: (Int(x), Int(y)), button: button,
        modifiers: Self.modifiers(args.keyModifiers))
      if case .link(let url, let opensAtOnce) = outcome {
        linkClicks.linkClicked(clickCount: clickCount, command: opensAtOnce) {
          Self.open(url)
        }
      }
      setNeedsDisplay()
    }

    private func pointerMoved(_ args: WinUI.PointerRoutedEventArgs) {
      guard let point = try? args.getCurrentPoint(root) else { return }
      let x = Double(point.position.x)
      let y = Double(point.position.y)
      let modifiers = Self.modifiers(args.keyModifiers)
      lastPointer = (cell(atX: x, y: y), (Int(x), Int(y)))
      if buttonDown {
        screen.pointerDragged(
          to: cell(atX: x, y: y, clampsRows: false), pixel: (Int(x), Int(y)), modifiers: modifiers)
      } else {
        screen.pointerMoved(to: cell(atX: x, y: y), pixel: (Int(x), Int(y)), modifiers: modifiers)
      }
      setNeedsDisplay()
    }

    private func wheel(_ args: WinUI.PointerRoutedEventArgs) {
      guard let point = try? args.getCurrentPoint(root), let properties = point.properties,
        !properties.isHorizontalMouseWheel
      else { return }
      // 120 a notch, three lines as Windows scrolls them; a touchpad sends parts of a notch.
      wheelRemainder -= Double(properties.mouseWheelDelta) / 120 * 3
      let lines = Int(wheelRemainder.rounded(.towardZero))
      guard lines != 0 else { return }
      wheelRemainder -= Double(lines)
      screen.wheel(
        lines: lines, at: cell(atX: Double(point.position.x), y: Double(point.position.y)),
        modifiers: Self.modifiers(args.keyModifiers))
      setNeedsDisplay()
    }

    private static func modifiers(_ keys: UWP.VirtualKeyModifiers) -> TerminalModifiers {
      var modifiers: TerminalModifiers = []
      let raw = keys.rawValue
      if raw & 1 != 0 { modifiers.insert(.control) }
      if raw & 2 != 0 { modifiers.insert(.alt) }
      if raw & 4 != 0 { modifiers.insert(.shift) }
      if raw & 8 != 0 { modifiers.insert(.super) }
      return modifiers
    }

    // MARK: Clipboard and links

    private func copySelection() {
      guard let text = screen.selectedText, !text.isEmpty else { return }
      // Windows' lines end in CR LF.
      Self.setClipboard(text.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    private func pasteClipboard() {
      guard let text = Self.clipboardText() else { return }
      // Windows' lines end in CR LF; a terminal's Enter is CR alone, as Windows Terminal pastes.
      screen.paste(text.replacingOccurrences(of: "\r\n", with: "\r"))
      setNeedsDisplay()
    }

    private static let unicodeText = UINT(13)  // CF_UNICODETEXT

    private static func setClipboard(_ text: String) {
      // An owner, without which EmptyClipboard leaves SetClipboardData to fail.
      guard OpenClipboard(GetActiveWindow()) else { return }
      defer { CloseClipboard() }
      EmptyClipboard()
      let units = Array(text.utf16) + [0]
      let bytes = units.count * MemoryLayout<UInt16>.size
      guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)) else { return }
      guard let destination = GlobalLock(memory) else {
        GlobalFree(memory)
        return
      }
      units.withUnsafeBytes { buffer in
        if let source = buffer.baseAddress {
          destination.copyMemory(from: source, byteCount: bytes)
        }
      }
      GlobalUnlock(memory)
      if SetClipboardData(unicodeText, memory) == nil { GlobalFree(memory) }
    }

    private static func clipboardText() -> String? {
      guard OpenClipboard(nil) else { return nil }
      defer { CloseClipboard() }
      guard let memory = GetClipboardData(unicodeText), let source = GlobalLock(memory) else {
        return nil
      }
      defer { GlobalUnlock(memory) }
      return String(decodingCString: source.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
    }

    /// Opens a link as the Mac does (`ExternalOpening`): a page or a mail address, nothing else —
    /// never a program or a file share a link in a program's output names.
    private static func open(_ url: String) {
      guard let address = URL(string: url), ExternalOpening.plan(for: address) != nil else {
        return
      }
      _ = address.absoluteString.withCString(encodedAs: UTF16.self) { target in
        "open".withCString(encodedAs: UTF16.self) { verb in
          ShellExecuteW(nil, verb, target, nil, nil, SW_SHOWNORMAL)
        }
      }
    }
  }
#endif
