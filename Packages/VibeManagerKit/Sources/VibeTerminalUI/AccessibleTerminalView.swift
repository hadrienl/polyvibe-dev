import AppKit
import SwiftTerm
import VibeApplication
import VibePresentation

/// SwiftTerm's view, readable by VoiceOver.
///
/// SwiftTerm 1.20.0 exposes nothing to accessibility on the Mac: its service is a stub, and the
/// terminal was a silent rectangle. This makes it one read-only text area whose value is the
/// history then the screen, read line by line, and whose label names the session and what its
/// agent is doing. Read Last Output (⌃⌥⌘O) says the last lines on demand.
public final class AccessibleTerminalView: TerminalView {
  /// "Terminal — <session> — <agent state>", set by the surface.
  public var accessibilityTitle = String(localized: "Terminal", bundle: .module)

  public override func isAccessibilityElement() -> Bool { true }

  public override func accessibilityRole() -> NSAccessibility.Role? { .textArea }

  public override func accessibilityRoleDescription() -> String? {
    String(localized: "terminal", bundle: .module, comment: "What VoiceOver calls the element.")
  }

  public override func accessibilityLabel() -> String? { accessibilityTitle }

  /// On while the terminal answers the program of itself — its attributes, the cursor's place, a
  /// focus report, a click it reports: SwiftTerm sends those through the delegate as it sends the
  /// keys, and they are not the user's (#417).
  private(set) var isAnswering = false

  public override func send(source: Terminal, data: ArraySlice<UInt8>) {
    isAnswering = true
    defer { isAnswering = false }
    super.send(source: source, data: data)
  }

  /// Told of Escape without a modifier, on its way to the program: the block a panel opens in the
  /// conversation follows what it does there (#219). SwiftTerm's handling of keys cannot be
  /// overridden: Escape is seen before it, while this view has the keyboard, and passed on.
  var onEscape: (() -> Void)? {
    didSet {
      guard (onEscape == nil) != (escapeMonitor == nil) else { return }
      if onEscape == nil {
        escapeMonitor.map(NSEvent.removeMonitor)
        escapeMonitor = nil
      } else {
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard event.keyCode == 53,
            event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
          else { return event }
          let window = event.window.map(ObjectIdentifier.init)
          MainActor.assumeIsolated {
            guard let self, let onEscape = self.onEscape,
              window == self.window.map(ObjectIdentifier.init),
              self.window?.firstResponder === self
            else { return }
            onEscape()
          }
          return event
        }
      }
    }
  }
  private var escapeMonitor: Any?

  /// Where a paste is read from: a test gives one of its own.
  var pasteboard = NSPasteboard.general

  /// SwiftTerm's own paste, of the text alone (`PastedText`). Without text, as with an image, a
  /// program that asked for bracketed pastes is still told of one, as SwiftTerm does.
  public override func paste(_ sender: Any) {
    let text = pasteboard.string(forType: .string) ?? ""
    let cleaned = PastedText.cleaned(text)
    guard getTerminal().bracketedPasteMode else {
      if !cleaned.isEmpty {
        insertText(cleaned, replacementRange: NSRange(location: 0, length: 0))
      }
      return
    }
    unmarkText()
    send(txt: "\u{1B}[200~")
    send(txt: cleaned)
    send(txt: "\u{1B}[201~")
  }

  public override func removeFromSuperview() {
    onEscape = nil
    super.removeFromSuperview()
  }

  // MARK: - Editing keys

  public override init(frame: NSRect) {
    super.init(frame: frame)
    // Option writes the layout's characters, as in Terminal and iTerm2: see `TerminalEditingKeys`.
    optionAsMetaKey = false
  }

  public convenience init() {
    self.init(frame: .zero)
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    optionAsMetaKey = false
  }

  // Removed in `deinit`, which is not on the main actor; only ever touched there and on it.
  nonisolated(unsafe) private var editingKeyMonitor: Any?

  deinit {
    if let editingKeyMonitor { NSEvent.removeMonitor(editingKeyMonitor) }
  }

  /// The keys whose press was sent here, until they are released: a program that asked for the
  /// releases would be told by SwiftTerm of one whose press it never saw.
  private var editingKeysDown: Set<UInt16> = []

  /// Sees the keys before SwiftTerm, whose handling of them cannot be overridden, while the view
  /// is in a window.
  private func installEditingKeyMonitor() {
    if window == nil {
      editingKeyMonitor.map(NSEvent.removeMonitor)
      editingKeyMonitor = nil
      editingKeysDown = []
    } else if editingKeyMonitor == nil {
      editingKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
        [weak self] event in
        let window = event.window.map(ObjectIdentifier.init)
        let taken = MainActor.assumeIsolated {
          guard let self, window == self.window.map(ObjectIdentifier.init),
            self.window?.firstResponder === self
          else { return false }
          return self.takesKey(event)
        }
        return taken ? nil : event
      }
    }
  }

  /// Whether a key event stops here, seen before anything else in the application.
  private func takesKey(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return releaseEditingKey(event) }
    if TerminalEditingKeys.togglesOptionAsMeta(event) { return true }
    guard !hasMarkedText(),
      TerminalEditingKeys.bytes(keyCode: event.keyCode, modifiers: event.modifierFlags) != nil
    else { return false }
    // A shortcut of the window or of the menu keeps the key, as it did when SwiftTerm had it:
    // they are asked first, which a monitor would otherwise skip.
    if window?.performKeyEquivalent(with: event) == true
      || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    {
      return true
    }
    return sendEditingKey(event)
  }

  /// Sends what an editing key of the Mac means to the program, and says whether it did: a key
  /// that is not one of them is left to SwiftTerm, and so is every key while a dead key waits for
  /// its letter.
  func sendEditingKey(_ event: NSEvent) -> Bool {
    guard !hasMarkedText(),
      let bytes = TerminalEditingKeys.bytes(
        keyCode: event.keyCode, modifiers: event.modifierFlags)
    else { return false }
    // As every key does in SwiftTerm.
    selectNone()
    send(bytes)
    editingKeysDown.insert(event.keyCode)
    return true
  }

  /// Whether a key released is one whose press was sent here: its release is not SwiftTerm's.
  func releaseEditingKey(_ event: NSEvent) -> Bool {
    editingKeysDown.remove(event.keyCode) != nil
  }

  /// Told when the view joins a window, or leaves one: what follows the keyboard is installed on
  /// the window, and SwiftUI may update the view before it has one.
  var onWindowChange: (() -> Void)?

  /// The size a hidden terminal was given, held back while the column keeps changing (#150).
  ///
  /// Every session's terminal stays mounted, hidden behind the one on screen, and a new size
  /// makes SwiftTerm reflow the whole scrollback — ten thousand lines and more. Folding the
  /// sidebar, or opening the web view, narrows the column one animation frame at a time: every
  /// hidden terminal reflowed at every frame, on the main thread, and the animation stuttered.
  ///
  /// A hidden terminal is not drawn, so it waits for the size to settle — `settleDelay` without a
  /// new one, the end of a live resize, or being shown — and then takes the last one, in a single
  /// reflow, and tells its program. It must not wait for longer: a session shown as a
  /// conversation keeps its terminal hidden, and the agent formats what it writes for the width
  /// its terminal reports; a session restored behind the one on screen starts its agent at the
  /// first size its terminal got, often one of the layout's intermediate passes.
  private(set) var deferredSize: NSSize?

  /// How long a hidden terminal's size must stay unchanged before it is taken: longer than the
  /// frames of an animation are apart, short enough that a program is told almost at once.
  var settleDelay: Duration = .milliseconds(250)

  private var settleTask: Task<Void, Never>?

  public override func setFrameSize(_ newSize: NSSize) {
    // Its first size is never held back: the program cannot start without one.
    if isHidden, !frame.size.equalTo(.zero) {
      deferredSize = newSize.equalTo(frame.size) ? nil : newSize
      scheduleSettle()
      return
    }
    deferredSize = nil
    settleTask?.cancel()
    settleTask = nil
    super.setFrameSize(newSize)
    snapshot = nil
  }

  private func scheduleSettle() {
    settleTask?.cancel()
    settleTask = nil
    guard deferredSize != nil else { return }
    let delay = settleDelay
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.applyDeferredSize()
    }
  }

  /// Takes the size held back, if there is one.
  func applyDeferredSize() {
    settleTask?.cancel()
    settleTask = nil
    guard let size = deferredSize else { return }
    deferredSize = nil
    super.setFrameSize(size)
    snapshot = nil
  }

  /// Gives the emulator the size of the view as it is, whatever it was fed at meanwhile (#853). A
  /// size held back stays held back: `setFrameSize` would take this one for its replacement.
  func measureAgain() {
    super.setFrameSize(frame.size)
    snapshot = nil
  }

  public override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    applyDeferredSize()
  }

  public override func viewDidUnhide() {
    applyDeferredSize()
    super.viewDidUnhide()
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    installLinkPointer()
    installEditingKeyMonitor()
    onWindowChange?()
  }

  // MARK: - Links (#186)

  /// Whether a click without ⌘ opens a link, or reaches the waiting double click.
  let linkClicks = TerminalLinkClicks()

  /// Told of a link chosen from the terminal's menu, with how to open it.
  var openLinkFromMenu: ((String, LinkGesture) -> Void)?
  /// Whether the session has a web view the menu of a link can offer.
  var hasWebView: () -> Bool = { false }

  /// Whether the program in the terminal follows the mouse: then a click is its own, and a link
  /// opens with ⌘-click only.
  var programFollowsMouse: Bool {
    allowMouseReporting && getTerminal().mouseMode != .off
  }

  /// A plain click opens a link, and hovering one underlines it — unless the program follows the
  /// mouse. SwiftTerm looks for a link before it hands a release to the program: in `.hover` it
  /// would open the link and never send the release. Called before each gesture is read, so that a
  /// program that turns the mouse on or off is followed from the next one.
  func syncLinkMode() {
    let wanted: LinkHighlightMode = programFollowsMouse ? .hoverWithModifier : .hover
    // The setter redraws the whole screen: only on a change.
    if linkHighlightMode != wanted { linkHighlightMode = wanted }
  }

  public override func mouseDown(with event: NSEvent) {
    linkClicks.pointerDown()
    syncLinkMode()
    // Under a program that follows the mouse, a ⌘-click on a link opens it on the release, which
    // SwiftTerm then does not send on: the program would be told of a press that never ends. It
    // is told of neither.
    if event.modifierFlags.contains(.command), programFollowsMouse, link(at: event) != nil {
      return
    }
    pressedCell = cell(at: convert(event.locationInWindow, from: nil))
    super.mouseDown(with: event)
  }

  /// SwiftTerm opens the links it finds itself; the address of a session written as text is one
  /// only we know.
  public override func mouseUp(with event: NSEvent) {
    let cell = cell(at: convert(event.locationInWindow, from: nil))
    let command = event.modifierFlags.contains(.command)
    let withheld = programFollowsMouse && command
    defer { pressedCell = nil }
    guard let cell, withheld || (!programFollowsMouse && pressedCell == cell),
      let address = writtenSessionLink(atScreen: cell)
    else {
      super.mouseUp(with: event)
      return
    }
    // The program was not told of the press either.
    if !withheld { super.mouseUp(with: event) }
    linkClicks.linkClicked(clickCount: event.clickCount, command: command) { [weak self] in
      self?.openLinkFromMenu?(address, .click(alternate: false))
    }
  }

  /// The cell of the last press, to tell a click from a drag that selects.
  private var pressedCell: Position?

  public override func menu(for event: NSEvent) -> NSMenu? {
    guard let link = link(at: event), let url = TerminalPaneModel.url(fromLink: link) else {
      return super.menu(for: event)
    }
    let menu = NSMenu()
    for action in LinkMenuAction.actions(for: url, hasWebView: hasWebView()) {
      let item = LinkMenuItem(title: action.title) { [weak self] in
        if let gesture = action.gesture {
          self?.openLinkFromMenu?(link, gesture)
        } else {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
      }
      menu.addItem(item)
    }
    return menu
  }

  /// The cell under a point of the view, on the screen rather than in the scrollback.
  func cell(at point: NSPoint) -> Position? {
    let terminal = getTerminal()
    guard let (width, height) = cellSize, width > 0, height > 0 else { return nil }
    let column = Int(point.x / width)
    let row = Int((frame.height - point.y) / height)
    guard (0..<terminal.cols).contains(column), (0..<terminal.rows).contains(row) else {
      return nil
    }
    return Position(col: column, row: row)
  }

  /// The size of a cell, exactly as SwiftTerm lays them out: its own size is not public, and
  /// `cellSizeInPixels` rounds it to the pixel, which puts a click far right several columns off.
  /// The optimal frame is the cells' size times the grid, plus the scroller when it shows.
  private var cellSize: (width: CGFloat, height: CGFloat)? {
    let terminal = getTerminal()
    guard terminal.cols > 0, terminal.rows > 0 else { return nil }
    let frame = getOptimalFrameSize()
    // The width SwiftTerm reserves for its scroller, unless it hides it.
    let scroller = subviews.lazy.compactMap { $0 as? NSScroller }.first
    let reserved =
      scroller.map {
        $0.isHidden ? 0 : NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle)
      }
      ?? 0
    let width = frame.width - reserved
    return (width / CGFloat(terminal.cols), frame.height / CGFloat(terminal.rows))
  }

  /// The link at a cell of the screen: an OSC 8 address, or text that reads as one.
  func link(atScreen cell: Position) -> String? {
    writtenSessionLink(atScreen: cell)
      ?? getTerminal().link(at: .screen(cell), mode: .explicitAndImplicit)
  }

  /// The address of a session written as text at a cell, on two rows if it wraps; `nil` when the
  /// cell carries an OSC 8 link, which SwiftTerm opens.
  private func writtenSessionLink(atScreen cell: Position) -> String? {
    let terminal = getTerminal()
    guard terminal.link(at: .screen(cell), mode: .explicitOnly) == nil else { return nil }
    let rows = max(0, cell.row - 1)...min(terminal.rows - 1, cell.row + 1)
    // One ASCII character a cell, so that an offset in the text is a cell.
    var text = ""
    for row in rows {
      for column in 0..<terminal.cols {
        let character = terminal.getCharacter(col: column, row: row) ?? " "
        text.append(
          character.isASCII && !character.isNewline && character != "\0" ? character : " ")
      }
    }
    return SessionLink.address(
      in: text, at: (cell.row - rows.lowerBound) * terminal.cols + cell.col)
  }

  func link(at event: NSEvent) -> String? {
    cell(at: convert(event.locationInWindow, from: nil)).flatMap(link(atScreen:))
  }

  // MARK: Pointer

  /// SwiftTerm shows the I-beam everywhere, and its `mouseMoved` cannot be overridden from here: a
  /// tracking area of our own shows the pointing hand over what a click opens.
  private var linkPointer: LinkPointer?
  private var showsHand = false

  private func installLinkPointer() {
    guard window != nil, linkPointer == nil else { return }
    let pointer = LinkPointer(view: self)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: pointer))
    linkPointer = pointer
    syncLinkMode()
  }

  fileprivate func pointerMoved(_ event: NSEvent) {
    syncLinkMode()
    let cell = cell(at: convert(event.locationInWindow, from: nil))
    // Looked up at every move, as SwiftTerm does for its underline: output scrolling under a still
    // pointer changes what is under it.
    let pointerIsOnLink =
      cell.flatMap(link(atScreen:)).map(TerminalPaneModel.opensOnClick) ?? false
    let clickable =
      pointerIsOnLink && (!programFollowsMouse || event.modifierFlags.contains(.command))
    if clickable {
      NSCursor.pointingHand.set()
    } else if showsHand {
      NSCursor.iBeam.set()
    }
    showsHand = clickable
  }

  fileprivate func pointerExited() {
    showsHand = false
  }

  // VoiceOver reads the terminal as a text area: history then screen, line by line, with the
  // insertion point at the cursor (#226). SwiftTerm already tells VoiceOver of every redraw
  // (`updateDisplay`, not something a subclass can change); what it costs here is reading the
  // history again, so that is done at most once per interval while output keeps coming.

  private struct Snapshot {
    let text: TerminalAccessibleText
    let builtAt: ContinuousClock.Instant
    let columns: Int
    let rows: Int
  }

  private var snapshot: Snapshot?
  private var snapshotIsStale = false
  /// How long a text read stays good enough while output keeps changing it.
  var rebuildInterval: Duration = .seconds(1)
  /// The clock the interval is measured on; the tests move it by hand.
  var clock: () -> ContinuousClock.Instant = { .now }
  /// How many times the text was read from the terminal, for the tests.
  private(set) var textBuilds = 0

  var accessibleText: TerminalAccessibleText {
    let terminal = getTerminal()
    let now = clock()
    // A new size — a resize, a zoom — shows other lines: read again at once.
    if let snapshot, snapshot.columns == terminal.cols, snapshot.rows == terminal.rows,
      !snapshotIsStale || now < snapshot.builtAt + rebuildInterval
    {
      return snapshot.text
    }
    let text = TerminalAccessibleText(terminal: terminal)
    textBuilds += 1
    snapshot = Snapshot(text: text, builtAt: now, columns: terminal.cols, rows: terminal.rows)
    snapshotIsStale = false
    return text
  }

  /// Output was fed: the text is read again at the next question, once the interval is over.
  func textDidChange() {
    snapshotIsStale = true
  }

  public override func scrolled(source terminal: Terminal, yDisp: Int) {
    super.scrolled(source: terminal, yDisp: yDisp)
    snapshotIsStale = true
  }

  public override func accessibilityValue() -> Any? { accessibleText.string }

  public override func accessibilityNumberOfCharacters() -> Int { accessibleText.length }

  public override func accessibilityVisibleCharacterRange() -> NSRange {
    accessibleText.visibleRange
  }

  public override func accessibilityLine(for index: Int) -> Int {
    accessibleText.line(for: index)
  }

  public override func accessibilityRange(forLine line: Int) -> NSRange {
    accessibleText.range(forLine: line)
  }

  public override func accessibilityString(for range: NSRange) -> String? {
    accessibleText.string(for: range)
  }

  public override func accessibilitySelectedTextRange() -> NSRange {
    NSRange(location: accessibleText.insertionPoint, length: 0)
  }

  public override func accessibilitySelectedText() -> String? { "" }

  public override func accessibilityInsertionPointLineNumber() -> Int {
    accessibleText.line(for: accessibleText.insertionPoint)
  }

  public override func isAccessibilityFocused() -> Bool {
    window?.firstResponder === self
  }

  public override func accessibilityHelp() -> String? {
    String(
      localized:
        "Read Last Output, Control-Option-Command-O, reads the last lines the agent wrote.",
      bundle: .module, comment: "Read Last Output is a command of the View menu.")
  }
}

/// Receives the moves over the terminal for its pointer: SwiftTerm's own tracking areas send them
/// to the view, whose handler is not ours to extend.
private final class LinkPointer: NSResponder {
  private weak var view: AccessibleTerminalView?

  init(view: AccessibleTerminalView) {
    self.view = view
    super.init()
  }

  required init?(coder: NSCoder) { nil }

  override func mouseMoved(with event: NSEvent) {
    view?.pointerMoved(event)
  }

  override func mouseExited(with event: NSEvent) {
    view?.pointerExited()
  }
}

/// A menu item that runs a closure.
final class LinkMenuItem: NSMenuItem {
  private let perform: () -> Void

  init(title: String, perform: @escaping () -> Void) {
    self.perform = perform
    super.init(title: title, action: #selector(run), keyEquivalent: "")
    target = self
  }

  required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func run() {
    perform()
  }
}
