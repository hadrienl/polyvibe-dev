import Foundation
import SwiftTerm
import VibeApplication

/// A terminal as the views of Windows and Linux use it (#503): SwiftTerm's emulator, and all that
/// the Mac's view does around it but draw — the selection, the mouse told to the program or used
/// to select, the links under the pointer, the keys, pastes, the focus, the colours a program
/// sets. A view hands it its events in cells and draws the `frame()` it reads out.
///
/// What it does follows SwiftTerm's Mac view (`MacTerminalView`), the reference for the port.
@MainActor
public final class TerminalScreen {
  public let terminal: Terminal
  public let selection: SelectionService
  /// The colours drawn now: the view's theme, what a program set over it (OSC 10, 11, 12), and
  /// the 256 numbered colours as the emulator holds them.
  public private(set) var palette: TerminalPalette {
    didSet { needsDisplay = true }
  }
  /// The view's own colours, set by `setTheme`: what a reset comes back to.
  private var theme: TerminalPalette

  /// Bytes for the program, and whether the terminal answered it of itself (a query's reply, a
  /// focus or mouse report) rather than the user typed them (#411).
  public var onSend: (([UInt8], _ isAnswer: Bool) -> Void)?
  /// The folder a shell says it is in (OSC 7).
  public var onDirectory: ((String?) -> Void)?
  public var onTitle: ((String) -> Void)?
  public var onBell: (() -> Void)?
  /// Text a program put on the clipboard (OSC 52).
  public var onClipboardCopy: ((Data) -> Void)?

  /// Something changed that the view must draw again.
  public private(set) var needsDisplay = true
  public private(set) var cursorShape: TerminalCursor.Shape
  public private(set) var cursorBlinks: Bool
  public private(set) var isCursorVisible = true
  /// Whether the view holds the keyboard: the cursor is hollow without it, and a program that asked
  /// is told (`CSI ? 1004 h`).
  public private(set) var isFocused = false
  /// Cells underlined as the link under the pointer.
  public private(set) var linkHighlight: [TerminalRowSpan] = []

  private let adapter: Adapter
  /// On while the emulator reads output: what it sends meanwhile answers the program.
  private var isFeeding = false
  /// Numbered colours the emulator changed (OSC 4, or all of them when its palette is rebuilt),
  /// still to be read back: SwiftTerm keeps its palette to itself.
  private var changedColors: Set<Int> = []
  private var readingColors = false
  /// Whether the output read so far ends between two sequences and two characters: only then may
  /// the colours be asked of the emulator, without cutting a sequence of the program's short.
  private var boundary = TerminalStreamBoundary()
  private var pointer = PointerState()

  public init(
    columns: Int, rows: Int, scrollback: Int, palette: TerminalPalette = .light
  ) {
    let adapter = Adapter()
    let options = TerminalOptions(cols: columns, rows: rows, scrollback: scrollback)
    terminal = Terminal(delegate: adapter, options: options)
    selection = SelectionService(terminal: terminal)
    self.palette = palette
    theme = palette
    self.adapter = adapter
    (cursorShape, cursorBlinks) = Self.shape(of: options.cursorStyle)
    adapter.screen = self
    applyTheme()
  }

  /// The view's colours — the system's text on its background, light or dark —, given to the
  /// emulator as the Mac's view gives its own: SwiftTerm derives the numbered colours past the
  /// sixteenth from them.
  public func setTheme(_ palette: TerminalPalette) {
    theme = palette
    applyTheme()
  }

  private func applyTheme() {
    var next = palette
    next.foreground = theme.foreground
    next.background = theme.background
    next.cursor = theme.cursor
    next.selection = theme.selection
    next.boldIsBright = theme.boldIsBright
    palette = next
    terminal.foregroundColor = theme.foreground.swiftTermColor
    terminal.backgroundColor = theme.background.swiftTermColor
    terminal.cursorColor = theme.cursor?.swiftTermColor
    changedColors = Set(0..<256)
    readChangedColors()
  }

  // MARK: - Output

  /// Reads output of the program.
  public func feed(_ bytes: ArraySlice<UInt8>) {
    guard !bytes.isEmpty else { return }
    // Output clears a selection, as on the Mac while the program may follow the mouse.
    selection.active = false
    isFeeding = true
    terminal.feed(buffer: bytes)
    isFeeding = false
    boundary.scan(bytes)
    needsDisplay = true
    readChangedColors()
  }

  /// Starts over from an empty screen and history.
  public func reset() {
    terminal.resetToInitialState()
    terminal.clearScrollback()
    boundary = TerminalStreamBoundary()
    selection.active = false
    linkHighlight = []
    needsDisplay = true
    // What a program set is gone with it: the view's colours come back.
    applyTheme()
  }

  /// Made taller, the emulator takes lines back from the history to fill its top. With
  /// `growsFromBottom` they stay there, and the new rows are blank, under the others: a Windows
  /// console knows nothing of that history, draws its own screen again from the top, and would
  /// erase them for good (#915).
  public func resize(columns: Int, rows: Int, growsFromBottom: Bool = false) {
    guard columns > 0, rows > 0, columns != terminal.cols || rows != terminal.rows else { return }
    if growsFromBottom, rows > terminal.rows { addRowsAtBottom(rows - terminal.rows) }
    terminal.resize(cols: columns, rows: rows)
    selection.active = false
    linkHighlight = []
    needsDisplay = true
  }

  /// The height alone, before any change of width, which folds the lines anew.
  private func addRowsAtBottom(_ count: Int) {
    let history = terminal.lineCount - terminal.rows
    let shown = terminal.buffer.yDisp
    terminal.resize(cols: terminal.cols, rows: terminal.rows + count)
    let taken = history - (terminal.lineCount - terminal.rows)
    guard taken > 0 else { return }
    for _ in 0..<taken { terminal.scroll() }
    terminal.buffer.y = max(0, terminal.buffer.y - taken)
    terminal.buffer.savedY = max(0, terminal.buffer.savedY - taken)
    // Scrolled up by the user, it still shows the same lines.
    if shown < history { terminal.buffer.yDisp = shown }
  }

  /// What the view draws now. Reading it clears `needsDisplay`.
  public func frame() -> TerminalFrame {
    needsDisplay = false
    let selected = selection.active ? ordered(selection.start, selection.end) : nil
    let cursor =
      isCursorVisible
      ? (shape: cursorShape, blinks: cursorBlinks, hollow: !isFocused) : nil
    return TerminalFrame.read(
      terminal, palette: palette, selection: selected, linkHighlight: linkHighlight,
      cursor: cursor)
  }

  /// What a screen reader reads: the history, then the screen.
  package func accessibleText() -> TerminalAccessibleText {
    TerminalAccessibleText(terminal: terminal)
  }

  // MARK: - Keys, text, focus

  /// Tells the program of a key. Returns whether the terminal used it: a key it ignores is the
  /// window's.
  @discardableResult
  public func key(_ event: TerminalKeyEvent) -> Bool {
    switch TerminalKeyEncoder(terminal: terminal).action(for: event) {
    case .send(let bytes):
      if !event.isRelease { clearSelection() }
      sendUserInput(bytes)
      return true
    case .scrollPage(let up):
      scroll(lines: up ? -terminal.rows : terminal.rows)
      return true
    case .ignore:
      return false
    }
  }

  /// Text from a method of input — an IME's committed text — typed as it is.
  public func insert(text: String) {
    guard !text.isEmpty else { return }
    clearSelection()
    sendUserInput(Array(text.utf8))
  }

  /// A paste, its text cleaned (`PastedText`), bracketed when the program asked for it so that it
  /// is not run line by line.
  public func paste(_ text: String) {
    let text = PastedText.cleaned(text)
    guard !text.isEmpty else { return }
    var bytes = Array(text.utf8)
    if terminal.bracketedPasteMode {
      bytes = Array("\u{1B}[200~".utf8) + bytes + Array("\u{1B}[201~".utf8)
    }
    sendUserInput(bytes)
  }

  public func setFocused(_ focused: Bool) {
    guard focused != isFocused else { return }
    isFocused = focused
    needsDisplay = true
    // A focus report is the terminal's, not a key the user typed (#411).
    isFeeding = true
    terminal.setTerminalFocus(focused)
    isFeeding = false
  }

  /// The user's bytes: the view follows them back to the cursor, as the Mac's does.
  private func sendUserInput(_ bytes: [UInt8]) {
    scrollToBottom()
    onSend?(bytes, false)
  }

  // MARK: - History

  /// Moves the view by `lines` through the history, up when negative.
  public func scroll(lines: Int) {
    let buffer = terminal.buffer
    let bottom = max(0, terminal.lineCount - terminal.rows)
    let target = min(max(buffer.yDisp + lines, 0), bottom)
    guard target != buffer.yDisp else { return }
    buffer.yDisp = target
    linkHighlight = []
    needsDisplay = true
  }

  public func scrollToBottom() {
    scroll(lines: terminal.lineCount)
  }

  /// How far back the view is, for a scroller: the first row shown and the rows there are.
  public var scrollPosition: (top: Int, total: Int, visible: Int) {
    (terminal.buffer.yDisp, terminal.lineCount, terminal.rows)
  }

  // MARK: - Selection

  public var selectedText: String? {
    guard selection.active else { return nil }
    let text = selection.getSelectedText()
    return text.isEmpty ? nil : text
  }

  public func selectAll() {
    selection.selectAll()
    needsDisplay = true
  }

  public func clearSelection() {
    guard selection.active else { return }
    selection.active = false
    needsDisplay = true
  }

  private func ordered(_ first: Position, _ second: Position) -> (start: Position, end: Position) {
    (first.row, first.col) <= (second.row, second.col) ? (first, second) : (second, first)
  }

  // MARK: - Delegate

  fileprivate func send(_ data: ArraySlice<UInt8>) {
    if readingColors {
      readColorReply(data)
      return
    }
    onSend?([UInt8](data), isFeeding)
  }

  fileprivate func cursorStyleChanged(_ style: CursorStyle) {
    (cursorShape, cursorBlinks) = Self.shape(of: style)
    needsDisplay = true
  }

  fileprivate func cursorVisibility(_ visible: Bool) {
    isCursorVisible = visible
    needsDisplay = true
  }

  fileprivate func colorChanged(_ index: Int?) {
    // Every colour when the emulator rebuilt its palette: a reset, a new default pair.
    if let index { changedColors.insert(index) } else { changedColors = Set(0..<256) }
  }

  fileprivate func setDefaultColor(foreground: SwiftTerm.Color?, background: SwiftTerm.Color?) {
    if let foreground { palette.foreground = TerminalRGB(foreground) }
    if let background { palette.background = TerminalRGB(background) }
  }

  fileprivate func setCursorColor(_ color: SwiftTerm.Color?) {
    palette.cursor = color.map(TerminalRGB.init)
  }

  private static func shape(of style: CursorStyle) -> (TerminalCursor.Shape, Bool) {
    switch style {
    case .blinkBlock: (.block, true)
    case .steadyBlock: (.block, false)
    case .blinkUnderline: (.underline, true)
    case .steadyUnderline: (.underline, false)
    case .blinkBar: (.bar, true)
    case .steadyBar: (.bar, false)
    }
  }

  // MARK: Colours set by number

  /// The emulator keeps its numbered colours to itself: each one changed is asked back the way a
  /// program would ask it (`OSC 4 ; n ; ?`), its answer read here rather than sent on. Only between
  /// two sequences of the program's and two characters: asked in the middle of one, the question
  /// would cut it short. Otherwise they wait for output that ends cleanly.
  private func readChangedColors() {
    guard !changedColors.isEmpty, boundary.isClean else { return }
    let indexes = changedColors.sorted()
    changedColors.removeAll()
    readingColors = true
    let query = indexes.map { "\u{1B}]4;\($0);?\u{1B}\\" }.joined()
    terminal.feed(text: query)
    readingColors = false
  }

  /// `OSC 4 ; n ; rgb:rrrr/gggg/bbbb ST`.
  private func readColorReply(_ data: ArraySlice<UInt8>) {
    let text = String(decoding: data, as: UTF8.self)
    for reply in text.components(separatedBy: "]4;").dropFirst() {
      let body = reply.prefix { $0 != "\u{1B}" && $0 != "\u{07}" }
      let parts = body.split(separator: ";", maxSplits: 1)
      guard parts.count == 2, let index = Int(parts[0]), (0..<256).contains(index),
        let color = SwiftTerm.Color.parse(String(parts[1]))
      else { continue }
      palette.ansi[index] = TerminalRGB(color)
    }
  }
}

// MARK: - The mouse

/// A button of the mouse, as xterm numbers them.
public enum TerminalMouseButton: Int, Sendable {
  case left = 0
  case middle = 1
  case right = 2
}

/// What a gesture of the mouse asks of the view, beyond drawing again.
public enum TerminalPointerOutcome: Equatable, Sendable {
  case none
  /// A click released on a link, not dragged: the view decides whether it opens (`opensAtOnce`
  /// when the platform's modifier — Ctrl, ⌘ on the Mac — was held).
  case link(String, opensAtOnce: Bool)
}

private struct PointerState {
  var didDrag = false
  var clickCount = 0
  var buttonDown: TerminalMouseButton?
  /// Where the button went down, in the buffer: a drag selects from there.
  var pressedAt: Position?
}

extension TerminalScreen {
  /// Whether the program follows the mouse: then a click is its own, and a link opens only with
  /// the modifier held.
  public var programFollowsMouse: Bool { terminal.mouseMode != .off }

  /// Shift selects even under a program that follows the mouse, unless it asked for Shift too.
  private func reportsMouse(_ modifiers: TerminalModifiers) -> Bool {
    programFollowsMouse && !(modifiers.contains(.shift) && !terminal.mouseShiftCapture)
  }

  private func bufferPosition(_ cell: Position) -> Position {
    Position(
      col: min(max(cell.col, 0), terminal.cols - 1),
      row: terminal.buffer.yDisp + min(max(cell.row, 0), terminal.rows - 1))
  }

  private func buttonFlags(
    _ button: TerminalMouseButton, release: Bool, _ modifiers: TerminalModifiers
  ) -> Int {
    terminal.encodeButton(
      button: button.rawValue, release: release, shift: modifiers.contains(.shift),
      meta: modifiers.contains(.alt), control: modifiers.contains(.control))
  }

  private func report(
    _ flags: Int, at cell: Position, pixel: (x: Int, y: Int), motion: Bool = false
  ) {
    let column = min(max(cell.col, 0), terminal.cols - 1)
    let row = min(max(cell.row, 0), terminal.rows - 1)
    // A report is the terminal's, not a key the user typed (#411).
    isFeeding = true
    if motion {
      terminal.sendMotion(buttonFlags: flags, x: column, y: row, pixelX: pixel.x, pixelY: pixel.y)
    } else {
      terminal.sendEvent(buttonFlags: flags, x: column, y: row, pixelX: pixel.x, pixelY: pixel.y)
    }
    isFeeding = false
  }

  /// A press at a cell of the viewport. `clickCount` is the system's: two selects a word, three a
  /// line.
  public func pointerDown(
    at cell: Position, pixel: (x: Int, y: Int) = (0, 0), button: TerminalMouseButton = .left,
    modifiers: TerminalModifiers = [], clickCount: Int = 1,
    platformModifier: TerminalModifiers = .control
  ) {
    pointer.didDrag = false
    pointer.clickCount = clickCount
    pointer.buttonDown = button
    pointer.pressedAt = bufferPosition(cell)
    // With the platform's modifier, a press on a link under a program that follows the mouse is
    // the link's: its release opens it and is not told, so neither is the press (as on the Mac,
    // `AccessibleTerminalView.mouseDown`) — the program would see a button never let go.
    if programFollowsMouse, modifiers.contains(platformModifier), link(at: cell) != nil { return }
    if reportsMouse(modifiers) {
      // SwiftTerm's Mac view tells X10 of the release only (`sendButtonPress`).
      if terminal.mouseMode != .x10 {
        report(buttonFlags(button, release: false, modifiers), at: cell, pixel: pixel)
      }
      return
    }
    guard button == .left else { return }
    let position = bufferPosition(cell)
    switch clickCount {
    case 1:
      if selection.active {
        if modifiers.contains(.shift) {
          selection.shiftExtend(bufferPosition: position)
        } else {
          selection.active = false
        }
      }
    case 2:
      selection.selectWordOrExpression(at: position, in: terminal.buffer)
    default:
      selection.select(row: position.row)
    }
    needsDisplay = true
  }

  /// The pointer moved with a button held.
  public func pointerDragged(
    to cell: Position, pixel: (x: Int, y: Int) = (0, 0), modifiers: TerminalModifiers = []
  ) {
    if reportsMouse(modifiers) {
      if terminal.mouseMode == .buttonEventTracking || terminal.mouseMode == .anyEvent {
        let button = pointer.buttonDown ?? .left
        report(buttonFlags(button, release: false, modifiers), at: cell, pixel: pixel, motion: true)
      }
      return
    }
    guard pointer.buttonDown == .left else { return }
    let position = bufferPosition(cell)
    if selection.active {
      selection.dragExtend(bufferPosition: position)
    } else {
      // From the press, which the Mac's view takes at the first drag event, a pixel away.
      selection.setSoftStart(bufferPosition: pointer.pressedAt ?? position)
      selection.startSelection()
      selection.dragExtend(bufferPosition: position)
    }
    pointer.didDrag = true
    // Past the top or the bottom, the view scrolls the history under the selection.
    if cell.row < 0 {
      scroll(lines: cell.row)
    } else if cell.row >= terminal.rows {
      scroll(lines: cell.row - terminal.rows + 1)
    }
    needsDisplay = true
  }

  /// A release. `platformModifier` is Ctrl on Windows and Linux, ⌘ on the Mac: the modifier that
  /// opens a link at once.
  public func pointerUp(
    at cell: Position, pixel: (x: Int, y: Int) = (0, 0), button: TerminalMouseButton = .left,
    modifiers: TerminalModifiers = [], platformModifier: TerminalModifiers = .control
  ) -> TerminalPointerOutcome {
    defer {
      pointer.buttonDown = nil
      pointer.didDrag = false
    }
    let opensAtOnce = modifiers.contains(platformModifier)
    // A link is looked for before the release reaches the program, as on the Mac; under a program
    // that follows the mouse it opens with the modifier only, and the program is told of nothing.
    if button == .left, !pointer.didDrag, !programFollowsMouse || opensAtOnce,
      let link = link(at: cell)
    {
      return .link(link, opensAtOnce: opensAtOnce)
    }
    if reportsMouse(modifiers) {
      report(buttonFlags(button, release: true, modifiers), at: cell, pixel: pixel)
    }
    return .none
  }

  /// The pointer moved, no button held: the link under it is underlined, and a program that
  /// follows every motion is told.
  public func pointerMoved(
    to cell: Position?, pixel: (x: Int, y: Int) = (0, 0), modifiers: TerminalModifiers = [],
    platformModifier: TerminalModifiers = .control
  ) {
    let highlight: [TerminalRowSpan]
    if let cell, !programFollowsMouse || modifiers.contains(platformModifier) {
      highlight = linkSpans(at: cell)
    } else {
      highlight = []
    }
    if highlight != linkHighlight {
      linkHighlight = highlight
      needsDisplay = true
    }
    if let cell, terminal.mouseMode == .anyEvent {
      // No button: a release's code, as the Mac's view sends it; the motion adds its own bit.
      report(buttonFlags(.left, release: true, modifiers), at: cell, pixel: pixel, motion: true)
    }
  }

  /// The wheel, in lines, up when negative. Told to a program that follows the mouse; turned into
  /// arrows on a full-screen program's screen (DECSET 1007); else the history scrolls.
  public func wheel(
    lines: Int, at cell: Position, pixel: (x: Int, y: Int) = (0, 0),
    modifiers: TerminalModifiers = []
  ) {
    guard lines != 0 else { return }
    let up = lines < 0
    if reportsMouse(modifiers) {
      let flags = terminal.encodeButton(
        button: up ? 4 : 5, release: false, shift: modifiers.contains(.shift),
        meta: modifiers.contains(.alt), control: modifiers.contains(.control))
      for _ in 0..<abs(lines) { report(flags, at: cell, pixel: pixel) }
      return
    }
    if terminal.isCurrentBufferAlternate {
      guard terminal.alternateScrollMode else { return }
      let arrow: [UInt8] =
        terminal.applicationCursor
        ? (up ? EscapeSequences.moveUpApp : EscapeSequences.moveDownApp)
        : (up ? EscapeSequences.moveUpNormal : EscapeSequences.moveDownNormal)
      for _ in 0..<abs(lines) { onSend?(arrow, false) }
      return
    }
    scroll(lines: lines)
  }

  // MARK: Links

  /// The link at a cell of the viewport: an OSC 8 address, or text that reads as one.
  public func link(at cell: Position) -> String? {
    guard (0..<terminal.cols).contains(cell.col), (0..<terminal.rows).contains(cell.row) else {
      return nil
    }
    return terminal.link(at: .screen(cell), mode: .explicitAndImplicit)
  }

  /// The cells the link at `cell` covers, row by row: the cells that carry the same OSC 8
  /// address, or the place of the text SwiftTerm read as an address in the line, wrapped rows
  /// included.
  func linkSpans(at cell: Position) -> [TerminalRowSpan] {
    guard let link = link(at: cell), let line = terminal.getLine(row: cell.row) else { return [] }
    if line[cell.col].hasPayload {
      let payload = line[cell.col].getPayload() as? String
      let columns = min(terminal.cols, line.count)
      func same(_ column: Int) -> Bool {
        line[column].hasPayload && line[column].getPayload() as? String == payload
      }
      var first = cell.col
      while first > 0, same(first - 1) { first -= 1 }
      var last = cell.col
      while last + 1 < columns, same(last + 1) { last += 1 }
      return [TerminalRowSpan(row: cell.row, columns: first..<(last + 1))]
    }
    // The rows of the line on screen: those before it that wrap into it, those it wraps into.
    var top = cell.row
    while top > 0, terminal.getLine(row: top)?.isWrapped == true { top -= 1 }
    var bottom = cell.row
    while bottom + 1 < terminal.rows, terminal.getLine(row: bottom + 1)?.isWrapped == true {
      bottom += 1
    }
    // Each cell's text, the second half of a wide character empty.
    var cells: [(position: Position, text: String)] = []
    for row in top...bottom {
      guard let rowLine = terminal.getLine(row: row) else { continue }
      for column in 0..<min(terminal.cols, rowLine.count) {
        let data = rowLine[column]
        let character = terminal.getCharacter(for: data)
        let text = data.width == 0 ? "" : (character == "\u{0}" ? " " : String(character))
        cells.append((Position(col: column, row: row), text))
      }
    }
    // The occurrence of the address over `cell`.
    for first in cells.indices where !cells[first].text.isEmpty {
      var text = ""
      var last = first
      while last < cells.count, text.count < link.count {
        text += cells[last].text
        last += 1
      }
      let covered = cells[first..<last].map(\.position)
      guard text == link, covered.contains(cell) else { continue }
      // Covered cells run in reading order: each row's are contiguous, first to last.
      var spans: [TerminalRowSpan] = []
      for position in covered {
        if let index = spans.indices.last, spans[index].row == position.row {
          spans[index].columns = spans[index].columns.lowerBound..<(position.col + 1)
        } else {
          spans.append(
            TerminalRowSpan(row: position.row, columns: position.col..<(position.col + 1)))
        }
      }
      return spans
    }
    return [TerminalRowSpan(row: cell.row, columns: cell.col..<(cell.col + 1))]
  }
}

extension Terminal {
  /// The lines the active buffer holds, history and screen: SwiftTerm keeps their count to itself,
  /// and answers for a line only while it exists.
  var lineCount: Int {
    let top = buffer.totalLinesTrimmed
    var known = max(rows, 1)
    guard getScrollInvariantLine(row: top + known - 1) != nil else { return rows }
    var beyond = known * 2
    while getScrollInvariantLine(row: top + beyond - 1) != nil {
      known = beyond
      beyond *= 2
    }
    // A line exists at `known - 1`, none at `beyond - 1`.
    while beyond - known > 1 {
      let middle = (known + beyond) / 2
      if getScrollInvariantLine(row: top + middle - 1) != nil {
        known = middle
      } else {
        beyond = middle
      }
    }
    return known
  }
}

/// SwiftTerm's delegate. SwiftTerm calls it on the thread that feeds it, the main one: the
/// conformance checks it there.
@MainActor
private final class Adapter: @preconcurrency TerminalDelegate {
  weak var screen: TerminalScreen?

  func send(source: Terminal, data: ArraySlice<UInt8>) {
    screen?.send(data)
  }

  func showCursor(source: Terminal) {
    screen?.cursorVisibility(true)
  }

  func hideCursor(source: Terminal) {
    screen?.cursorVisibility(false)
  }

  func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
    screen?.cursorStyleChanged(newStyle)
  }

  func setTerminalTitle(source: Terminal, title: String) {
    screen?.onTitle?(title)
  }

  func hostCurrentDirectoryUpdated(source: Terminal) {
    screen?.onDirectory?(source.hostCurrentDirectory)
  }

  func bell(source: Terminal) {
    screen?.onBell?()
  }

  func clipboardCopy(source: Terminal, content: Data) {
    screen?.onClipboardCopy?(content)
  }

  func colorChanged(source: Terminal, idx: Int?) {
    screen?.colorChanged(idx)
  }

  func setForegroundColor(source: Terminal, color: SwiftTerm.Color) {
    screen?.setDefaultColor(foreground: color, background: nil)
  }

  func setBackgroundColor(source: Terminal, color: SwiftTerm.Color) {
    screen?.setDefaultColor(foreground: nil, background: color)
  }

  func setCursorColor(source: Terminal, color: SwiftTerm.Color?) {
    screen?.setCursorColor(color)
  }

  func getColors(source: Terminal) -> (foreground: SwiftTerm.Color, background: SwiftTerm.Color) {
    let palette = screen?.palette ?? .light
    return (palette.foreground.swiftTermColor, palette.background.swiftTermColor)
  }
}
