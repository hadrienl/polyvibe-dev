import AppKit
import Foundation
import SwiftTerm
import SwiftUI
import Testing
import VibeApplication
import VibeDomain
import VibePresentation

@testable import VibeTerminalUI

/// A process that writes what the test says, keeps it all in its history, and records what the
/// terminal answers.
private actor ScriptedSession: TerminalSession {
  nonisolated let id: TerminalID
  private var printed: [UInt8] = []
  /// How many bytes of `printed` the history has let go of.
  private var trimmed = 0
  private var historySizes: [TerminalHistorySize] = []
  private var subscribers: [UUID: AsyncStream<TerminalEvent>.Continuation] = [:]
  /// The pane's watch of the state, which reads no bytes and is told nothing here.
  private var stateReaders: [AsyncStream<TerminalEvent>.Continuation] = []
  /// Everything the view sent back, write by write.
  private(set) var written: [[UInt8]] = []

  init(id: TerminalID) {
    self.id = id
  }

  func attach() -> TerminalAttachment {
    let (events, continuation) = AsyncStream<TerminalEvent>.makeStream()
    let subscriberID = UUID()
    subscribers[subscriberID] = continuation
    continuation.onTermination = { _ in Task { await self.remove(subscriberID) } }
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

  private func remove(_ subscriberID: UUID) {
    subscribers[subscriberID] = nil
  }

  /// How many readers of the bytes are attached.
  var readerCount: Int { subscribers.count }

  func print(_ text: String) {
    let bytes = [UInt8](text.utf8)
    printed += bytes
    for continuation in subscribers.values {
      continuation.yield(.output(bytes))
    }
  }

  /// The answers the terminal sent that report the cursor's position.
  /// Output that never reaches the readers, whose streams say they dropped it — as a bounded stream
  /// does when its reader falls behind.
  func printDropped(_ text: String) {
    let bytes = [UInt8](text.utf8)
    printed += bytes
    for continuation in subscribers.values {
      continuation.yield(.outputDropped(byteCount: bytes.count))
    }
  }

  /// The history lets go of all but its last `count` bytes.
  func trimHistory(keepingLast count: Int) {
    trimmed = max(trimmed, printed.count - count)
  }

  var cursorReports: Int {
    written.map { String(decoding: $0, as: UTF8.self) }.filter { $0.hasSuffix("R") }.count
  }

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
  func resize(to size: TerminalSize) {}
  func stop(gracePeriod: Duration) {}
  func kill() {}
}

private actor NoSupervisor: TerminalSupervisor {
  func start(_ spec: TerminalSpec, for id: TerminalID) throws -> any TerminalSession {
    throw TerminalError.spawnFailed(code: 1)
  }
  func session(for id: TerminalID) -> (any TerminalSession)? { nil }
  func stop(id: TerminalID, gracePeriod: Duration) {}
  func stopAll(gracePeriod: Duration) {}
}

@MainActor
private struct Harness {
  let session: ScriptedSession
  let pane: TerminalPaneModel
  let coordinator: TerminalSurfaceCoordinator
  let view: TerminalView

  static func make(
    view: TerminalView = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400)),
    prelude: [UInt8] = []
  ) async -> Harness {
    let id = TerminalID()
    let session = ScriptedSession(id: id)
    let pane = TerminalPaneModel(
      terminalID: id, supervisor: NoSupervisor(), spec: nil, viewportTimeout: .zero)
    if !prelude.isEmpty { pane.post(prelude: prelude) }
    // The pane sends the view's answers to the process, as it does to a real one.
    await pane.adopt(session)
    let coordinator = TerminalSurfaceCoordinator(pane: pane, suspensionDelay: .zero)
    // Never put in a window, never shown.
    view.terminalDelegate = coordinator
    coordinator.bind(to: view)
    coordinator.attachIfNeeded(to: session)
    return Harness(session: session, pane: pane, coordinator: coordinator, view: view)
  }

  var screen: String {
    let terminal = view.getTerminal()
    return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString() }
      .joined(separator: "\n")
  }

  /// The rows of the screen and of its scrollback, top to bottom.
  var allLines: [String] {
    let terminal = view.getTerminal()
    let top = terminal.buffer.totalLinesTrimmed
    var lines: [String] = []
    while let line = terminal.getScrollInvariantLine(row: top + lines.count) {
      // Without the cells nothing was written in, which are not spaces.
      lines.append(line.translateToString(trimRight: true))
    }
    return lines
  }

  func waitForScreen(containing text: String) async {
    // Ends with the test, whose time limit cancels it: the run would never end otherwise.
    while !screen.contains(text), !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  func putAway() async {
    coordinator.followActivation(false, in: view)
    while !coordinator.isSuspended { try? await Task.sleep(for: .milliseconds(5)) }
    // Only the sentinel reads the bytes now.
    while await session.readerCount != 1 { try? await Task.sleep(for: .milliseconds(5)) }
  }
}

@MainActor
@Suite("A terminal put away is not fed, and catches up when shown (#248)", .timeLimit(.minutes(1)))
struct TerminalSuspensionTests {
  @Test("Hidden, written to, then shown: the screen is the one a view fed all along would show")
  func catchesUpToTheSameScreen() async {
    let harness = await Harness.make()
    await harness.session.print("first line\r\n")
    await harness.waitForScreen(containing: "first line")

    await harness.putAway()
    var written = "first line\r\n"
    // Well past one slice of catch-up.
    for index in 0..<4_000 {
      let line = "\u{1B}[3\(index % 8)mline \(index)\u{1B}[0m\r\n"
      written += line
      await harness.session.print(line)
    }
    await harness.session.print("\u{1B}[2;5Hover")
    written += "\u{1B}[2;5Hover"
    #expect(!harness.screen.contains("line 3999"))

    harness.coordinator.followActivation(true, in: harness.view)
    await harness.waitForScreen(containing: "line 3999")
    while !harness.screen.contains("over") { try? await Task.sleep(for: .milliseconds(5)) }

    let reference = TerminalView(frame: harness.view.frame)
    reference.feed(byteArray: Array(written.utf8)[...])
    let referenceScreen = (0..<reference.getTerminal().rows)
      .compactMap { reference.getTerminal().getLine(row: $0)?.translateToString() }
      .joined(separator: "\n")
    #expect(harness.screen == referenceScreen)
    let cursor = harness.view.getTerminal().getCursorLocation()
    let referenceCursor = reference.getTerminal().getCursorLocation()
    #expect(cursor.x == referenceCursor.x)
    #expect(cursor.y == referenceCursor.y)
    #expect(!harness.coordinator.isSuspended)
    #expect(written.utf8.count > TerminalSurfaceCoordinator.catchUpSliceSize)
    // Drawn again, and the pane no longer says it is catching up.
    #expect(harness.view.alphaValue == 1)
    #expect(!harness.pane.isCatchingUp)
  }

  /// What bash wrote as its terminal went from 97 columns to 70 and back: up to its last prompt at
  /// 97, and all of it.
  private static var narrowedShell: (atFirst: String, history: TerminalHistorySnapshot) {
    let prompt = "user@machine:~/Documents/a-long-folder-name/another-long-folder-name-xy $ "
    let atFirst = "\(prompt)echo $((42))\r\nPOLYVIBE-42\r\n\(prompt)"
    let narrowed = "\r\u{1B}[K\(prompt.dropLast(3))\ry $ "
    let start = atFirst.utf8.count
    let sizes = [(0, 97), (start, 70), (start + narrowed.utf8.count, 97)]
    let history = TerminalHistorySnapshot(
      bytes: Array((atFirst + narrowed + "\r\u{1B}[K\u{1B}[A\(prompt)").utf8), droppedByteCount: 0,
      sizes: sizes.map {
        TerminalHistorySize(offset: $0.0, size: TerminalSize(columns: $0.1, rows: 24))
      })
    return (atFirst, history)
  }

  @Test("Put away while its window was narrowed, a shell keeps its last output (#853)")
  func narrowedThenCaughtUp() async {
    let (atFirst, history) = Self.narrowedShell
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    let (columns, rows) = (view.getTerminal().cols, view.getTerminal().rows)
    let harness = await Harness.make(view: view)
    await harness.session.print(atFirst)
    await harness.waitForScreen(containing: "POLYVIBE-42")
    await harness.putAway()
    await harness.session.keep(history)
    harness.coordinator.followActivation(true, in: view)
    await harness.session.print("\r\nready")
    await harness.waitForScreen(containing: "ready")
    #expect(harness.screen.contains("POLYVIBE-42"))
    #expect(view.getTerminal().cols == columns)
    #expect(view.getTerminal().rows == rows)
  }

  @Test("A history of many sizes is fed in slices, and the view has its own size after it (#853)")
  func manySizes() async {
    let count = 4 * TerminalSurfaceCoordinator.partsAtOnce
    let lines = (0..<count).map { "line \($0)\r\n" }
    var offset = 0
    let history = TerminalHistorySnapshot(
      bytes: Array(lines.joined().utf8), droppedByteCount: 0,
      sizes: lines.enumerated().map { index, line in
        defer { offset += line.utf8.count }
        return TerminalHistorySize(
          offset: offset, size: TerminalSize(columns: 60 + index, rows: 24))
      })
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    let (columns, rows) = (view.getTerminal().cols, view.getTerminal().rows)
    let harness = await Harness.make(view: view, prelude: TerminalHistorySizes.marked(history))
    await harness.session.print("ready")
    await harness.waitForScreen(containing: "ready")
    let shown = harness.allLines
    for index in 0..<count {
      #expect(shown.count { $0 == "line \(index)" } == 1)
    }
    #expect(view.getTerminal().cols == columns)
    #expect(view.getTerminal().rows == rows)
    #expect(view.alphaValue == 1)
  }

  @Test("Brought back after its window was narrowed, a shell's last output is still there (#853)")
  func narrowedThenRestored() async {
    let (_, history) = Self.narrowedShell
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    let (columns, rows) = (view.getTerminal().cols, view.getTerminal().rows)
    let harness = await Harness.make(view: view, prelude: TerminalHistorySizes.marked(history))
    await harness.session.print("\r\nready")
    await harness.waitForScreen(containing: "ready")
    #expect(harness.screen.contains("POLYVIBE-42"))
    #expect(view.getTerminal().cols == columns)
    #expect(view.getTerminal().rows == rows)
  }

  @Test("Fed before its view is laid out, a history keeps its last line whole (#853)")
  func fedBeforeLayout() async {
    // Longer than the 80 columns SwiftTerm has until the view is laid out, and the cursor on it.
    let line = (0..<11).map { "column-\(100 + $0)" }.joined()
    let history = TerminalHistorySnapshot(
      bytes: Array(line.utf8), droppedByteCount: 0,
      sizes: [TerminalHistorySize(offset: 0, size: TerminalSize(columns: 120, rows: 30))])
    let view = TerminalView(frame: .zero)
    let harness = await Harness.make(view: view, prelude: TerminalHistorySizes.marked(history))
    await harness.waitForScreen(containing: "column-100")
    view.setFrameSize(NSSize(width: 1_200, height: 400))
    #expect(view.getTerminal().cols > line.count)
    #expect(harness.allLines.joined().contains(line))
  }

  @Test("A history of a size no terminal can have leaves the view its own (#853)")
  func tooNarrow() async {
    let history = TerminalHistorySnapshot(
      bytes: Array("ab".utf8), droppedByteCount: 0,
      sizes: [TerminalHistorySize(offset: 0, size: TerminalSize(columns: 1, rows: 24))])
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    let (columns, rows) = (view.getTerminal().cols, view.getTerminal().rows)
    let harness = await Harness.make(view: view, prelude: TerminalHistorySizes.marked(history))
    await harness.session.print("\r\nready")
    await harness.waitForScreen(containing: "ready")
    #expect(view.getTerminal().cols == columns)
    #expect(view.getTerminal().rows == rows)
  }

  @Test("Fed while hidden, a view still takes the size it was waiting for (#853)")
  func fedWhileASizeIsHeldBack() async {
    let view = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    view.settleDelay = .seconds(3_600)
    view.isHidden = true
    let next = NSSize(width: 600, height: 400)
    view.setFrameSize(next)
    let harness = await Harness.make(
      view: view, prelude: TerminalHistorySizes.marked(Self.narrowedShell.history))
    await harness.session.print("\r\nready")
    await harness.waitForScreen(containing: "ready")
    #expect(view.deferredSize == next)
    let columns = view.getTerminal().cols
    view.isHidden = false
    #expect(view.frame.size == next)
    #expect(view.getTerminal().cols < columns)
  }

  @Test("Laid out during a long history at the size it is fed at, a view keeps that size (#853)")
  func laidOutWhileFed() async {
    let next = NSSize(width: 600, height: 400)
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    let reference = TerminalView(frame: NSRect(origin: .zero, size: next)).getTerminal()
    let (columns, rows) = (view.getTerminal().cols, view.getTerminal().rows)
    let fed = TerminalSize(columns: reference.cols, rows: reference.rows)
    // More parts than are fed at once: the test has its turn between two.
    let count = 2 * TerminalSurfaceCoordinator.partsAtOnce
    let part = String(repeating: "a line of a long history\r\n", count: 100)
    let end = count * part.utf8.count
    let own = TerminalSize(columns: columns, rows: rows)
    let history = TerminalHistorySnapshot(
      bytes: Array((String(repeating: part, count: count) + "end\r\n").utf8),
      droppedByteCount: 0,
      sizes: (0..<count).map { TerminalHistorySize(offset: $0 * part.utf8.count, size: fed) }
        + [TerminalHistorySize(offset: end, size: own)])
    let harness = await Harness.make(view: view, prelude: TerminalHistorySizes.marked(history))
    while view.getTerminal().cols != fed.columns, !Task.isCancelled { await Task.yield() }
    #expect(harness.view.alphaValue == 0, "Laid out once the history was fed, not during it.")
    view.setFrameSize(next)
    await harness.session.print("ready")
    await harness.waitForScreen(containing: "ready")
    #expect(view.getTerminal().cols == fed.columns)
    #expect(view.getTerminal().rows == fed.rows)
  }

  @Test("Shown by SwiftUI, a terminal has its size before its history is fed (#853)")
  func hostedSurface() async throws {
    let (_, history) = Self.narrowedShell
    let id = TerminalID()
    let session = ScriptedSession(id: id)
    await session.keep(history)
    let pane = TerminalPaneModel(
      terminalID: id, supervisor: NoSupervisor(), spec: nil, viewportTimeout: .zero)
    await pane.adopt(session)
    let host = NSHostingView(rootView: TerminalSurface(pane: pane, session: session))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let view = try #require(Self.terminalView(in: host))
    var screen: String {
      let terminal = view.getTerminal()
      return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString() }
        .joined(separator: "\n")
    }
    await session.print("\r\nready")
    while !screen.contains("ready") { try? await Task.sleep(for: .milliseconds(5)) }
    // Erased if the view had no size when it was fed: its history's sizes are not followed then.
    #expect(screen.contains("POLYVIBE-42"))
  }

  private static func terminalView(in view: NSView) -> TerminalView? {
    if let view = view as? TerminalView { return view }
    return view.subviews.lazy.compactMap { terminalView(in: $0) }.first
  }

  @Test("A question asked of a suspended terminal is answered without showing it")
  func sentinelAnswersWhileSuspended() async {
    let harness = await Harness.make()
    await harness.putAway()

    await harness.session.print("prompt> \u{1B}[6n")
    while await harness.session.cursorReports < 1 { try? await Task.sleep(for: .milliseconds(5)) }

    let answer = String(decoding: await harness.session.written.last ?? [], as: UTF8.self)
    // Row 1, column 9: after the eight characters of the prompt.
    #expect(answer == "\u{1B}[1;9R")
    #expect(harness.coordinator.sentinelWakeCount >= 1)
    #expect(harness.coordinator.isSuspended)
    #expect(harness.view.isHidden)
  }

  @Test("A question the view already answered is not answered again when it catches up")
  func caughtUpBytesAreNotAnsweredTwice() async {
    let harness = await Harness.make()
    await harness.session.print("\u{1B}[6n")
    while await harness.session.cursorReports < 1 { try? await Task.sleep(for: .milliseconds(5)) }

    await harness.putAway()
    await harness.session.print("quiet output\r\n")
    harness.coordinator.followActivation(true, in: harness.view)
    await harness.waitForScreen(containing: "quiet output")
    // A new question after the catch-up is answered once.
    await harness.session.print("\u{1B}[6n")
    while await harness.session.cursorReports < 2 { try? await Task.sleep(for: .milliseconds(5)) }

    #expect(await harness.session.cursorReports == 2)
  }

  @Test("A process relaunched while its view was suspended still shows how the old one ended")
  func relaunchShowsTheEndOfTheSuspendedProcess() async {
    let harness = await Harness.make()
    await harness.session.print("working\r\n")
    await harness.waitForScreen(containing: "working")
    await harness.putAway()
    await harness.session.print("bye from the old one\r\n")

    // A relaunch builds a new pane for the new process, under the same view.
    let next = ScriptedSession(id: harness.session.id)
    let pane = TerminalPaneModel(
      terminalID: next.id, supervisor: NoSupervisor(), spec: nil, viewportTimeout: .zero)
    await pane.adopt(next)
    harness.coordinator.adopt(pane: pane)
    harness.coordinator.attachIfNeeded(to: next)
    harness.coordinator.followActivation(true, in: harness.view)
    await next.print("new process\r\n")
    await harness.waitForScreen(containing: "new process")

    let lines = harness.allLines
    let bye = lines.firstIndex { $0.contains("bye from the old one") }
    let new = lines.firstIndex { $0.contains("new process") }
    #expect(bye != nil)
    if let bye, let new { #expect(bye < new) }
  }

  @Test("Output the history let go of during a suspension starts the screen over")
  func trimmedHistoryRepaintsTheScreen() async {
    let harness = await Harness.make()
    await harness.session.print("stale screen\r\n")
    await harness.waitForScreen(containing: "stale screen")
    await harness.putAway()

    var kept = ""
    for index in 0..<200 { await harness.session.print("lost \(index)\r\n") }
    for index in 0..<5 {
      let line = "kept \(index)\r\n"
      kept += line
      await harness.session.print(line)
    }
    await harness.session.trimHistory(keepingLast: kept.utf8.count)
    harness.coordinator.followActivation(true, in: harness.view)
    await harness.waitForScreen(containing: "kept 4")

    let reference = TerminalView(frame: harness.view.frame)
    reference.feed(byteArray: Array(kept.utf8)[...])
    let referenceScreen = (0..<reference.getTerminal().rows)
      .compactMap { reference.getTerminal().getLine(row: $0)?.translateToString() }
      .joined(separator: "\n")
    #expect(harness.screen == referenceScreen)
    #expect(!harness.allLines.contains { $0.contains("stale screen") })
  }

  @Test("Output the live feed dropped is drawn again from the history, and not answered twice")
  func droppedOutputIsRepainted() async {
    let harness = await Harness.make()
    await harness.session.print("one \u{1B}[6n\r\n")
    while await harness.session.cursorReports < 1 { try? await Task.sleep(for: .milliseconds(5)) }

    await harness.session.printDropped("two\r\n")
    await harness.session.print("three\r\n")
    await harness.waitForScreen(containing: "three")
    await harness.waitForScreen(containing: "two")

    #expect(await harness.session.cursorReports == 1)
  }

  @Test("A view shown again before its delay is never suspended")
  func quickLookAwayKeepsFeeding() async {
    let id = TerminalID()
    let session = ScriptedSession(id: id)
    let pane = TerminalPaneModel(
      terminalID: id, supervisor: NoSupervisor(), spec: nil, viewportTimeout: .zero)
    let coordinator = TerminalSurfaceCoordinator(pane: pane, suspensionDelay: .seconds(3_600))
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    coordinator.bind(to: view)
    coordinator.attachIfNeeded(to: session)

    coordinator.followActivation(false, in: view)
    await session.print("still fed\r\n")
    while !(0..<view.getTerminal().rows).contains(where: {
      view.getTerminal().getLine(row: $0)?.translateToString().contains("still fed") ?? false
    }) {
      try? await Task.sleep(for: .milliseconds(5))
    }
    coordinator.followActivation(true, in: view)

    #expect(!coordinator.isSuspended)
  }
}

@MainActor
@Suite(
  "What the terminal answers of itself is not the user's typing (#417)", .timeLimit(.minutes(1)))
struct TerminalAnswerTests {
  @Test("The answer to a question reaches the process, but is not noted as typed")
  func answerIsNotTyping() async {
    let harness = await Harness.make(
      view: AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400)))
    var typed = 0
    harness.pane.onKeyboardInput = { typed += 1 }
    await harness.session.print("prompt> \u{1B}[6n")
    while await harness.session.cursorReports < 1 { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(typed == 0)
    #expect(harness.pane.lastKeyboardInputAt == nil)

    // A key the user types is.
    harness.view.send(data: Array("y".utf8)[...])
    while await harness.session.written.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(typed == 1)
  }
}
