import Foundation
import Observation
import VibeApplication
import VibePresentation
import VibeTerminalScreen

/// What a native terminal view of Windows and Linux draws and answers to (#503, #504): the screen
/// it reads frames from, and where its size, its focus and its links go. Everything the view needs
/// that is not drawing.
@MainActor
public protocol TerminalViewSource: AnyObject {
  var screen: TerminalScreen { get }
  /// Called when the screen has something new to draw.
  var requestDraw: (() -> Void)? { get set }
  /// The output fed to the screen so far, in bytes: its pace tells a view a flood (#763).
  var fedBytes: Int { get }
  /// Whether output received is still waiting to reach the screen.
  var isBehind: Bool { get }

  /// The view's size in cells, whenever it was measured.
  func resize(columns: Int, rows: Int)
  /// The view took the keyboard, or lost it.
  func focusChanged(_ focused: Bool)
  /// Escape was given to the program.
  func escapeTyped()
  /// Ctrl+Tab, or with Shift `backward`: true when it moved to another tab, and is not the
  /// program's.
  func movesTab(backward: Bool) -> Bool
  /// A link clicked, with Ctrl (`atOnce`) or Alt (`alternate`) held or not. False when nobody
  /// takes it: the view opens it itself.
  func openLink(_ link: String, atOnce: Bool, alternate: Bool) -> Bool
}

extension TerminalViewSource {
  public func focusChanged(_: Bool) {
    // A terminal of its own, the proof window's, has nobody to tell.
  }
  public func escapeTyped() {
    // Nor here.
  }
  public func movesTab(backward _: Bool) -> Bool { false }
  public func openLink(_: String, atOnce _: Bool, alternate _: Bool) -> Bool { false }
}

/// Feeds a pane's process to a screen, and the screen's keys and sizes to the process: what
/// `TerminalSurfaceCoordinator` does for the Mac's view, for those of Windows and Linux (#504).
///
/// One feed per pane, for as long as the pane lives, on screen or not: a program started in the
/// background asks its terminal questions — Codex waits for the cursor's position before it draws
/// anything — and only an emulator answers them. Put away for a few seconds, a feed reads nothing
/// but those questions (`TerminalQuerySentinel`), and catches up from the process's history when it
/// is shown again (#248).
///
/// The output is read off the main thread and handed to the screen in slices, 8 ms at most per turn
/// of the main loop, through `onMain`: a flood is drawn as it goes, and the window keeps answering.
/// Keys go to the process from a task of their own: they do not wait for the main actor, which the
/// loops of GTK and WinUI serve between two of their events.
@MainActor
public final class TerminalPaneFeed: TerminalViewSource {
  /// Where the terminal is shown.
  public enum Place: Equatable, Sendable {
    /// Nowhere: neither a size nor the keyboard is the user's.
    case hidden
    /// In its own view: the drawer's tab, the session's terminal.
    case own
    /// In a panel's block, in the conversation (#219): it sizes the process while it is shown, and
    /// leaves to the terminal's own view what the pane learns of it.
    case mirror
  }

  /// Runs its work on the main thread, once the main loop has nothing more urgent to do.
  public typealias OnMain = @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

  /// How long a terminal put away is still fed, as on the Mac: a look at the next session and back
  /// costs nothing.
  package static let suspensionDelay = Duration.seconds(5)
  package static let sliceSize = 64 * 1_024
  private static let turnBudget = Duration.milliseconds(8)
  /// Output read but not yet on the screen above which the reader waits: the session's stream then
  /// buffers, and past its bound says what it lost, which the screen draws again from the history.
  nonisolated private static let backlogLimit = 8 * 1_024 * 1_024
  /// A question the screen was fed only the start of ends after the place it stopped.
  nonisolated private static let sentinelLookBehind = 32
  private static let screenReportDelay = Duration.milliseconds(100)
  /// How long a terminal shown again is left blank before it says that it catches up, as on the Mac:
  /// most have done so by then.
  package static let catchUpNoticeDelay = Duration.milliseconds(150)

  public let screen: TerminalScreen
  public private(set) var pane: TerminalPaneModel
  public private(set) var place = Place.hidden
  public var requestDraw: (() -> Void)?
  /// Gives the keyboard to the view: asked for by the pane, and only while it is in its own place.
  public var takeKeyboard: (() -> Void)?
  /// Called with the screen's text a moment after it changed, while a panel's block shows it.
  public var onScreen: ((String) -> Void)?
  /// Called when Escape is typed in a panel's block.
  public var onEscape: (() -> Void)?
  /// Called for Ctrl+Tab: whether it moved to another tab.
  public var onMoveTab: ((_ backward: Bool) -> Bool)?

  private let onMain: OnMain
  private let suspensionDelay: Duration
  /// Whether the process runs in a Windows console: it draws its own screen, from the top, and
  /// knows nothing of what is above it.
  private let consoleErasesScreen: Bool
  private let commands: AsyncStream<Command>.Continuation

  /// The process the screen shows. By identity: a pane's processes all have its identifier.
  private var session: (any TerminalSession)?
  /// How far into the process's stream of output the screen has been fed: `nil` until it has.
  private var fedThrough: Int?
  /// How far its questions were answered, or lost with the output that held them: output fed again
  /// before this place, to draw the screen again, asks nothing.
  /// Kept by the pane too: a drawer's terminals are fed anew each time its session comes back.
  private var answeredThrough = 0 {
    didSet { if let session { pane.noteAnswered(answeredThrough, of: session) } }
  }
  /// A process replaced before the screen was fed all of it: its end is shown first. Kept until the
  /// screen has it: put away or read again meanwhile, what was waiting to be fed is let go (#835).
  private var unfinished: (session: any TerminalSession, fedThrough: Int)?
  /// The pane's notice, which it hands over once: kept until it is on screen, for the same reason.
  private var notice: [UInt8] = []
  /// The screen is missing output, and is drawn again from the history before anything else.
  private var needsRepaint = false
  /// Whether the screen shows anything yet: a prelude fed over what it shows starts it over.
  private var hasFed = false

  /// Which reading is current: what an earlier one still hands over is let go.
  private var reading = 0
  private var reader: Task<Void, Never>?
  private var inbox = Inbox()
  private var queue: [Item] = []
  private var queueStart = 0
  private var isDraining = false

  private var suspension: Task<Void, Never>?
  package private(set) var isSuspended = false
  private var sentinel: Task<Void, Never>?
  /// A catch-up the sentinel asked for is under way, and whether it asked again meanwhile.
  private var isWaking = false
  private var wakesAgain = false

  /// Nothing is drawn while the screen catches up on what it missed: it would show it
  /// fast-forwarding.
  package private(set) var isCatchingUp = false
  /// Says so on the pane, once it has lasted (#820).
  private var catchUpNotice: Task<Void, Never>?
  /// On while what is fed has nobody to answer: its questions are not for the process running now,
  /// nor is the folder it names this one's.
  private var isReplaying = false
  private var tracking = 0
  private var lastFocusRequest: Int
  private var screenReport: Task<Void, Never>?
  private var isClosed = false

  public private(set) var fedBytes = 0
  public var isBehind: Bool { queueStart < queue.count }

  private enum Command: Sendable {
    case write([UInt8], any TerminalSession)
    case resize(TerminalSize, any TerminalSession)
  }

  /// What is waiting to be fed, in the order of the stream.
  private enum Item {
    /// Output of the process, from the place the screen was fed to.
    case output(ArraySlice<UInt8>)
    /// What is shown above it and is not its own: a prelude, a notice, the end of the process
    /// before. Nothing it asks is answered.
    case above(ArraySlice<UInt8>)
    /// What follows was written for this size (#853), or for nobody knows which: the screen's own.
    case size(TerminalSize?)
    /// The end of the process before, from this place in its own stream.
    case end(ArraySlice<UInt8>, from: Int)
    /// All of it was fed.
    case ended
    /// The line the application writes above the process: a restart's separator.
    case notice
    /// What is on screen goes into the scrollback: the console that follows begins by erasing it.
    case scrollAway
    /// The output that follows starts at this place in the process's stream.
    case place(Int)
    case startOver
    /// The stream lost that many bytes before they were delivered.
    case dropped(Int)
    /// What was missed is on screen.
    case caughtUp
  }

  /// What the reader hands over, in the order of the stream.
  private enum Delivery: Sendable {
    /// The history of the process this one replaces, whose end the screen was not fed.
    case end(TerminalHistorySnapshot, after: Int)
    case history(TerminalHistorySnapshot)
    case output([UInt8])
    case dropped(Int)
  }

  /// What the reader handed over and the main loop has not taken yet, and how much of the output the
  /// screen has not read. Read at once when the screen changes size (#879), whatever the main loop
  /// was busy with.
  private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var deliveries: [Delivery] = []
    private var count = 0
    /// Bytes the screen has not read.
    var backlog: Int { lock.withLock { count } }
    func add(_ bytes: Int) { lock.withLock { count += bytes } }
    func deliver(_ delivery: Delivery) {
      lock.withLock {
        if case .output(let bytes) = delivery { count += bytes.count }
        deliveries.append(delivery)
      }
    }
    func take() -> [Delivery] {
      lock.withLock {
        defer { deliveries = [] }
        return deliveries
      }
    }
  }

  public init(
    pane: TerminalPaneModel, palette: TerminalPalette, onMain: @escaping OnMain
  ) {
    self.pane = pane
    self.onMain = onMain
    suspensionDelay = Self.suspensionDelay
    #if os(Windows)
      consoleErasesScreen = true
    #else
      consoleErasesScreen = false
    #endif
    lastFocusRequest = pane.focusRequest
    (screen, commands) = Self.makeScreen(of: pane, palette: palette)
    start()
  }

  package init(
    pane: TerminalPaneModel, suspensionDelay: Duration, consoleErasesScreen: Bool = false,
    onMain: @escaping OnMain
  ) {
    self.pane = pane
    self.onMain = onMain
    self.suspensionDelay = suspensionDelay
    self.consoleErasesScreen = consoleErasesScreen
    lastFocusRequest = pane.focusRequest
    (screen, commands) = Self.makeScreen(of: pane, palette: .light)
    start()
  }

  private static func makeScreen(
    of pane: TerminalPaneModel, palette: TerminalPalette
  ) -> (TerminalScreen, AsyncStream<Command>.Continuation) {
    // The size its process has: until a view measures it, the cursor is where the program put it.
    let size = pane.processSize ?? .default
    let screen = TerminalScreen(
      columns: size.columns, rows: size.rows,
      scrollback: TerminalScrollbackLimits.default.maximumLineCount, palette: palette)
    let (stream, continuation) = AsyncStream.makeStream(of: Command.self)
    // One consumer, one order: keys and sizes reach the process as the user made them.
    Task.detached { [weak pane] in
      for await command in stream {
        switch command {
        case .write(let bytes, let session): await session.write(bytes)
        case .resize(let size, let session):
          // Taller while an answer holds it so (#915), which may end as it is being told.
          var given: TerminalSize?
          while case let wanted = await pane?.sizeToGive(for: size) ?? size, wanted != given {
            await session.resize(to: wanted)
            given = wanted
          }
        }
      }
    }
    return (screen, continuation)
  }

  private func start() {
    screen.onSend = { [weak self] bytes, isAnswer in self?.send(bytes, isAnswer: isAnswer) }
    screen.onDirectory = { [weak self] directory in
      guard let self, !self.isReplaying else { return }
      self.pane.reportDirectory(directory)
    }
    connectPasteMode()
    followPane()
  }

  deinit {
    reader?.cancel()
    suspension?.cancel()
    sentinel?.cancel()
    screenReport?.cancel()
    catchUpNotice?.cancel()
    commands.finish()
  }

  /// Lets go of the process, which goes on: the pane is gone, or the window is.
  public func close() {
    guard !isClosed else { return }
    show(in: .hidden)
    isClosed = true
    stopReading()
    stopSuspension()
    screenReport?.cancel()
    commands.finish()
    requestDraw = nil
    takeKeyboard = nil
    onScreen = nil
    onEscape = nil
    onMoveTab = nil
  }

  // MARK: - The pane

  /// A relaunch can give the session another pane: the terminal goes on in the same view, what the
  /// earlier process wrote above.
  public func adopt(_ pane: TerminalPaneModel) {
    guard self.pane !== pane, !isClosed else { return }
    if place == .own { self.pane.setKeyboardFocus(false) }
    endCatchUpNotice()
    self.pane = pane
    lastFocusRequest = pane.focusRequest
    connectPasteMode()
    if place == .own {
      sendSize()
      pane.setKeyboardFocus(screen.isFocused)
    }
    followPane()
  }

  private func connectPasteMode() {
    pane.isBracketedPasteEnabled = { [weak screen] in
      screen?.terminal.bracketedPasteMode ?? false
    }
  }

  /// Follows the pane's process and its requests for the keyboard.
  private func followPane() {
    guard !isClosed else { return }
    tracking += 1
    let current = tracking
    let (session, request) = withObservationTracking {
      (pane.session, pane.focusRequest)
    } onChange: { [weak self] in
      // Called as the change begins: read once it is made.
      Task { @MainActor in
        guard let self, self.tracking == current else { return }
        self.followPane()
      }
    }
    if let session { attach(to: session) }
    if request != lastFocusRequest {
      lastFocusRequest = request
      honourFocusRequest()
    }
  }

  private func honourFocusRequest() {
    guard place == .own, let takeKeyboard, pane.takePendingFocusRequest() else { return }
    takeKeyboard()
  }

  // MARK: - Where it is shown

  /// Says where the terminal is shown. Shown again, it catches up on what it missed; put away, it
  /// is fed a little longer, then only watched.
  public func show(in place: Place) {
    guard !isClosed else { return }
    let previous = self.place
    if previous != place {
      if place == .mirror {
        sizeBeforeMirror = ownSize
      }
      self.place = place
      if previous == .own { pane.setKeyboardFocus(false) }
      if previous == .mirror { restoreOwnSize() }
    }
    if place == .hidden {
      endCatchUpNotice()
      scheduleSuspension()
      return
    }
    if previous != place {
      sendSize()
      if place == .own, screen.isFocused { pane.setKeyboardFocus(true) }
    }
    resume()
    announceCatchUp()
    honourFocusRequest()
    if place == .mirror { reportScreen() }
  }

  /// The size before a panel's block: that of a terminal its own view never measured.
  private var sizeBeforeMirror: TerminalSize?

  /// The size its own view measured is the process's again, and the screen's with it, which goes on
  /// being fed.
  private func restoreOwnSize() {
    guard let size = pane.viewportSize ?? sizeBeforeMirror else { return }
    setOwnSize(size)
    guard pane.noteViewportSize(size, isMirror: true), let session = pane.session else { return }
    commands.yield(.resize(size, session))
  }

  public func resize(columns: Int, rows: Int) {
    guard columns > 0, rows > 0, !isClosed else { return }
    let size = TerminalSize(columns: columns, rows: rows)
    let changes = size != ownSize
    if changes { setOwnSize(size) }
    hasMeasured = true
    sendSize()
    // Catching up, it is drawn once it has: the screen may have another size meanwhile.
    if changes, !isCatchingUp { requestDraw?() }
  }

  /// The size its view measured, or its process has. The screen has others while a history is fed
  /// to it at the sizes it was written for (#853), and this one again once it has caught up.
  private var ownSize: TerminalSize {
    keptSize ?? TerminalSize(columns: screen.terminal.cols, rows: screen.terminal.rows)
  }
  /// `ownSize`, while the screen has another.
  private var keptSize: TerminalSize?

  /// What the program wrote for the size before is read at that size: a shell draws its prompt again
  /// at each width, and goes up as many lines as it took at the one before. Read once the screen is
  /// wider, that prompt takes fewer lines, and the next one erases the output above it (#879). The
  /// main loop, busy laying the window out, may not have taken it yet. One turn's worth at most: a
  /// flood does not hold the window. What is past it, or still on its way from the program, is read
  /// at the new size.
  private func setOwnSize(_ size: TerminalSize) {
    if hasMeasured || pane.processSize != nil {
      receive()
      if isBehind { drain() }
    }
    if keptSize != nil {
      keptSize = size
    } else {
      screen.resize(
        columns: size.columns, rows: size.rows, growsFromBottom: consoleErasesScreen)
    }
  }

  /// Gives the screen the size what it is fed next was written for; its own when that is `nil`.
  ///
  /// Until a view measures it or its process has a size, it has none of its own, only the default:
  /// it keeps the last one, for narrowed it would cut the line the cursor is on, which is never
  /// folded.
  private func setReplaySize(_ size: TerminalSize?) {
    guard size != nil || hasMeasured || pane.processSize != nil else {
      keptSize = nil
      return
    }
    let own = ownSize
    keptSize = size == nil ? nil : own
    let next = size ?? own
    screen.resize(columns: next.columns, rows: next.rows, growsFromBottom: consoleErasesScreen)
  }

  /// Whether a view measured the terminal: until then its size is nobody's.
  private var hasMeasured = false

  private func sendSize() {
    guard hasMeasured, place != .hidden else { return }
    let size = ownSize
    guard pane.noteViewportSize(size, isMirror: place == .mirror), let session = pane.session
    else { return }
    // The session ignores a size it already has.
    commands.yield(.resize(size, session))
  }

  public func focusChanged(_ focused: Bool) {
    guard place == .own else { return }
    pane.setKeyboardFocus(focused)
  }

  public func escapeTyped() {
    guard place == .mirror else { return }
    onEscape?()
  }

  public func movesTab(backward: Bool) -> Bool { onMoveTab?(backward) ?? false }

  public func openLink(_ link: String, atOnce: Bool, alternate: Bool) -> Bool {
    // A plain click on what is not a page does nothing, rather than beep at each click.
    if atOnce || TerminalPaneModel.opensOnClick(link) {
      pane.openLink(link, gesture: .click(alternate: alternate))
    }
    return true
  }

  // MARK: - Input

  private func send(_ bytes: [UInt8], isAnswer: Bool) {
    guard !isReplaying, !bytes.isEmpty, let session = pane.session else { return }
    // Typed by the user: nothing is typed over it meanwhile (#352). What the terminal answers the
    // program of itself is not the user's (#411).
    let isReply = isAnswer || TerminalReply.isReply(bytes)
    if !isReply { pane.noteKeyboardInput() }
    pane.noteInput(bytes, isReply: isReply)
    commands.yield(.write(bytes, session))
  }

  // MARK: - Reading

  private func attach(to session: any TerminalSession) {
    guard self.session !== session else { return }
    if let previous = self.session, let fedThrough { unfinished = (previous, fedThrough) }
    self.session = session
    fedThrough = nil
    answeredThrough = pane.answeredThrough(of: session)
    needsRepaint = false
    stopSuspension()
    sendSize()
    startReading()
    if place == .hidden { scheduleSuspension() }
  }

  private func stopReading() {
    reading += 1
    reader?.cancel()
    reader = nil
    inbox = Inbox()
    queue.removeAll()
    queueStart = 0
    // Left halfway through a history: what is read next says its own sizes.
    setReplaySize(nil)
  }

  /// Reads the process from where the screen stopped, then live.
  private func startReading() {
    stopReading()
    guard let session, !isClosed else { return }
    isCatchingUp = true
    let current = reading
    let onMain = onMain
    let inbox = inbox
    let earlier = unfinished
    reader = Task.detached { [weak self] in
      let deliver: @Sendable (Delivery) -> Void = { delivery in
        inbox.deliver(delivery)
        onMain { self?.receive(reading: current) }
      }
      if let earlier {
        deliver(.end(await earlier.session.history(), after: earlier.fedThrough))
      }
      let attachment = await session.attach()
      guard !Task.isCancelled else { return }
      deliver(.history(attachment.history))
      for await event in attachment.events {
        guard !Task.isCancelled else { return }
        switch event {
        case .output(let bytes):
          deliver(.output(bytes))
          while inbox.backlog > Self.backlogLimit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
          }
        case .outputDropped(let count):
          deliver(.dropped(count))
          return
        case .stateChanged, .historyTruncated, .outputPulse:
          continue
        }
      }
    }
  }

  private func receive(reading: Int) {
    guard reading == self.reading else { return }
    receive()
  }

  private func receive() {
    for delivery in inbox.take() {
      switch delivery {
      case .end(let history, let offset): finish(history, after: offset)
      case .history(let history): began(with: history)
      case .output(let bytes): enqueue(.output(bytes[...]))
      case .dropped(let count): enqueue(.dropped(count))
      }
    }
  }

  /// The end of the process this one replaces, above it.
  private func finish(_ history: TerminalHistorySnapshot, after offset: Int) {
    if offset < history.startOffset { queue.append(.startOver) }
    var place = max(offset, history.startOffset)
    // Nothing to feed, the screen is left as it is: made smaller and larger again, it would lose the
    // rows under the cursor.
    for part in TerminalHistorySizes.parts(of: history, after: offset) where !part.bytes.isEmpty {
      queue += [.size(part.size), .end(part.bytes, from: place)]
      place += part.bytes.count
    }
    queue.append(.ended)
    drainSoon()
  }

  /// The history of the process: all of it under its prelude the first time, only what the screen
  /// has not been fed afterwards.
  private func began(with history: TerminalHistorySnapshot) {
    guard let session else { return }
    let start: Int
    let sizeAtStart = TerminalHistorySizes.parts(of: history, after: history.startOffset).first?
      .size
    if let fedThrough, !needsRepaint, fedThrough >= history.startOffset {
      start = fedThrough
    } else {
      let prelude = pane.prelude(above: session)
      if fedThrough != nil {
        // The history let go of output the screen never saw, or its stream lost some: going on from
        // the stale screen would show the rest out of place, from the middle of a sequence.
        needsRepaint = true
        queue.append(.startOver)
      } else {
        // The prelude holds all the screen showed of the process before: it starts over rather
        // than show it twice.
        if !prelude.isEmpty, hasFed || isBehind { queue.append(.startOver) }
        notice += pane.takePendingNotice()
        queue.append(.notice)
      }
      queue.append(contentsOf: above(prelude, size: sizeAtStart))
      queue.append(.place(history.startOffset))
      start = history.startOffset
    }
    for part in TerminalHistorySizes.parts(of: history, after: start) where !part.bytes.isEmpty {
      inbox.add(part.bytes.count)
      queue += [.size(part.size), .output(part.bytes)]
    }
    queue.append(.caughtUp)
    drainSoon()
  }

  /// What is shown above a process. A Windows console erases the screen as it starts (#504): before
  /// each one — those the prelude holds, found after the reset that ends a history, then the one
  /// about to run, whose first `size` is — what is on screen goes into the scrollback. It goes at
  /// the size of the console that erases: made wider afterwards, the screen would take lines back.
  private func above(_ prelude: [UInt8], size: TerminalSize?) -> [Item] {
    let runs = self.runs(of: prelude)
    return runs.enumerated().flatMap { index, item -> [Item] in
      guard case .above(let bytes) = item else {
        return index == runs.count - 1 ? [.size(size), item] : [item]
      }
      return TerminalHistorySizes.parts(ofMarked: bytes).flatMap { part -> [Item] in
        // A run after the first goes on at the size of the one before it.
        (part.size.map { [.size($0)] } ?? []) + [.above(part.bytes)]
      }
    } + [.size(size)]
  }

  private func runs(of prelude: [UInt8]) -> [Item] {
    guard consoleErasesScreen else { return [.above(prelude[...])] }
    var items: [Item] = []
    var rest = prelude[...]
    while let reset = rest.firstRange(of: DrawerRestoration.softReset),
      let erase = rest[reset.upperBound...].firstRange(of: Array("\u{1B}[2J".utf8))
    {
      items += [.above(rest[..<erase.lowerBound]), .scrollAway]
      rest = rest[erase.lowerBound...]
    }
    return items + [.above(rest), .scrollAway]
  }

  private func scrollAway() {
    guard hasFed else { return }
    feed(DrawerRestoration.softReset[...], replayed: true)
    let shown = TerminalText.visibleScreen(of: screen.terminal)
    guard !shown.isEmpty else { return }
    let lines = shown.split(separator: "\n", omittingEmptySubsequences: false).count
    let scroll =
      "\u{1B}[\(screen.terminal.rows);1H" + String(repeating: "\n", count: lines) + "\u{1B}[H"
    feed(Array(scroll.utf8)[...], replayed: true)
  }

  nonisolated private static func part(
    of history: TerminalHistorySnapshot, after offset: Int
  ) -> ArraySlice<UInt8> {
    let skipped = min(max(0, offset - history.startOffset), history.bytes.count)
    return history.bytes[skipped...]
  }

  private func enqueue(_ item: Item) {
    queue.append(item)
    drainSoon()
  }

  // MARK: - Feeding

  private func drainSoon() {
    guard !isDraining else { return }
    isDraining = true
    onMain { [weak self] in
      self?.isDraining = false
      self?.drain()
    }
  }

  /// Feeds the screen for one turn of the main loop, and comes back for the rest once the loop has
  /// drawn and handled its events. Called at once by a change of size, it leaves the turn already
  /// asked for as it is: another beside it would take the main loop twice as long, each time.
  private func drain() {
    let began = ContinuousClock.now
    let fedBefore = fedBytes
    while queueStart < queue.count, ContinuousClock.now - began < Self.turnBudget {
      let item = queue[queueStart]
      switch item {
      case .output(let bytes):
        let slice = feedOutput(bytes)
        if slice < bytes.count {
          queue[queueStart] = .output(bytes.dropFirst(slice))
          continue
        }
      case .above(let bytes):
        let slice = bytes.prefix(Self.sliceSize)
        feed(slice, replayed: true)
        if slice.count < bytes.count {
          queue[queueStart] = .above(bytes.dropFirst(slice.count))
          continue
        }
      case .size(let size):
        setReplaySize(size)
      case .end(let bytes, let place):
        let slice = bytes.prefix(Self.sliceSize)
        feed(slice, replayed: true)
        let next = place + slice.count
        unfinished?.fedThrough = next
        if slice.count < bytes.count {
          queue[queueStart] = .end(bytes.dropFirst(slice.count), from: next)
          continue
        }
      case .ended:
        unfinished = nil
        setReplaySize(nil)
      case .notice:
        feed(notice[...], replayed: true)
        notice = []
      case .scrollAway:
        scrollAway()
      case .place(let offset):
        fedThrough = offset
      case .startOver:
        screen.reset()
      case .dropped(let count):
        fedThrough = (fedThrough ?? 0) + count
        answeredThrough = max(answeredThrough, fedThrough ?? 0)
        needsRepaint = true
        // From the history, which still holds them. What waited behind is read again with it.
        startReading()
        return
      case .caughtUp:
        // Only now: put away halfway through, the screen is drawn again from its start.
        setReplaySize(nil)
        needsRepaint = false
        isCatchingUp = false
        endCatchUpNotice()
        caughtUp()
      }
      queueStart += 1
    }
    if queueStart == queue.count {
      queue.removeAll(keepingCapacity: true)
      queueStart = 0
    } else if queueStart > 256 {
      queue.removeFirst(queueStart)
      queueStart = 0
    }
    if fedBytes != fedBefore { reportScreen() }
    if !isCatchingUp { requestDraw?() }
    if queueStart < queue.count { drainSoon() }
  }

  /// Feeds the start of `bytes`, up to a slice, and says how much: never across the place from
  /// which questions are answered.
  private func feedOutput(_ bytes: ArraySlice<UInt8>) -> Int {
    let place = fedThrough ?? 0
    let replayed = place < answeredThrough
    var count = min(bytes.count, Self.sliceSize)
    if replayed { count = min(count, answeredThrough - place) }
    guard count > 0 else { return 0 }
    // Moved first: what the screen asks for while it reads is about a stream read this far.
    fedThrough = place + count
    if !replayed { answeredThrough = place + count }
    feed(bytes.prefix(count), replayed: replayed)
    inbox.add(-count)
    return count
  }

  private func feed(_ bytes: ArraySlice<UInt8>, replayed: Bool) {
    guard !bytes.isEmpty else { return }
    hasFed = true
    isReplaying = replayed
    screen.feed(bytes)
    isReplaying = false
    fedBytes += bytes.count
  }

  private func reportScreen() {
    guard place == .mirror, onScreen != nil, screenReport == nil else { return }
    screenReport = Task { [weak self] in
      try? await Task.sleep(for: Self.screenReportDelay)
      guard !Task.isCancelled, let self else { return }
      self.screenReport = nil
      guard self.place == .mirror else { return }
      self.onScreen?(TerminalText.visibleScreen(of: self.screen.terminal))
    }
  }

  // MARK: - Put away (#248)

  private func scheduleSuspension() {
    guard suspension == nil, !isSuspended, session != nil, !isClosed else { return }
    suspension = Task { [weak self, suspensionDelay] in
      try? await Task.sleep(for: suspensionDelay)
      guard !Task.isCancelled else { return }
      self?.suspend()
    }
  }

  private func suspend() {
    suspension = nil
    guard let session, !isSuspended, place == .hidden else { return }
    isSuspended = true
    // What was read and not fed yet is read again from the history.
    stopReading()
    let offset = (fedThrough ?? 0) - Self.sentinelLookBehind
    let onMain = onMain
    sentinel = Task.detached { [weak self] in
      let attachment = await session.attach()
      var scanner = TerminalQuerySentinel()
      let history = attachment.history
      if scanner.scan(Self.part(of: history, after: offset)) != nil {
        onMain { self?.wake() }
      }
      for await event in attachment.events {
        guard !Task.isCancelled else { return }
        guard case .output(let bytes) = event, scanner.scan(bytes) != nil else { continue }
        onMain { self?.wake() }
      }
    }
  }

  /// Brings the screen up to date without showing it: it answers from the exact state of its
  /// screen, then goes back to being fed nothing.
  private func wake() {
    guard isSuspended, let session else { return }
    guard !isWaking else {
      wakesAgain = true
      return
    }
    isWaking = true
    let current = reading
    let onMain = onMain
    let inbox = inbox
    let earlier = unfinished
    Task.detached { [weak self] in
      if let earlier {
        inbox.deliver(.end(await earlier.session.history(), after: earlier.fedThrough))
      }
      inbox.deliver(.history(await session.history()))
      onMain { self?.receive(reading: current) }
    }
  }

  private func caughtUp() {
    guard isWaking else { return }
    isWaking = false
    if wakesAgain {
      wakesAgain = false
      wake()
    }
  }

  private func resume() {
    let wasSuspended = isSuspended
    stopSuspension()
    if wasSuspended { startReading() }
  }

  /// Says that the terminal on screen catches up once that has lasted: read again after it was put
  /// away, or left while it did and shown again before it was put away.
  private func announceCatchUp() {
    guard isCatchingUp, catchUpNotice == nil else { return }
    catchUpNotice = Task { [weak self] in
      try? await Task.sleep(for: Self.catchUpNoticeDelay)
      guard !Task.isCancelled, let self, self.isCatchingUp, self.place != .hidden else { return }
      self.pane.isCatchingUp = true
    }
  }

  private func endCatchUpNotice() {
    catchUpNotice?.cancel()
    catchUpNotice = nil
    if pane.isCatchingUp { pane.isCatchingUp = false }
  }

  private func stopSuspension() {
    suspension?.cancel()
    suspension = nil
    sentinel?.cancel()
    sentinel = nil
    isWaking = false
    wakesAgain = false
    isSuspended = false
  }
}
