import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeTerminal

/// What each subscriber of a terminal is served (#248): the view reads the bytes, the exit watch
/// and the pane's status read the state, the activity tracker reads pulses.
@Suite("What each subscriber of a terminal is served")
struct TerminalSubscribersTests {
  private static let empty = TerminalHistorySnapshot(bytes: [], droppedByteCount: 0)
  private let start = ContinuousClock.now

  private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
    start + .milliseconds(milliseconds)
  }

  @Test("A pulse goes out on the first output, then at most once per interval")
  func pulseGateSpacesPulsesOut() {
    var gate = PulseGate(interval: .milliseconds(250))

    #expect(gate.output(at: at(0)) == .emit)
    #expect(gate.output(at: at(10)) == .schedule(at: at(250)))
    #expect(gate.output(at: at(100)) == .covered)
    #expect(gate.output(at: at(240)) == .covered)
    gate.scheduledPulseFired(at: at(250))
    #expect(gate.output(at: at(300)) == .schedule(at: at(500)))
    gate.scheduledPulseFired(at: at(500))
    #expect(gate.output(at: at(900)) == .emit)
  }

  @Test("The last output of a burst is always followed by a pulse")
  func pulseGateNeverLeavesABurstUnannounced() {
    var gate = PulseGate(interval: .milliseconds(250))
    var pulses = 0
    var planned: ContinuousClock.Instant?

    // A burst of output every 5 ms for a second: pulses at the start, then every interval, and
    // one planned for after the last block.
    for tick in stride(from: 0, through: 1_000, by: 5) {
      if let deadline = planned, deadline <= at(tick) {
        gate.scheduledPulseFired(at: deadline)
        pulses += 1
        planned = nil
      }
      switch gate.output(at: at(tick)) {
      case .emit: pulses += 1
      case .schedule(let deadline): planned = deadline
      case .covered: break
      }
    }

    #expect(planned != nil)
    #expect(pulses == 5)
  }

  @Test("A subscriber of the state is never handed output")
  func stateSubscriberReadsNoOutput() async {
    let subscribers = TerminalSubscribers(schedule: { _, _ in })
    let state = subscribers.attach(.state, state: .starting, history: Self.empty, hasEnded: false)
      .events
    let everything = subscribers.attach(
      .everything, state: .starting, history: Self.empty, hasEnded: false
    ).events

    for _ in 0..<1_000 {
      subscribers.output([UInt8]("x".utf8))
    }
    subscribers.stateChanged(.exited(code: 0))
    subscribers.finishAll()

    var stateEvents: [TerminalEvent] = []
    for await event in state { stateEvents.append(event) }
    var outputs = 0
    for await event in everything {
      if case .output = event { outputs += 1 }
    }
    #expect(stateEvents == [.stateChanged(.exited(code: 0))])
    // The view's own stream is bounded, and says what it lost rather than growing.
    #expect(outputs > 0)
  }

  @Test("A subscriber of pulses is told of output without its bytes")
  func pulseSubscriberReadsPulses() async {
    let subscribers = TerminalSubscribers(schedule: { _, _ in })
    let pulses = subscribers.attach(
      .pulses(every: .milliseconds(250)), state: .starting, history: Self.empty, hasEnded: false
    ).events

    #expect(subscribers.output([1, 2, 3], at: at(0)).isEmpty)
    let planned = subscribers.output([4], at: at(10))
    #expect(planned.count == 1)
    #expect(planned.first?.deadline == at(250))
    #expect(subscribers.output([5], at: at(20)).isEmpty)
    if let id = planned.first?.subscriberID { subscribers.deliverPulse(to: id, at: at(250)) }
    subscribers.finishAll()

    var events: [TerminalEvent] = []
    for await event in pulses { events.append(event) }
    #expect(events == [.outputPulse, .outputPulse])
  }

  @Test("The last output is noted as it arrives")
  func notesTheLastOutput() {
    let subscribers = TerminalSubscribers(schedule: { _, _ in })
    #expect(subscribers.lastOutputAt == nil)
    subscribers.output([1], at: at(40))
    #expect(subscribers.lastOutputAt == at(40))
  }

  @Test("When a synchronized update last began is noted, a begin split across two blocks too")
  func notesSynchronizedUpdateBegins() {
    let subscribers = TerminalSubscribers(schedule: { _, _ in })
    subscribers.output([UInt8]("text\u{1B}[?2026lmore\u{1B}[?2004h".utf8), at: at(0))
    #expect(subscribers.synchronizedUpdateBeganAt == nil)
    subscribers.output([UInt8]("\u{1B}[?2026hframe".utf8), at: at(10))
    #expect(subscribers.synchronizedUpdateBeganAt == at(10))
    subscribers.output([UInt8]("frame\u{1B}[?1049;20".utf8), at: at(20))
    #expect(subscribers.synchronizedUpdateBeganAt == at(10))
    subscribers.output([UInt8]("26h".utf8), at: at(30))
    #expect(subscribers.synchronizedUpdateBeganAt == at(30))
    subscribers.output([UInt8]("\u{1B}[?2026l\u{1B}".utf8), at: at(40))
    subscribers.output([UInt8]("[?2026$p".utf8), at: at(50))
    #expect(subscribers.synchronizedUpdateBeganAt == at(30))
  }

  @Test("Output a loss notice evicts is told too, with the next notice (#367)")
  func noticeEvictionIsCounted() async {
    let subscribers = TerminalSubscribers(schedule: { _, _ in })
    let view = subscribers.attach(
      .everything, state: .starting, history: Self.empty, hasEnded: false
    ).events
    var reader = view.makeAsyncIterator()
    var emitted = 0
    var seen = 0
    func emit(_ count: Int) {
      subscribers.output([UInt8](repeating: 0x61, count: count))
      emitted += count
    }
    func read(_ events: Int) async {
      for _ in 0..<events {
        switch await reader.next() {
        case .output(let bytes): seen += bytes.count
        case .outputDropped(let count): seen += count
        default: break
        }
      }
    }

    // A reader that does not read: its stream fills, then each block evicts the oldest, and each
    // notice of that eviction evicts the next one.
    for index in 0..<520 { emit(index % 7 + 1) }
    await read(512)
    // Read up, it is handed the next block, and the loss its last notice caused.
    emit(3)
    subscribers.finishAll()
    while let event = await reader.next() {
      switch event {
      case .output(let bytes): seen += bytes.count
      case .outputDropped(let count): seen += count
      default: break
      }
    }

    #expect(seen == emitted)
  }

  @Test("A stand-in's stream is relayed with only what the interest reads")
  func relayKeepsWhatTheInterestReads() {
    #expect(TerminalEventInterest.state.translating(.output([1])) == nil)
    #expect(
      TerminalEventInterest.state.translating(.stateChanged(.starting)) == .stateChanged(.starting))
    #expect(
      TerminalEventInterest.pulses(every: .seconds(1)).translating(.output([1])) == .outputPulse)
    #expect(
      TerminalEventInterest.pulses(every: .seconds(1)).translating(
        .historyTruncated(droppedByteCount: 3)) == nil)
    #expect(TerminalEventInterest.everything.translating(.output([1])) == .output([1]))
  }
}

@Suite("Where a history stands in the stream of output")
struct TerminalHistoryOffsetTests {
  @Test("A history that kept everything starts the stream")
  func fullHistoryStartsAtZero() {
    var history = TerminalHistory(limits: .default)
    history.append([UInt8]("hello ".utf8))
    history.append([UInt8]("world".utf8))

    #expect(history.snapshot.startOffset == 0)
    #expect(history.snapshot.endOffset == 11)
  }

  @Test("Trimmed by bytes, by lines and compacted, the offsets still count every byte")
  func offsetsSurviveTrimming() {
    var history = TerminalHistory(
      limits: TerminalScrollbackLimits(maximumLineCount: 20, maximumByteCount: 256))
    var total = 0
    for index in 0..<2_000 {
      let block = [UInt8]("line \(index)\n".utf8)
      total += block.count
      history.append(block)
      let snapshot = history.snapshot
      #expect(snapshot.endOffset == total)
      #expect(snapshot.startOffset == total - snapshot.bytes.count)
    }
    #expect(history.snapshot.startOffset > 0)
  }

  @Test("Output delivered before the history followed the stream counts as passed (#367)")
  func skippedOutputMovesTheOffsets() {
    var history = TerminalHistory(limits: .default)
    history.append([1, 2, 3])
    history.noteSkipped(1_000)
    let snapshot = history.snapshot
    #expect(snapshot.startOffset == 1_000)
    #expect(snapshot.endOffset == 1_003)
    #expect(snapshot.droppedByteCount == snapshot.startOffset)
  }

  @Test("Bytes lost before they reached the history move no offset")
  func droppedElsewhereMovesNothing() {
    var history = TerminalHistory(limits: .default)
    history.append([1, 2, 3])
    history.noteDropped(1_000)
    #expect(history.snapshot.endOffset == 3)
  }
}

@Suite("A terminal serves each subscriber what it reads")
struct TerminalSessionInterestTests {
  @Test("The exit watch of a talkative process is only told how it ended")
  func stateSubscriberOfARealProcess() async throws {
    #if os(Windows)
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec("1..200 | ForEach-Object { \"line-$_\" }"))
    #else
      let session = try TerminalTestSupport.makeSession(
        script: "for i in $(seq 1 200); do echo line-$i; done")
    #endif

    let attachment = await session.attach(.state)
    var events: [TerminalEvent] = []
    for await event in attachment.events { events.append(event) }

    #expect(events.allSatisfy { if case .stateChanged = $0 { true } else { false } })
    #expect(events.last == .stateChanged(.exited(code: 0)))
    let historyCount = await session.history().bytes.count
    #expect(historyCount > 0)
    #expect(await session.lastOutputAt() != nil)
    let history = await session.history()
    #expect(history.endOffset == history.bytes.count + history.startOffset)
  }

  @Test("A subscriber of pulses hears of output, and of its last block")
  func pulseSubscriberOfARealProcess() async throws {
    // The last block is written only once the first pulse was heard, so the pulse that finds it
    // can only be one that followed it — the one a burst always ends with.
    #if os(Windows)
      // A console's Enter is a carriage return (#501).
      let enter = "\r"
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          "$null = Read-Host; 'line-1'; $null = Read-Host; 2..50 | ForEach-Object { \"line-$_\" }; "
            + "$null = Read-Host"))
    #else
      let enter = "\n"
      let session = try TerminalTestSupport.makeSession(
        script:
          "read go; echo line-1; read more; for i in $(seq 2 50); do echo line-$i; done; read end")
    #endif
    let attachment = await session.attach(.pulses(every: .milliseconds(50)))

    await session.write("go" + enter)
    var pulses = 0
    var sawTheEnd = false
    for await event in attachment.events {
      if case .output = event { Issue.record("A subscriber of pulses was handed bytes") }
      guard event == .outputPulse else { continue }
      pulses += 1
      let text = String(decoding: await session.history().bytes, as: UTF8.self)
      if pulses == 1 {
        #expect(!text.contains("line-50"))
        await session.write("more" + enter)
      } else if text.contains("line-50") {
        // Waits for the pulse that follows the last line rather than for a duration.
        sawTheEnd = true
        break
      }
    }
    #expect(sawTheEnd)
    await session.stop(gracePeriod: .seconds(2))
  }
}
