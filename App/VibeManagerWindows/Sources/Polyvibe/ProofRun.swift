import Foundation

/// The measuring mode of the proof window (#491). When it is asked for, the window measures its own
/// start, scrolls through its 1,000 messages and resizes itself, writes what it measured as JSON,
/// then quits; a CI job runs it so. Otherwise it only keeps the native objects it is handed.
///
/// What it measures, and how:
/// - **Start:** from the process's creation, as the system recorded it, and from `main`, to the
///   first frame the window drew.
/// - **Scrolling:** the messages' scroll view moved by program from top to bottom and back, a step
///   every 1/60 s, while every frame the system draws is timed. Frames are counted when drawn
///   (GTK's `after-paint`, WinUI's `Rendered`): a window with nothing to draw counts none.
/// - **Resizing:** the window asked for a size, then the time until it has it, and how long the
///   main thread was held meanwhile.
/// - **Main thread:** every step is handed to the main thread from another one; the wait before it
///   runs says how long the main thread was busy laying out and drawing.
@MainActor
final class ProofRun {
  static let shared = ProofRun()

  /// Where to write the measures: `--measure <file>`, or `POLYVIBE_PROOF_MEASURE`.
  let outputPath: String? = {
    let arguments = CommandLine.arguments
    if let index = arguments.firstIndex(of: "--measure"), index + 1 < arguments.count {
      return arguments[index + 1]
    }
    return ProcessInfo.processInfo.environment["POLYVIBE_PROOF_MEASURE"]
  }()

  /// How long the window stays open once measured, for a screenshot: `POLYVIBE_PROOF_HOLD`, in
  /// seconds.
  nonisolated let holdSeconds: Double =
    ProcessInfo.processInfo.environment["POLYVIBE_PROOF_HOLD"].flatMap(Double.init) ?? 0

  private let clock = ContinuousClock()
  private var entry: ContinuousClock.Instant?
  private var appear: ContinuousClock.Instant?
  private var firstFrame: ContinuousClock.Instant?
  private var processAgeAtFirstFrame: Double?
  private(set) var frames: [ContinuousClock.Instant] = []
  private var window: NativeWindow?
  private var scrollView: NativeScrollView?
  private var started = false

  var isMeasuring: Bool { outputPath != nil }

  func recordEntry() {
    entry = clock.now
    proofLog("main")
  }

  func recordAppear() {
    if appear == nil {
      appear = clock.now
      proofLog("content built")
    }
    startIfReady()
  }

  func attach(window: NativeWindow) {
    guard self.window == nil else { return }
    self.window = window
    proofLog("window attached")
    NativeHooks.prepare(window: window)
    if ProcessInfo.processInfo.environment["POLYVIBE_PROOF_PLAIN_TITLEBAR"] == nil {
      NativeHooks.decorate(window: window)
    }
    if isMeasuring {
      NativeHooks.observeFrames(of: window) { [weak self] in self?.recordFrame() }
    }
    startIfReady()
  }

  func attach(scrollView: NativeScrollView) {
    guard self.scrollView == nil else { return }
    self.scrollView = scrollView
    proofLog("scroll view attached")
    startIfReady()
  }

  private func recordFrame() {
    let now = clock.now
    if firstFrame == nil {
      firstFrame = now
      processAgeAtFirstFrame = NativeHooks.processAgeSeconds()
      proofLog("first frame")
    }
    frames.append(now)
  }

  private func startIfReady() {
    guard isMeasuring, !started, appear != nil, window != nil, scrollView != nil else { return }
    started = true
    let driver = ProofDriver(run: self)
    let thread = Thread { driver.drive() }
    thread.name = "Polyvibe proof driver"
    thread.start()
  }

  // MARK: - What the driver reads and writes on the main thread

  func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double
  {
    let duration = end - start
    return Double(duration.components.seconds) * 1_000
      + Double(duration.components.attoseconds) / 1e15
  }

  var now: ContinuousClock.Instant { clock.now }

  var hasDrawnFirstFrame: Bool { firstFrame != nil }

  func startReport() -> [String: Any] {
    var startup: [String: Any] = [:]
    if let entry, let firstFrame {
      startup["mainToFirstFrameMs"] = milliseconds(from: entry, to: firstFrame)
    }
    if let entry, let appear {
      startup["mainToContentBuiltMs"] = milliseconds(from: entry, to: appear)
    }
    if let processAgeAtFirstFrame {
      startup["processStartToFirstFrameMs"] = processAgeAtFirstFrame * 1_000
    }
    return startup
  }

  func scroll(to fraction: Double) {
    if let scrollView { NativeHooks.scroll(scrollView, to: fraction) }
  }

  var contentHeight: Double {
    scrollView.map(NativeHooks.contentHeight(of:)) ?? 0
  }

  func resize(width: Int, height: Int) {
    if let window { NativeHooks.resize(window, width: width, height: height) }
  }

  var windowSize: WindowSize {
    window.map(NativeHooks.size(of:)) ?? WindowSize(width: 0, height: 0)
  }

  func frameIntervals(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant)
    -> [Double]
  {
    let inside = frames.filter { $0 >= start && $0 <= end }
    return zip(inside, inside.dropFirst()).map { milliseconds(from: $0, to: $1) }
  }

  func finish(report: [String: Any]) {
    guard let outputPath else { return }
    var report = report
    report["startup"] = startReport()
    report["system"] = NativeHooks.systemDescription(window: window)
    report["content"] = [
      "sessions": ProofContent.sessionCount, "messages": ProofContent.messageCount,
    ]
    do {
      let data = try JSONSerialization.data(
        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try data.write(to: URL(fileURLWithPath: outputPath))
      print("Polyvibe proof: measures written to \(outputPath)")
    } catch {
      print("Polyvibe proof: could not write \(outputPath): \(error)")
      exit(2)
    }
  }
}

private let launch = Date()

/// Progress on standard error, in seconds since `main`, so that a run that never ends says where it
/// stopped.
func proofLog(_ message: String) {
  let seconds = Date().timeIntervalSince(launch)
  let line = "Polyvibe proof [\((seconds * 1_000).rounded() / 1_000) s] \(message)\n"
  FileHandle.standardError.write(Data(line.utf8))
}

/// A window's size, in the unit the system sizes windows in.
struct WindowSize: Equatable, Sendable {
  let width: Int
  let height: Int
}

/// Runs the measures from a thread of its own, handing each step to the main thread and waiting
/// for it, so that the main thread's own work is what the waits measure.
private final class ProofDriver: @unchecked Sendable {
  private let run: ProofRun

  /// One step per frame at 60 Hz, over about two seconds each way.
  private let scrollSteps = 120
  private let stepInterval = 1.0 / 60
  /// A frame later than one and a half frame periods at 60 Hz: one at least was missed.
  private let lateFrame = 25.0
  private let sizes: [(width: Int, height: Int)] = [
    (900, 600), (1_400, 900), (760, 520), (ProofLayout.windowWidth, ProofLayout.windowHeight),
  ]

  init(run: ProofRun) {
    self.run = run
  }

  func drive() {
    // The first frame, then a second for the window to settle, as a person would wait.
    let deadline = Date().addingTimeInterval(20)
    while !onMain({ self.run.hasDrawnFirstFrame }).value && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    Thread.sleep(forTimeInterval: 1)

    var report: [String: Any] = [:]
    proofLog("idle")
    report["idle"] = idle()
    proofLog("scroll")
    report["scroll"] = scroll()
    proofLog("resize")
    report["resize"] = resize()
    proofLog("done")
    // Left at the newest messages, as a conversation is read, for the screenshot.
    _ = onMain { self.run.scroll(to: 1) }
    Thread.sleep(forTimeInterval: 0.5)
    _ = onMain { self.run.finish(report: report) }
    Thread.sleep(forTimeInterval: run.holdSeconds)
    _ = onMain { exit(0) }
  }

  /// A second with nothing asked: what the frame clock and the main thread do at rest.
  private func idle() -> [String: Any] {
    let start = onMain { self.run.now }.value
    var latencies: [Double] = []
    let begin = DispatchTime.now().uptimeNanoseconds
    for index in 0..<60 {
      wait(until: begin + nanoseconds(Double(index) * stepInterval))
      latencies.append(onMain { /* nothing: only the wait counts */  }.latency)
    }
    wait(until: begin + nanoseconds(60 * stepInterval))
    let end = onMain { self.run.now }.value
    let intervals = onMain { self.run.frameIntervals(from: start, to: end) }.value
    return [
      "mainThreadWaitMs": Statistics(latencies).report,
      "frameIntervalMs": Statistics(intervals).report,
    ]
  }

  private func scroll() -> [String: Any] {
    let start = onMain { self.run.now }.value
    var latencies: [Double] = []
    let fractions =
      (0...scrollSteps).map { Double($0) / Double(scrollSteps) }
      + (0...scrollSteps).reversed().map { Double($0) / Double(scrollSteps) }
    // Each step at its own time from the first, so that a late step does not delay the others.
    let begin = DispatchTime.now().uptimeNanoseconds
    var stepStarts: [UInt64] = []
    for (index, fraction) in fractions.enumerated() {
      wait(until: begin + nanoseconds(Double(index) * stepInterval))
      stepStarts.append(DispatchTime.now().uptimeNanoseconds)
      latencies.append(onMain { self.run.scroll(to: fraction) }.latency)
    }
    // The last step drawn.
    wait(until: begin + nanoseconds(Double(fractions.count) * stepInterval))
    let stepIntervals = zip(stepStarts, stepStarts.dropFirst()).map { Double($1 - $0) / 1e6 }
    let end = onMain { self.run.now }.value
    let intervals = onMain { self.run.frameIntervals(from: start, to: end) }.value
    let elapsed = onMain { self.run.milliseconds(from: start, to: end) }.value
    let contentHeight = onMain { self.run.contentHeight }.value
    return [
      "steps": fractions.count,
      "elapsedMs": elapsed,
      "contentHeight": contentHeight,
      "framesDrawn": intervals.count + 1,
      "framesPerSecond": Double(intervals.count + 1) / (elapsed / 1_000),
      "frameIntervalMs": Statistics(intervals).report,
      "framesOver25Ms": intervals.filter { $0 > lateFrame }.count,
      "stepIntervalMs": Statistics(stepIntervals).report,
      "mainThreadWaitMs": Statistics(latencies).report,
    ]
  }

  private func resize() -> [[String: Any]] {
    sizes.map { size in
      proofLog("resize to \(size.width)x\(size.height)")
      let start = onMain { self.run.now }.value
      _ = onMain { self.run.resize(width: size.width, height: size.height) }
      var latencies: [Double] = []
      var reached = false
      let deadline = Date().addingTimeInterval(5)
      while !reached && Date() < deadline {
        let poll = onMain { self.run.windowSize }
        latencies.append(poll.latency)
        // Within a frame's border: GTK counts its client-side frame in a window's default size
        // but not in its width, which is a few pixels less.
        reached =
          abs(poll.value.width - size.width) <= 16 && abs(poll.value.height - size.height) <= 16
        if !reached { Thread.sleep(forTimeInterval: 0.005) }
      }
      let applied = onMain { self.run.now }.value
      // What the window drew next, the new size laid out.
      Thread.sleep(forTimeInterval: 0.3)
      let end = onMain { self.run.now }.value
      let intervals = onMain { self.run.frameIntervals(from: start, to: end) }.value
      let finalSize = onMain { self.run.windowSize }.value
      return [
        "asked": "\(size.width)x\(size.height)",
        "reached": reached,
        "got": "\(finalSize.width)x\(finalSize.height)",
        "msUntilSize": onMain { self.run.milliseconds(from: start, to: applied) }.value,
        "mainThreadWaitMs": Statistics(latencies).report,
        "frameIntervalMs": Statistics(intervals).report,
      ]
    }
  }

  /// Waits until `deadline` (in `DispatchTime` nanoseconds): asleep while it is far, then awake,
  /// as `Thread.sleep` on Windows wakes only at the system timer's tick, about every 15.6 ms.
  private func wait(until deadline: UInt64) {
    while true {
      let now = DispatchTime.now().uptimeNanoseconds
      guard now < deadline else { return }
      let remaining = Double(deadline - now) / 1e9
      if remaining > 0.02 { Thread.sleep(forTimeInterval: remaining - 0.018) }
    }
  }

  private func nanoseconds(_ seconds: Double) -> UInt64 {
    UInt64(seconds * 1e9)
  }

  /// Runs `work` on the main thread and waits for it; `latency` is how long it waited to start.
  private func onMain<Value: Sendable>(_ work: @escaping @MainActor @Sendable () -> Value) -> (
    value: Value, latency: Double
  ) {
    let box = ResultBox<Value>()
    let semaphore = DispatchSemaphore(value: 0)
    let posted = DispatchTime.now().uptimeNanoseconds
    NativeHooks.postToMain {
      box.latency = Double(DispatchTime.now().uptimeNanoseconds - posted) / 1e6
      box.value = work()
      semaphore.signal()
    }
    semaphore.wait()
    guard let value = box.value else { fatalError("The main thread returned nothing.") }
    return (value, box.latency)
  }
}

/// What the main thread hands back to the driver, which waits on a semaphore until it is set.
private final class ResultBox<Value>: @unchecked Sendable {
  var value: Value?
  var latency: Double = 0
}

/// Mean, median, 95th percentile and maximum of a series, in its unit.
struct Statistics {
  let values: [Double]

  init(_ values: [Double]) {
    self.values = values.sorted()
  }

  var report: [String: Any] {
    guard !values.isEmpty else { return ["count": 0] }
    return [
      "count": values.count,
      "mean": values.reduce(0, +) / Double(values.count),
      "median": percentile(0.5),
      "p95": percentile(0.95),
      "max": values[values.count - 1],
    ]
  }

  private func percentile(_ fraction: Double) -> Double {
    let index = Int((Double(values.count - 1) * fraction).rounded())
    return values[index]
  }
}
