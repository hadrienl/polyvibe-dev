import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeTerminalScreen

@testable import VibePresentation
@testable import VibeTerminalReading

/// A process that writes what the test says, keeps it in its history, and records what the
/// terminal sends it.
private actor ScriptedSession: TerminalSession {
  nonisolated let id: TerminalID
  private var printed: [UInt8] = []
  private var trimmed = 0
  private var historySizes: [TerminalHistorySize] = []
  private var subscribers: [UUID: AsyncStream<TerminalEvent>.Continuation] = [:]
  private var stateReaders: [AsyncStream<TerminalEvent>.Continuation] = []
  private(set) var written: [[UInt8]] = []
  private(set) var sizes: [TerminalSize] = []

  init(id: TerminalID) { self.id = id }

  func attach() -> TerminalAttachment {
    let (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
    let subscriber = UUID()
    subscribers[subscriber] = continuation
    continuation.onTermination = { _ in Task { await self.remove(subscriber) } }
    return TerminalAttachment(
      state: .running(processIdentifier: 7), history: history(), events: events)
  }

  func attach(_ interest: TerminalEventInterest) -> TerminalAttachment {
    guard interest == .state else { return attach() }
    let (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
    stateReaders.append(continuation)
    return TerminalAttachment(
      state: .running(processIdentifier: 7), history: history(), events: events)
  }

  private func remove(_ subscriber: UUID) { subscribers[subscriber] = nil }

  func print(_ text: String) {
    let bytes = Array(text.utf8)
    printed += bytes
    for continuation in subscribers.values { continuation.yield(.output(bytes)) }
  }

  /// Output its readers are only told they lost.
  func printDropped(_ text: String) {
    let bytes = Array(text.utf8)
    printed += bytes
    for continuation in subscribers.values {
      continuation.yield(.outputDropped(byteCount: bytes.count))
    }
  }

  func trimHistory(keepingLast count: Int) { trimmed = max(trimmed, printed.count - count) }

  var sent: String { String(decoding: written.flatMap { $0 }, as: UTF8.self) }
  /// The cursor's position, answered.
  var cursorReports: Int { sent.components(separatedBy: "R").count - 1 }

  func state() -> TerminalProcessState { .running(processIdentifier: 7) }
  func history() -> TerminalHistorySnapshot {
    TerminalHistorySnapshot(
      bytes: Array(printed[trimmed...]), droppedByteCount: trimmed, startOffset: trimmed,
      sizes: historySizes)
  }
  func keep(_ history: TerminalHistorySnapshot) {
    printed = history.bytes
    historySizes = history.sizes
  }
  func write(_ bytes: [UInt8]) { written.append(bytes) }
  /// As a real one, it ignores a size it already has.
  func resize(to size: TerminalSize) {
    if sizes.last != size { sizes.append(size) }
  }
  func stop(gracePeriod _: Duration) {
    // Nothing runs.
  }
  func kill() {
    // Nothing runs.
  }
}

private actor NoSupervisor: TerminalSupervisor {
  func start(_: TerminalSpec, for _: TerminalID) throws -> any TerminalSession {
    throw TerminalError.spawnFailed(code: 1)
  }
  func session(for _: TerminalID) -> (any TerminalSession)? { nil }
  func stop(id _: TerminalID, gracePeriod _: Duration) {
    // Nothing was started.
  }
  func stopAll(gracePeriod _: Duration) {
    // Nothing was started.
  }
}

/// The main loop, which the test holds: what is handed over waits until it is let run.
private final class HeldMain: @unchecked Sendable {
  typealias Work = @MainActor @Sendable () -> Void
  private let lock = NSLock()
  private var isHolding = false
  private var held: [Work] = []

  var count: Int { lock.withLock { held.count } }
  func hold() { lock.withLock { isHolding = true } }

  func run(_ work: @escaping Work) {
    let waits = lock.withLock {
      if isHolding { held.append(work) }
      return isHolding
    }
    if !waits { Task { @MainActor in work() } }
  }

  /// Runs what waits; what that hands over in turn waits.
  @MainActor
  func runHeld() {
    let works = lock.withLock {
      defer { held = [] }
      return held
    }
    for work in works { work() }
  }

  @MainActor
  func release() {
    lock.withLock { isHolding = false }
    runHeld()
  }
}

@MainActor
private struct Harness {
  let session: ScriptedSession
  let pane: TerminalPaneModel
  let feed: TerminalPaneFeed

  static func pane(_ session: ScriptedSession, prelude: String = "") async -> TerminalPaneModel {
    let pane = TerminalPaneModel(
      terminalID: session.id, supervisor: NoSupervisor(), spec: nil, viewportTimeout: .zero,
      refuseLink: {
        // No sound in a test.
      })
    if !prelude.isEmpty { pane.post(prelude: Array(prelude.utf8)) }
    await pane.adopt(session)
    return pane
  }

  static func make(
    prelude: String = "", history: String = "", shown: Bool = true,
    suspensionDelay: Duration = .seconds(60), consoleErasesScreen: Bool = false
  ) async -> Harness {
    let session = ScriptedSession(id: TerminalID())
    if !history.isEmpty { await session.print(history) }
    let pane = await Self.pane(session, prelude: prelude)
    let feed = TerminalPaneFeed(
      pane: pane, suspensionDelay: suspensionDelay, consoleErasesScreen: consoleErasesScreen
    ) { work in
      Task { @MainActor in work() }
    }
    if shown { feed.show(in: .own) }
    return Harness(session: session, pane: pane, feed: feed)
  }

  var text: String { TerminalText.visibleScreen(of: feed.screen.terminal) }

  /// Ends with the test: the suite's time limit cancels it, and a wait that went on would keep the
  /// whole run from ending, without a word of which test it was.
  func waitUntil(
    _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    while await !condition() {
      do {
        try await Task.sleep(for: .milliseconds(2))
      } catch {
        let written = await session.written.count
        let sizes = await session.sizes.count
        Issue.record(
          """
          Still waiting when the test was cancelled: \(feed.place), suspended \(feed.isSuspended), \
          behind \(feed.isBehind), \(feed.fedBytes) bytes fed, \(written) writes, \(sizes) sizes, \
          on screen “\(text)”
          """, sourceLocation: sourceLocation)
        return
      }
    }
  }

  /// A terminal on screen that shows "first", its main loop held before it is fed `unread`, and the
  /// process about to replace the one that wrote it.
  static func replaced(unread: String) async -> (Harness, HeldMain, next: ScriptedSession) {
    let main = HeldMain()
    let session = ScriptedSession(id: TerminalID())
    let feed = TerminalPaneFeed(pane: await pane(session), suspensionDelay: .zero) {
      main.run($0)
    }
    let harness = Harness(session: session, pane: feed.pane, feed: feed)
    feed.show(in: .own)
    await session.print("first\r\n")
    await harness.waitUntil { harness.text.contains("first") }
    main.hold()
    await session.print(unread)
    await harness.waitUntil { main.count == 1 }
    return (harness, main, ScriptedSession(id: session.id))
  }

  func putAway() async {
    feed.show(in: .hidden)
    await waitUntil { feed.isSuspended }
  }
}

@MainActor
@Suite("A pane's output, fed to the terminals of Windows and Linux (#504)", .timeLimit(.minutes(1)))
struct TerminalPaneFeedTests {
  @Test("The history then the live output reach the screen, under the prelude")
  func feeds() async {
    let harness = await Harness.make(prelude: "earlier\r\n", history: "one\r\n")
    await harness.session.print("two")
    await harness.waitUntil { harness.text.contains("two") }
    #expect(harness.text == "earlier\none\ntwo")
  }

  @Test(
    "Brought back after its window was narrowed, a shell's last output is still there (#853)",
    arguments: [ShellResizeHistory.bash, .zsh], [97, 70, 120])
  func narrowedThenRestored(_ shell: ShellResizeHistory, columns: Int) async {
    let session = ScriptedSession(id: TerminalID())
    let pane = await Harness.pane(
      session, prelude: String(decoding: TerminalHistorySizes.marked(shell.history), as: UTF8.self))
    let feed = TerminalPaneFeed(pane: pane, suspensionDelay: .seconds(60)) { work in
      Task { @MainActor in work() }
    }
    let harness = Harness(session: session, pane: pane, feed: feed)
    feed.show(in: .own)
    feed.resize(columns: columns, rows: 24)
    await session.print("\r\nready")
    await harness.waitUntil { harness.text.contains("ready") }
    #expect(harness.text.contains(ShellResizeHistory.output))
    #expect(feed.screen.terminal.cols == columns)
    // The process has the view's size alone: never those its history was fed at.
    await harness.waitUntil { await !session.sizes.isEmpty }
    #expect(await session.sizes.allSatisfy { $0.columns == columns })
  }

  @Test(
    "Shown in a new view, a shell whose window was narrowed keeps its last output (#853)",
    arguments: [ShellResizeHistory.bash, .zsh])
  func narrowedThenShownAgain(_ shell: ShellResizeHistory) async {
    let session = ScriptedSession(id: TerminalID())
    await session.keep(shell.history)
    let pane = await Harness.pane(session)
    let feed = TerminalPaneFeed(pane: pane, suspensionDelay: .seconds(60)) { work in
      Task { @MainActor in work() }
    }
    let harness = Harness(session: session, pane: pane, feed: feed)
    feed.show(in: .own)
    feed.resize(columns: 97, rows: 24)
    await session.print("\r\nready")
    await harness.waitUntil { harness.text.contains("ready") }
    #expect(harness.text.contains(ShellResizeHistory.output))
    #expect(feed.screen.terminal.cols == 97)
    await harness.waitUntil { await !session.sizes.isEmpty }
    #expect(await session.sizes.allSatisfy { $0.columns == 97 })
  }

  @Test(
    "Put away while its window was narrowed, a shell keeps its last output (#853)",
    arguments: [ShellResizeHistory.bash, .zsh])
  func narrowedThenCaughtUp(_ shell: ShellResizeHistory) async {
    let harness = await Harness.make(history: shell.atFirst, suspensionDelay: .zero)
    harness.feed.resize(columns: 97, rows: 24)
    await harness.waitUntil { harness.text.contains(ShellResizeHistory.output) }
    await harness.putAway()
    await harness.session.keep(shell.history)
    harness.feed.show(in: .own)
    await harness.session.print("\r\nready")
    await harness.waitUntil { harness.text.contains("ready") }
    #expect(harness.text.contains(ShellResizeHistory.output))
    #expect(harness.feed.screen.terminal.cols == 97)
  }

  @Test(
    "Narrowed then widened while the window is busy, a shell keeps its last output (#879)",
    arguments: [ShellResizeHistory.bash, .zsh])
  func resizedWhileBusy(_ shell: ShellResizeHistory) async {
    let main = HeldMain()
    let session = ScriptedSession(id: TerminalID())
    let feed = TerminalPaneFeed(
      pane: await Harness.pane(session), suspensionDelay: .seconds(60)
    ) { main.run($0) }
    let harness = Harness(session: session, pane: feed.pane, feed: feed)
    feed.show(in: .own)
    feed.resize(columns: 97, rows: 24)
    await session.print(shell.atFirst)
    await harness.waitUntil { harness.text.contains(ShellResizeHistory.output) }

    // The shell answers the first size before the second, and the main loop takes neither answer
    // until both sizes are the screen's.
    main.hold()
    feed.resize(columns: 70, rows: 24)
    await session.print(shell.narrowed)
    await harness.waitUntil { main.count == 1 }
    feed.resize(columns: 97, rows: 24)
    await session.print(shell.widened + "\r\nready")
    main.release()
    await harness.waitUntil { harness.text.contains("ready") }
    #expect(harness.text.contains(ShellResizeHistory.output))
    #expect(feed.screen.terminal.cols == 97)
  }

  @Test("Resized again and again under a flood, it feeds one turn at a time (#879)")
  func resizedUnderFlood() async {
    let flood = (0..<200_000).map { "line \($0)\r\n" }.joined()
    let main = HeldMain()
    let session = ScriptedSession(id: TerminalID())
    let feed = TerminalPaneFeed(
      pane: await Harness.pane(session), suspensionDelay: .seconds(60)
    ) { main.run($0) }
    let harness = Harness(session: session, pane: feed.pane, feed: feed)
    feed.show(in: .own)
    feed.resize(columns: 97, rows: 24)
    await session.print("first\r\n")
    await harness.waitUntil { harness.text.contains("first") }

    main.hold()
    await session.print(flood)
    await harness.waitUntil { main.count == 1 }
    for columns in 80..<84 { feed.resize(columns: columns, rows: 24) }
    #expect(feed.isBehind)
    // The flood handed over, and one turn to feed it: not one more for each size.
    #expect(main.count == 2)
    main.runHeld()
    #expect(main.count == 1)

    main.release()
    await harness.waitUntil { !feed.isBehind }
    // Every byte once, in order.
    #expect(feed.fedBytes == "first\r\n".utf8.count + flood.utf8.count)
    #expect(harness.text.hasSuffix("line 199998\nline 199999"))
  }

  @Test("Fed before a view measures it, a terminal keeps its last line whole (#853)")
  func fedBeforeItsView() async {
    // Longer than the default width, and the cursor on it.
    let line = (0..<11).map { "column-\(100 + $0)" }.joined()
    let session = ScriptedSession(id: TerminalID())
    await session.keep(
      TerminalHistorySnapshot(
        bytes: Array(line.utf8), droppedByteCount: 0,
        sizes: [TerminalHistorySize(offset: 0, size: TerminalSize(columns: 120, rows: 30))]))
    let pane = await Harness.pane(session)
    let feed = TerminalPaneFeed(pane: pane, suspensionDelay: .seconds(60)) { work in
      Task { @MainActor in work() }
    }
    let harness = Harness(session: session, pane: pane, feed: feed)
    feed.show(in: .own)
    await harness.waitUntil { feed.fedBytes == line.utf8.count && !feed.isCatchingUp }
    feed.resize(columns: 130, rows: 30)
    #expect(harness.text.contains(line))
    #expect(feed.screen.terminal.cols == 130)
  }

  @Test("Shown again with nothing new, a terminal keeps what is under its cursor (#853)")
  func idleAfterItsWindowGrew() async {
    let lines = (0..<40).map { "line \($0)\r\n" }.joined() + "footer\u{1B}[3A"
    let session = ScriptedSession(id: TerminalID())
    await session.keep(
      TerminalHistorySnapshot(
        bytes: Array(lines.utf8), droppedByteCount: 0,
        sizes: [TerminalHistorySize(offset: 0, size: TerminalSize(columns: 80, rows: 24))]))
    let pane = await Harness.pane(session)
    let feed = TerminalPaneFeed(pane: pane, suspensionDelay: .zero) { work in
      Task { @MainActor in work() }
    }
    let harness = Harness(session: session, pane: pane, feed: feed)
    feed.show(in: .own)
    feed.resize(columns: 80, rows: 24)
    await harness.waitUntil { harness.text.contains("footer") && !feed.isCatchingUp }
    feed.resize(columns: 80, rows: 40)
    await harness.putAway()
    feed.show(in: .own)
    await harness.waitUntil { !feed.isSuspended && !feed.isCatchingUp }
    #expect(harness.text.contains("footer"))
    #expect(feed.screen.terminal.rows == 40)
  }

  @Test("What the prelude asks is answered to nobody, what the process asks is")
  func answers() async {
    let harness = await Harness.make(prelude: "\u{1B}[6n", history: "ab\u{1B}[6n")
    await harness.waitUntil { await harness.session.cursorReports > 0 }
    await harness.session.print("done")
    await harness.waitUntil { harness.text.contains("done") }
    #expect(await harness.session.sent == "\u{1B}[1;3R")
    // An answer is not the user's typing (#411).
    #expect(harness.pane.lastKeyboardInputAt == nil)
  }

  @Test("Put away, it answers questions without being fed the rest, then catches up")
  func suspension() async {
    let harness = await Harness.make(suspensionDelay: .zero)
    await harness.session.print("first\r\n")
    await harness.waitUntil { harness.text.contains("first") }
    await harness.putAway()

    // More than a slice.
    let lines = (0..<4_000).map { "\u{1B}[3\($0 % 8)mline \($0)\u{1B}[0m\r\n" }.joined()
    #expect(lines.utf8.count > TerminalPaneFeed.sliceSize)
    await harness.session.print(lines)
    let fed = harness.feed.fedBytes
    try? await Task.sleep(for: .milliseconds(50))
    #expect(harness.feed.fedBytes == fed)

    await harness.session.print("prompt> \u{1B}[6n")
    await harness.waitUntil { await harness.session.cursorReports > 0 }
    #expect(await harness.session.sent.hasSuffix(";9R"))
    #expect(harness.feed.isSuspended)

    await harness.session.print("end")
    harness.feed.show(in: .own)
    await harness.waitUntil { harness.text.contains("prompt> end") }
    #expect(harness.text.contains("line 3999"))
    #expect(await harness.session.cursorReports == 1)
  }

  @Test("Shown again, it says that it catches up only once that has lasted (#820)")
  func catchUpNotice() async {
    let main = HeldMain()
    let session = ScriptedSession(id: TerminalID())
    let feed = TerminalPaneFeed(pane: await Harness.pane(session), suspensionDelay: .zero) {
      main.run($0)
    }
    let harness = Harness(session: session, pane: feed.pane, feed: feed)
    feed.show(in: .own)
    await session.print("first\r\n")
    await harness.waitUntil { harness.text.contains("first") }
    // A terminal shown for the first time starts: it does not catch up.
    #expect(!harness.pane.isCatchingUp)

    await harness.putAway()
    await session.print("second")
    main.hold()
    feed.show(in: .own)
    #expect(!harness.pane.isCatchingUp)
    await harness.waitUntil { harness.pane.isCatchingUp }
    main.release()
    await harness.waitUntil { harness.text.contains("second") }
    await harness.waitUntil { !harness.pane.isCatchingUp }

    // Put away again before it is done, it says nothing any more; shown at once, it says it again.
    await harness.putAway()
    main.hold()
    feed.show(in: .own)
    await harness.waitUntil { harness.pane.isCatchingUp }
    feed.show(in: .hidden)
    #expect(!harness.pane.isCatchingUp)
    feed.show(in: .own)
    await harness.waitUntil { harness.pane.isCatchingUp }
    main.release()
    await harness.waitUntil { !harness.pane.isCatchingUp }
  }

  @Test("Output lost on its way is drawn again from the history, and answered once")
  func dropped() async {
    let harness = await Harness.make(prelude: "above\r\n")
    await harness.session.print("kept\u{1B}[6n\r\n")
    await harness.waitUntil { await harness.session.cursorReports == 1 }
    await harness.session.printDropped("lost\r\n")
    await harness.session.print("after")
    await harness.waitUntil { harness.text.contains("after") }
    #expect(harness.text == "above\nkept\nlost\nafter")
    #expect(await harness.session.cursorReports == 1)
  }

  @Test("A history that let go of output the screen missed starts the screen over")
  func trimmed() async {
    let harness = await Harness.make(suspensionDelay: .zero)
    await harness.session.print("old\r\n")
    await harness.waitUntil { harness.text.contains("old") }
    await harness.putAway()
    await harness.session.print("missed for good\r\nrecent")
    await harness.session.trimHistory(keepingLast: 6)
    harness.feed.show(in: .own)
    await harness.waitUntil { harness.text.contains("recent") }
    #expect(harness.text == "recent")
  }

  @Test("Shown and put away while it is drawn again, the screen ends whole")
  func interruptedRepaint() async {
    let harness = await Harness.make(prelude: "above\r\n", suspensionDelay: .zero)
    await harness.session.print("kept\r\n")
    await harness.waitUntil { harness.text.contains("kept") }
    for round in 0..<5 {
      await harness.session.printDropped("lost \(round)\r\n")
      await harness.putAway()
      harness.feed.show(in: .own)
    }
    await harness.session.print("end")
    await harness.waitUntil { harness.text.contains("end") }
    #expect(
      harness.text
        == (["above", "kept"] + (0..<5).map { "lost \($0)" } + ["end"]).joined(separator: "\n"))
  }

  @Test("A shell started again shows under what the tab showed, once")
  func relaunch() async {
    let harness = await Harness.make(history: "before\r\n")
    await harness.waitUntil { harness.text.contains("before") }
    let next = ScriptedSession(id: harness.pane.terminalID)
    await next.print("again")
    harness.pane.post(prelude: Array("before\r\n-- restarted --\r\n".utf8))
    await harness.pane.adopt(next)
    await harness.waitUntil { harness.text.contains("again") }
    #expect(harness.text == "before\n-- restarted --\nagain")
  }

  @Test("An agent's new pane goes on under what the last one wrote, its unread end included")
  func anotherPane() async {
    let harness = await Harness.make(suspensionDelay: .zero)
    await harness.session.print("first\r\n")
    await harness.waitUntil { harness.text.contains("first") }
    await harness.putAway()
    await harness.session.print("its error\u{1B}[c\r\n")
    let next = ScriptedSession(id: harness.pane.terminalID)
    await next.print("next")
    let pane = await Harness.pane(next)
    harness.feed.adopt(pane)
    // Hidden, it may be put away again before it is fed any of it.
    harness.feed.show(in: .own)
    await harness.waitUntil { harness.text.contains("next") }
    #expect(harness.text == "first\nits error\nnext")
    #expect(await next.sent.isEmpty)
  }

  @Test("Put away before it was fed the last process's end and a notice, it shows both (#835)")
  func endKeptWhilePutAway() async {
    let (harness, main, next) = await Harness.replaced(unread: "its error\r\n")
    let feed = harness.feed
    await next.print("next")
    let pane = await Harness.pane(next)
    pane.post(notice: "-- restarted --\r\n")
    feed.adopt(pane)
    // That output, let go; the last process's end; the next one's history. Handed over, not fed.
    await harness.waitUntil { main.count == 3 }
    main.runHeld()
    #expect(feed.isBehind)
    await harness.putAway()
    #expect(!feed.isBehind)
    #expect(harness.text == "first")

    main.release()
    feed.show(in: .own)
    await harness.waitUntil { harness.text.contains("next") }
    #expect(harness.text == "first\nits error\n-- restarted --\nnext")
  }

  @Test("A question asked while put away is answered under the last process's end (#835)")
  func endFedToAnswer() async {
    let (harness, main, next) = await Harness.replaced(unread: "its error\r\n")
    let feed = harness.feed
    feed.adopt(await Harness.pane(next))
    await harness.putAway()
    main.release()
    await next.print("ready\u{1B}[6n")
    await harness.waitUntil { await next.cursorReports > 0 }
    #expect(feed.isSuspended)
    #expect(harness.text == "first\nits error\nready")

    feed.show(in: .own)
    await next.print(" and on")
    await harness.waitUntil { harness.text.contains("and on") }
    #expect(harness.text == "first\nits error\nready and on")
    #expect(await next.cursorReports == 1)
    #expect(await harness.session.sent.isEmpty)
  }

  @Test("A long end put away between two slices goes on where it stopped (#835)")
  func longEndKeptWhilePutAway() async {
    // More than a turn of the main loop feeds.
    let end = (0..<40_000).map { "line \($0)\r\n" }.joined()
    let (harness, main, next) = await Harness.replaced(unread: end)
    let feed = harness.feed
    await next.print("next")
    feed.adopt(await Harness.pane(next))
    await harness.waitUntil { main.count == 3 }
    main.runHeld()
    let before = feed.fedBytes
    // One turn: some of the end, not all of it.
    main.runHeld()
    #expect(feed.fedBytes > before)
    #expect(feed.fedBytes < before + end.utf8.count)
    await harness.putAway()

    main.release()
    feed.show(in: .own)
    await harness.waitUntil { harness.text.contains("next") }
    // Every byte once.
    #expect(feed.fedBytes == before + end.utf8.count + "next".utf8.count)
    #expect(harness.text.hasSuffix("line 39999\nnext"))
  }

  @Test("Keys and sizes reach the process in order, and only the user's keys count as typing")
  func input() async {
    let harness = await Harness.make()
    harness.feed.resize(columns: 100, rows: 30)
    harness.feed.screen.insert(text: "ls")
    harness.feed.screen.insert(text: "\r")
    await harness.waitUntil { await harness.session.written.count == 2 }
    #expect(await harness.session.sent == "ls\r")
    #expect(await harness.session.sizes.last == TerminalSize(columns: 100, rows: 30))
    #expect(harness.pane.viewportSize == TerminalSize(columns: 100, rows: 30))
    #expect(harness.pane.hasReceivedInput)
    #expect(harness.pane.lastKeyboardInputAt != nil)
  }

  @Test("What the terminal answers of itself is not input the process received (#943)")
  func answersAreNotInput() async {
    let harness = await Harness.make()
    await harness.session.print("\u{1B}[6n")
    await harness.waitUntil { await harness.session.cursorReports > 0 }
    #expect(!harness.pane.hasReceivedInput)
    harness.feed.screen.insert(text: "a")
    await harness.waitUntil { harness.pane.hasReceivedInput }
    #expect(harness.pane.hasReceivedInput)
  }

  @Test("A panel's block sizes the process while it is shown, then gives its size back (#219)")
  func mirror() async {
    let harness = await Harness.make()
    harness.feed.resize(columns: 100, rows: 30)
    harness.feed.focusChanged(true)
    #expect(harness.pane.hasKeyboardFocus)
    harness.feed.show(in: .mirror)
    #expect(!harness.pane.hasKeyboardFocus)
    var escapes = 0
    var shown = ""
    harness.feed.onEscape = { escapes += 1 }
    harness.feed.onScreen = { shown = $0 }
    harness.feed.resize(columns: 80, rows: 12)
    harness.feed.focusChanged(true)
    harness.feed.escapeTyped()
    #expect(!harness.pane.hasKeyboardFocus)
    #expect(escapes == 1)
    #expect(harness.pane.viewportSize == TerminalSize(columns: 100, rows: 30))
    await harness.session.print("1. Yes")
    await harness.waitUntil { shown.contains("1. Yes") }
    harness.feed.show(in: .hidden)
    await harness.waitUntil { await harness.session.sizes.count == 3 }
    #expect(
      await harness.session.sizes == [
        TerminalSize(columns: 100, rows: 30), TerminalSize(columns: 80, rows: 12),
        TerminalSize(columns: 100, rows: 30),
      ])
    #expect(harness.feed.screen.terminal.cols == 100)
  }

  @Test("An agent only shown in a block has its first size again once the block is closed")
  func mirrorOnly() async {
    let harness = await Harness.make(shown: false)
    let first = TerminalSize(
      columns: harness.feed.screen.terminal.cols, rows: harness.feed.screen.terminal.rows)
    harness.feed.show(in: .mirror)
    harness.feed.resize(columns: 70, rows: 9)
    harness.feed.show(in: .hidden)
    await harness.waitUntil { await harness.session.sizes.count == 2 }
    #expect(await harness.session.sizes == [TerminalSize(columns: 70, rows: 9), first])
  }

  @Test("A question answered once is not answered to the feed that replays it")
  func answeredOnce() async {
    let harness = await Harness.make(history: "\u{1B}[6n")
    await harness.waitUntil { await harness.session.cursorReports == 1 }
    harness.feed.close()
    let next = TerminalPaneFeed(pane: harness.pane, suspensionDelay: .seconds(60)) { work in
      Task { @MainActor in work() }
    }
    next.show(in: .own)
    await harness.session.print("back\u{1B}[6n")
    await harness.waitUntil { await harness.session.cursorReports > 1 }
    try? await Task.sleep(for: .milliseconds(20))
    #expect(await harness.session.cursorReports == 2)
  }

  @Test("The keyboard asked for before the terminal is shown is given when it is, once")
  func focusRequests() async {
    let harness = await Harness.make(shown: false)
    var taken = 0
    harness.feed.takeKeyboard = { taken += 1 }
    harness.pane.requestFocus()
    try? await Task.sleep(for: .milliseconds(20))
    #expect(taken == 0)
    harness.feed.show(in: .own)
    #expect(taken == 1)
    harness.feed.show(in: .hidden)
    harness.feed.show(in: .own)
    #expect(taken == 1)
    harness.pane.requestFocus()
    await harness.waitUntil { taken == 2 }
  }

  @Test("A plain click opens a page, and nothing else; the folder a shell names is told")
  func links() async {
    let harness = await Harness.make()
    var opened: [String] = []
    var folders: [String] = []
    harness.pane.onOpenLink = { url, gesture in opened.append("\(url) \(gesture)") }
    harness.pane.onReportedDirectory = { folders.append($0) }
    #expect(harness.feed.openLink("https://example.com", atOnce: false, alternate: false))
    #expect(harness.feed.openLink("other://thing", atOnce: false, alternate: false))
    #expect(opened.count == 1)
    await harness.session.print("\u{1B}]7;file:///tmp/project\u{07}")
    await harness.waitUntil { !folders.isEmpty }
    #expect(folders == ["/tmp/project"])
  }

  @Test(
    "Made taller, then drawn again from the top by a Windows console, its history is kept (#915)",
    arguments: [40, 60])
  func tallerConsole(columns: Int) async {
    let harness = await Harness.make(consoleErasesScreen: true)
    let feed = harness.feed
    feed.resize(columns: 40, rows: 4)
    let written = (1...9).map { "line \($0)" }
    await harness.session.print(written.joined(separator: "\r\n") + "\r\n$")
    await harness.waitUntil { harness.text.hasSuffix("$") }
    feed.resize(columns: columns, rows: 10)
    #expect(harness.text == "line 7\nline 8\nline 9\n$")
    #expect(feed.screen.terminal.buffer.y == 3)
    #expect(feed.screen.terminal.buffer.x == 1)
    // The console's own screen: what it held, then the rows it gained.
    await harness.session.print(
      "\u{1B}[Hline 7\u{1B}[K\r\nline 8\u{1B}[K\r\nline 9\u{1B}[K\r\n$\u{1B}[K"
        + String(repeating: "\r\n\u{1B}[K", count: 6) + "\u{1B}[4;2Hdone")
    await harness.waitUntil { harness.text.contains("done") }
    let kept = String(decoding: feed.screen.terminal.getBufferAsData() as Data, as: UTF8.self)
      .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    #expect(kept == written + ["$done"])
  }

  @Test("A Windows console made taller while its history is read shows the same lines (#915)")
  func tallerConsoleScrolledUp() {
    let screen = TerminalScreen(columns: 40, rows: 4, scrollback: 100)
    screen.feed(Array((1...20).map { "line \($0)" }.joined(separator: "\r\n").utf8)[...])
    screen.scroll(lines: -10)
    let shown = screen.terminal.buffer.yDisp
    screen.resize(columns: 40, rows: 8, growsFromBottom: true)
    #expect(shown == 6)
    #expect(screen.terminal.buffer.yDisp == shown)
  }

  // The Mac's sequence is left as it was (#504).
  #if !os(macOS)
    @Test(
      "A shell put back starts under the history it had, whatever that left the screen in",
      arguments: ["", "\u{1B}[2;3r\u{1B}[4;3H", "\u{1B}[?1049h\u{1B}[Hvim"])
    func restoredHistory(leftIn state: String) {
      let screen = TerminalScreen(columns: 60, rows: 10, scrollback: 100)
      screen.feed(Array("first\r\nsecond\r\nthird\r\n$ ".utf8)[...])
      screen.feed(Array(state.utf8)[...])
      let notice = DrawerRestoration.notice(
        scrollback: [], resumption: .resumed, at: .now, fallback: nil)
      screen.feed((DrawerRestoration.softReset + notice)[...])
      screen.feed(Array("new".utf8)[...])
      let lines = TerminalText.visibleScreen(of: screen.terminal)
        .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      #expect(Array(lines.prefix(4)) == ["first", "second", "third", "$"])
      #expect(lines.last == "new")
    }

    @Test("What was shown above a Windows console, which erases the screen as it starts, is kept")
    func consoleErasesScreen() async {
      let start = "\u{1B}[?25l\u{1B}[2J\u{1B}[m\u{1B}[H"
      let reset = String(decoding: DrawerRestoration.softReset, as: UTF8.self)
      let harness = await Harness.make(
        prelude: start + "first\r\nold" + reset + "\r\nresumed\r\n" + start + "second" + reset
          + "\r\nresumed again\r\n",
        history: start + "new", consoleErasesScreen: true)
      await harness.waitUntil { harness.text == "new" }
      let kept: Data = harness.feed.screen.terminal.getBufferAsData()
      let lines = String(decoding: kept, as: UTF8.self).split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      #expect(lines == ["first", "old", "resumed", "second", "resumed again", "new"])
    }

    @Test("Above a Windows console wider than the one before it, folded lines are kept (#853)")
    func widerConsole() async {
      let start = "\u{1B}[?25l\u{1B}[2J\u{1B}[m\u{1B}[H"
      let folded = (1...6).map { "\($0)" + String(repeating: "x", count: 89) }
      let session = ScriptedSession(id: TerminalID())
      await session.keep(
        TerminalHistorySnapshot(
          bytes: Array((start + "new").utf8), droppedByteCount: 0,
          sizes: [TerminalHistorySize(offset: 0, size: ShellResizeHistory.wide)]))
      let above = TerminalHistorySnapshot(
        bytes: Array((start + folded.joined(separator: "\r\n")).utf8), droppedByteCount: 0,
        sizes: [
          TerminalHistorySize(offset: 0, size: TerminalSize(columns: 40, rows: 10))
        ])
      let pane = await Harness.pane(
        session,
        prelude: String(decoding: TerminalHistorySizes.marked(above), as: UTF8.self)
          + String(decoding: DrawerRestoration.softReset, as: UTF8.self) + "\r\nresumed\r\n")
      let feed = TerminalPaneFeed(
        pane: pane, suspensionDelay: .seconds(60), consoleErasesScreen: true
      ) { work in
        Task { @MainActor in work() }
      }
      let harness = Harness(session: session, pane: pane, feed: feed)
      feed.show(in: .own)
      feed.resize(columns: 97, rows: 24)
      await harness.waitUntil { harness.text == "new" }
      let kept = String(decoding: feed.screen.terminal.getBufferAsData() as Data, as: UTF8.self)
      for line in folded + ["resumed"] {
        #expect(kept.contains(line))
      }
    }
  #endif
}
