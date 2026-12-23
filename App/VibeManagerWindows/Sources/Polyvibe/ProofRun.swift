import Foundation

#if os(Windows)
  import WinSDK
#endif

/// What a person waits for in the proof window (#491), timed from the event that starts it to the
/// moment the main thread has nothing more to do for it.
enum InteractionKind: String, CaseIterable, Sendable {
  /// A character typed in the field to write in: from the field's change to the end of the update
  /// it causes.
  case keystroke
  /// Another session chosen in the sidebar: from the list's selection to the end of the update.
  case sessionChange
  /// The window's size changed (`WM_SIZE` on Windows): from the message to the end of the layout.
  case resize
  /// Older messages loaded at the top of the conversation.
  case earlierMessages
  /// A session added by « New session ».
  case newSession
  /// The Terminal or Browser panel shown or hidden.
  case panel
}

/// The proof window's measures (#491). At every launch, with no option, the window records how long
/// it took to start and how long each thing a person does held its main thread, and writes it all
/// to `polyvibe-mesures.json`, next to the executable (or in the temporary folder when that one is
/// not writable), a second after each change. Launched with `--measure <file>` (or
/// `POLYVIBE_PROOF_MEASURE=<file>`), it also drives itself — types, changes sessions, scrolls,
/// resizes — writes to that file once done, and quits: the CI job runs it so.
///
/// How an interaction is timed: its start is the native event (the field's or the list's change,
/// `WM_SIZE`); its end is the first task of the lowest priority the main thread runs once the
/// resulting update is committed (GLib idle, `DispatcherQueue` low): after the layout and the
/// commit, which SwiftCrossUI does in one main-thread task; the drawing may come after. A resize on
/// Windows ends when `WM_SIZE` is handled, SwiftCrossUI laying the window out inside it.
@MainActor
final class ProofRun {
  static let shared = ProofRun()

  /// `--measure <file>`, or `POLYVIBE_PROOF_MEASURE`: the automatic run.
  private let requestedPath: String? = {
    let arguments = CommandLine.arguments
    if let index = arguments.firstIndex(of: "--measure"), index + 1 < arguments.count {
      return arguments[index + 1]
    }
    return ProcessInfo.processInfo.environment["POLYVIBE_PROOF_MEASURE"]
  }()

  /// Where the measures are written, shown in the window.
  let measuresPath: String

  /// How long the window stays open once measured, for a screenshot: `POLYVIBE_PROOF_HOLD`, in
  /// seconds.
  nonisolated let holdSeconds: Double =
    ProcessInfo.processInfo.environment["POLYVIBE_PROOF_HOLD"].flatMap(Double.init) ?? 0

  /// How long the automatic run waits after the first frame before it starts, for a screenshot of
  /// the window as it opened: `POLYVIBE_PROOF_SETTLE`, in seconds.
  nonisolated let settleSeconds: Double =
    ProcessInfo.processInfo.environment["POLYVIBE_PROOF_SETTLE"].flatMap(Double.init) ?? 1

  private let clock = ContinuousClock()
  private let launchDate = Date()
  private var entry: ContinuousClock.Instant?
  private var appear: ContinuousClock.Instant?
  private var firstFrame: ContinuousClock.Instant?
  private var processAgeAtFirstFrame: Double?
  private var sizeAtFirstFrame: WindowSize?
  /// Every frame, while the automatic run measures; otherwise only their count and gaps.
  private(set) var frames: [ContinuousClock.Instant] = []
  private var lastFrame: ContinuousClock.Instant?
  private var frameCounts = FrameCounts()
  private var window: NativeWindow?
  private var scrollView: NativeScrollView?
  private(set) var textField: NativeTextField?
  private var started = false

  /// How many session and message rows SwiftCrossUI has laid out (computed their body) so far.
  static var sessionRowsLaidOut = 0
  static var messageRowsLaidOut = 0
  /// How many times `LayoutMemo` laid its content out, and skipped a commit as nothing changed.
  static var memoLayouts = 0
  static var memoCommitsSkipped = 0

  private var pending: [InteractionKind: ContinuousClock.Instant] = [:]
  private var rowsAtStart: [InteractionKind: (sessions: Int, messages: Int)] = [:]
  private var rows: [InteractionKind: [(sessions: Int, messages: Int)]] = [:]
  private var samples: [InteractionKind: [Double]] = [:]
  private var writeScheduled = false
  private var driverReport: [String: Any]?

  /// What was done about the Windows App Runtime at the launch.
  var runtime: [String: Any]?

  /// Set by the window: chooses a session as a click in the sidebar does, for the automatic run.
  var selectSession: ((Int) -> Void)?
  /// Set by the window when it pages its conversation: loads older messages, as its button does.
  var loadEarlierMessages: (() -> Void)?

  /// Set by the window: « New session », and the Terminal button.
  var addSession: (() -> Void)?
  var toggleTerminal: (() -> Void)?

  var isMeasuring: Bool { requestedPath != nil }

  private init() {
    if let requestedPath {
      measuresPath = requestedPath
    } else {
      measuresPath = MeasuresFile.writablePath()
    }
  }

  func recordEntry() {
    entry = clock.now
    proofLog("main; measures go to \(measuresPath)")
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
    #if os(Windows)
      WinUIApartment.started()
    #endif
    NativeHooks.prepare(window: window)
    if ProcessInfo.processInfo.environment["POLYVIBE_PROOF_PLAIN_TITLEBAR"] == nil {
      NativeHooks.decorate(window: window)
    }
    NativeHooks.observeFrames(of: window) { [weak self] in self?.recordFrame() }
    NativeHooks.observeResizes(
      of: window,
      began: { [weak self] in self?.began(.resize) },
      ended: { [weak self] in self?.finishedNow(.resize) })
    NativeHooks.observeClose(of: window) { [weak self] in
      if self?.isMeasuring == false { self?.write() }
    }
    startIfReady()
  }

  func attach(scrollView: NativeScrollView) {
    guard self.scrollView == nil else { return }
    self.scrollView = scrollView
    proofLog("scroll view attached")
    startIfReady()
  }

  func attach(textField: NativeTextField) {
    self.textField = textField
  }

  private func recordFrame() {
    let now = clock.now
    if firstFrame == nil {
      firstFrame = now
      processAgeAtFirstFrame = NativeHooks.processAgeSeconds()
      sizeAtFirstFrame = window.map(NativeHooks.size(of:))
      proofLog("first frame")
      if !isMeasuring { scheduleWrite(after: 2) }
    }
    if isMeasuring { frames.append(now) }
    if let lastFrame { frameCounts.add(interval: milliseconds(from: lastFrame, to: now)) }
    frameCounts.drawn += 1
    lastFrame = now
  }

  private func startIfReady() {
    guard isMeasuring, !started, appear != nil, window != nil, scrollView != nil else { return }
    started = true
    let driver = ProofDriver(run: self)
    let thread = Thread { driver.drive() }
    thread.name = "Polyvibe proof driver"
    thread.start()
  }

  // MARK: - Interactions

  /// The native event that starts an interaction. In a burst — characters typed faster than the
  /// window updates — the first one's time is kept: what the person waited for.
  func began(_ kind: InteractionKind) {
    if pending[kind] == nil {
      pending[kind] = clock.now
      rowsAtStart[kind] = (Self.sessionRowsLaidOut, Self.messageRowsLaidOut)
    }
  }

  /// The update an interaction caused is committed: its end is the next idle moment.
  func committed(_ kind: InteractionKind) {
    guard let start = pending.removeValue(forKey: kind) else { return }
    let before = rowsAtStart.removeValue(forKey: kind)
    NativeHooks.afterIdle { [weak self] in
      self?.record(kind, from: start, rowsBefore: before)
    }
  }

  /// The interaction ended with the native event's handling: `WM_SIZE`, which WinUI handles, and
  /// SwiftCrossUI lays out, before it returns. Each message of a live resize is its own sample.
  func finishedNow(_ kind: InteractionKind) {
    guard let start = pending.removeValue(forKey: kind) else { return }
    record(kind, from: start, rowsBefore: rowsAtStart.removeValue(forKey: kind))
  }

  private func record(
    _ kind: InteractionKind, from start: ContinuousClock.Instant,
    rowsBefore before: (sessions: Int, messages: Int)?
  ) {
    samples[kind, default: []].append(milliseconds(from: start, to: clock.now))
    if let before {
      rows[kind, default: []].append(
        (Self.sessionRowsLaidOut - before.sessions, Self.messageRowsLaidOut - before.messages))
    }
    if !isMeasuring { scheduleWrite(after: 1) }
  }

  func sampleCount(_ kind: InteractionKind) -> Int {
    samples[kind]?.count ?? 0
  }

  func lastSamples(_ kind: InteractionKind, count: Int) -> [Double] {
    Array((samples[kind] ?? []).suffix(count))
  }

  // MARK: - The conversation's position

  private var shownConversation: (session: Int?, lastMessage: Int)?
  private var positionToKeep: (extent: Double, offset: Double)?
  private var lastProgrammaticScroll: ContinuousClock.Instant?

  /// Older messages are about to be added above: the conversation will keep its place.
  func keepPositionAfterLoadingEarlier() {
    guard let scrollView else { return }
    positionToKeep = (
      NativeHooks.contentHeight(of: scrollView), NativeHooks.verticalOffset(of: scrollView)
    )
  }

  /// The conversation was laid out again. Opened on another session, or given a message at its
  /// end, it shows its newest messages, as a conversation is read; given older messages above, it
  /// stays where it was, moved down by their height. Both once the native scroll view has measured
  /// its new content, at the next idle moment.
  func conversationCommitted(session: Int?, lastMessage: Int) {
    let shown = (session: session, lastMessage: lastMessage)
    defer { shownConversation = shown }
    if let kept = positionToKeep {
      positionToKeep = nil
      NativeHooks.afterIdle { [weak self] in
        guard let self, let scrollView = self.scrollView else { return }
        let added = NativeHooks.contentHeight(of: scrollView) - kept.extent
        self.scrollProgrammatically(toOffset: kept.offset + max(added, 0))
      }
    } else if shownConversation.map({
      $0.session != shown.session || $0.lastMessage != shown.lastMessage
    })
      ?? true
    {
      NativeHooks.afterIdle { [weak self] in self?.scrollProgrammaticallyToEnd() }
    }
  }

  /// Whether the conversation was moved by program a moment ago: its reaching the top then is not
  /// a person asking for older messages.
  var scrolledByProgramRecently: Bool {
    guard let lastProgrammaticScroll else { return false }
    return milliseconds(from: lastProgrammaticScroll, to: clock.now) < 500
  }

  /// To the end of the content, whatever height the native scroll view has measured so far.
  private func scrollProgrammaticallyToEnd() {
    guard let scrollView else { return }
    lastProgrammaticScroll = clock.now
    NativeHooks.scrollToEnd(scrollView)
  }

  private func scrollProgrammatically(toFraction fraction: Double) {
    guard let scrollView else { return }
    lastProgrammaticScroll = clock.now
    NativeHooks.scroll(scrollView, to: fraction)
  }

  private func scrollProgrammatically(toOffset offset: Double) {
    guard let scrollView else { return }
    lastProgrammaticScroll = clock.now
    NativeHooks.scroll(scrollView, toOffset: offset)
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
    if let sizeAtFirstFrame {
      startup["windowSizeAtFirstFrame"] = "\(sizeAtFirstFrame.width)x\(sizeAtFirstFrame.height)"
    }
    return startup
  }

  func scroll(to fraction: Double) {
    scrollProgrammatically(toFraction: fraction)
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

  // MARK: - The file

  /// Writes the measures once the automatic run is over.
  func finish(report: [String: Any]) {
    driverReport = report
    write()
  }

  private func scheduleWrite(after seconds: Double) {
    guard !writeScheduled else { return }
    writeScheduled = true
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
      NativeHooks.afterIdle {
        ProofRun.shared.writeScheduled = false
        ProofRun.shared.write()
      }
    }
  }

  /// The machine, described once the window is there (its scale is the window's).
  private lazy var machine: [String: Any] = NativeHooks.machineDescription(window: window)

  private func report() -> [String: Any] {
    var report: [String: Any] = [
      "mode": isMeasuring ? "automatic run (--measure)" : "use by a person",
      "startedAt": ISO8601DateFormatter().string(from: launchDate),
      "writtenAt": ISO8601DateFormatter().string(from: Date()),
      "startup": startReport(),
      "machine": machine,
      "content": [
        "sessions": ProofContent.sessionCount, "messages": ProofContent.messageCount,
        "conversation": ProofContent.pagingDescription,
        "layoutsKept": ProofContent.layoutMemo,
        "keptLayoutsLaidOut": Self.memoLayouts,
        "keptLayoutsCommitsSkipped": Self.memoCommitsSkipped,
      ],
      "frames": frameCounts.report,
      "defaultWindowSize": "\(ProofLayout.defaultSize.width)x\(ProofLayout.defaultSize.height)",
    ]
    if let runtime { report["windowsAppRuntime"] = runtime }
    #if os(Windows)
      // The main thread's COM apartment, before WinUI starts and once it runs (#756).
      report["apartment"] = WinUIApartment.report
    #endif
    var interactions: [String: Any] = [:]
    for kind in InteractionKind.allCases {
      guard let values = samples[kind], !values.isEmpty else { continue }
      var entry = Statistics(values).report
      entry["lastMs"] = Array(values.suffix(50))
      if let counts = rows[kind], let last = counts.last {
        // Rows whose body SwiftCrossUI computed again for the interaction, the last time.
        entry["rowsLaidOutLastTime"] = ["sessions": last.sessions, "messages": last.messages]
      }
      interactions[kind.rawValue] = entry
    }
    report["interactionsMs"] = interactions
    if let driverReport {
      for (key, value) in driverReport { report[key] = value }
    }
    return report
  }

  private func write() {
    do {
      let data = try JSONSerialization.data(
        withJSONObject: report(), options: [.prettyPrinted, .sortedKeys])
      try data.write(to: URL(fileURLWithPath: measuresPath), options: .atomic)
      if isMeasuring { print("Polyvibe proof: measures written to \(measuresPath)") }
    } catch {
      proofLog("could not write \(measuresPath): \(error)")
      if isMeasuring { exit(2) }
    }
  }
}

/// Where a person's launch writes its measures.
enum MeasuresFile {
  static let name = "polyvibe-mesures.json"

  /// Next to the executable when that folder takes a file, otherwise in the temporary folder.
  static func writablePath() -> String {
    let temporary = FileManager.default.temporaryDirectory
    var folders: [URL] = []
    if let executable = Bundle.main.executableURL {
      folders.append(executable.deletingLastPathComponent())
    }
    folders.append(temporary)
    let placeholder = Data("{\"mode\": \"starting\"}\n".utf8)
    for folder in folders {
      let file = folder.appendingPathComponent(name)
      // The previous launch's measures are kept, once, next to it.
      let previous = folder.appendingPathComponent(previousName)
      if FileManager.default.fileExists(atPath: file.path) {
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: file, to: previous)
      }
      if (try? placeholder.write(to: file, options: .atomic)) != nil {
        return nativePath(file)
      }
    }
    return nativePath(temporary.appendingPathComponent(name))
  }

  static let previousName = "polyvibe-mesures-precedent.json"

  /// The path as the system writes it: with backslashes on Windows, which Explorer needs.
  static func nativePath(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
  }
}

/// Frames drawn, and how far apart: a gap over 100 ms is a pause with nothing to draw, not a late
/// frame; between 25 ms (one and a half periods at 60 Hz) and 100 ms, a frame was missed while
/// something moved.
struct FrameCounts {
  var drawn = 0
  var whileMoving = 0
  var late = 0

  mutating func add(interval: Double) {
    guard interval <= 100 else { return }
    whileMoving += 1
    if interval > 25 { late += 1 }
  }

  var report: [String: Any] {
    [
      "drawn": drawn, "intervalsUnder100Ms": whileMoving, "intervals25To100Ms": late,
    ]
  }
}

private let launch = Date()

/// Progress on standard error, in seconds since `main`, so that a run that never ends says where it
/// stopped. Nothing on Windows when there is none, as when the application is opened from Explorer or
/// the Start menu: Foundation's `FileHandle.standardError` ends the process there (#513).
func proofLog(_ message: String) {
  let seconds = Date().timeIntervalSince(launch)
  let line = "Polyvibe proof [\((seconds * 1_000).rounded() / 1_000) s] \(message)\n"
  #if os(Windows)
    guard let output = GetStdHandle(STD_ERROR_HANDLE), output != INVALID_HANDLE_VALUE else {
      return
    }
    let bytes = Array(line.utf8)
    var written: DWORD = 0
    _ = WriteFile(output, bytes, DWORD(bytes.count), &written, nil)
  #else
    FileHandle.standardError.write(Data(line.utf8))
  #endif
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
    // The first frame, then a pause for the window to settle, as a person would wait.
    let deadline = Date().addingTimeInterval(20)
    while !onMain({ self.run.hasDrawnFirstFrame }).value && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    Thread.sleep(forTimeInterval: run.settleSeconds)

    var report: [String: Any] = [:]
    proofLog("idle")
    report["idle"] = idle()
    proofLog("typing")
    report["typing"] = typing()
    proofLog("session changes")
    report["sessionChanges"] = sessionChanges()
    proofLog("panel")
    report["panel"] = interactions(.panel, count: 4, pause: 0.3) { _ in
      self.run.toggleTerminal?()
    }
    proofLog("scroll")
    report["scroll"] = scroll()
    proofLog("resize")
    report["resize"] = resize(sizes, settle: 0.3)
    proofLog("resize step by step")
    report["resizeSteps"] = resizeSteps()
    proofLog("resize steps, heightwise")
    report["resizeStepsHeightwise"] = resizeSteps(heightwise: true)
    // After the resizes, which are thus measured with 50 messages laid out.
    if onMain({ self.run.loadEarlierMessages != nil }).value {
      proofLog("earlier messages")
      report["earlierMessages"] = earlierMessages()
    }
    // Last, as it changes the sidebar the other steps used.
    proofLog("new session")
    report["newSession"] = interactions(.newSession, count: 2, pause: 0.3) { _ in
      self.run.addSession?()
    }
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

  /// Twenty characters typed in the field, a little faster than a person types, each waited for.
  private func typing() -> [String: Any] {
    guard onMain({ self.run.textField != nil }).value else { return ["skipped": "no text field"] }
    return interactions(.keystroke, count: 20, pause: 0.12) { index in
      if let field = self.run.textField {
        NativeHooks.setText(of: field, to: String(repeating: "a", count: index + 1))
      }
    }
  }

  /// Eight sessions chosen in turn, as clicks in the sidebar choose them.
  private func sessionChanges() -> [String: Any] {
    interactions(.sessionChange, count: 8, pause: 0.3) { index in
      self.run.selectSession?((index + 1) % max(ProofContent.sessionCount, 1))
    }
  }

  /// Three pages of older messages loaded.
  private func earlierMessages() -> [String: Any] {
    interactions(.earlierMessages, count: 3, pause: 0.3) { _ in
      self.run.loadEarlierMessages?()
    }
  }

  /// Runs `action` `count` times on the main thread, each time waiting until the interaction it
  /// starts is measured (10 s at most), then `pause` seconds.
  private func interactions(
    _ kind: InteractionKind, count: Int, pause: Double,
    _ action: @escaping @MainActor @Sendable (Int) -> Void
  ) -> [String: Any] {
    var unanswered = 0
    for index in 0..<count {
      let before = onMain { self.run.sampleCount(kind) }.value
      _ = onMain { action(index) }
      let deadline = Date().addingTimeInterval(10)
      while onMain({ self.run.sampleCount(kind) }).value == before {
        if Date() > deadline {
          unanswered += 1
          break
        }
        Thread.sleep(forTimeInterval: 0.005)
      }
      Thread.sleep(forTimeInterval: pause)
    }
    let values = onMain { self.run.lastSamples(kind, count: count) }.value
    var report = Statistics(values).report
    report["unansweredWithin10s"] = unanswered
    report["valuesMs"] = values
    return report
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

  /// The window narrowed ten pixels at a time, ten times, as a person drags its edge: each step's
  /// time until the window has its size, laid out.
  /// Ten steps of 10 px, narrower (the detail's width changes, the sidebar's not) or, with
  /// `heightwise`, lower (no width changes).
  private func resizeSteps(heightwise: Bool = false) -> [String: Any] {
    let base = (width: 1_000, height: 700)
    let steps = (0...10).map {
      heightwise
        ? (width: base.width, height: base.height - 10 * $0)
        : (width: base.width - 10 * $0, height: base.height)
    }
    let results = resize(steps, settle: 0.05)
    // The first step only brings the window to its starting size.
    let times = results.dropFirst().compactMap { $0["msUntilSize"] as? Double }
    var report = Statistics(times).report
    report["steps"] = Array(results.dropFirst())
    return report
  }

  private func resize(_ sizes: [(width: Int, height: Int)], settle: Double) -> [[String: Any]] {
    sizes.map { size in
      proofLog("resize to \(size.width)x\(size.height)")
      let before = onMain { self.run.windowSize }.value
      let rowsBefore = onMain {
        (ProofRun.sessionRowsLaidOut, ProofRun.messageRowsLaidOut, ProofRun.memoCommitsSkipped)
      }.value
      let start = onMain { self.run.now }.value
      _ = onMain { self.run.resize(width: size.width, height: size.height) }
      var latencies: [Double] = []
      var reached = false
      let deadline = Date().addingTimeInterval(10)
      while !reached && Date() < deadline {
        let poll = onMain { self.run.windowSize }
        latencies.append(poll.latency)
        // Within a frame's border: GTK counts its client-side frame in a window's default size
        // but not in its width, which is a few pixels less.
        // A step smaller than that border is reached once the size has changed.
        let near =
          abs(poll.value.width - size.width) <= 16 && abs(poll.value.height - size.height) <= 16
        let wasNear =
          abs(before.width - size.width) <= 16 && abs(before.height - size.height) <= 16
        reached = near && (!wasNear || poll.value != before || isAlreadyThere(before, size))
        if !reached { Thread.sleep(forTimeInterval: 0.005) }
      }
      let applied = onMain { self.run.now }.value
      // What the window drew next, the new size laid out.
      Thread.sleep(forTimeInterval: settle)
      let end = onMain { self.run.now }.value
      let intervals = onMain { self.run.frameIntervals(from: start, to: end) }.value
      let finalSize = onMain { self.run.windowSize }.value
      let rowsAfter = onMain {
        (ProofRun.sessionRowsLaidOut, ProofRun.messageRowsLaidOut, ProofRun.memoCommitsSkipped)
      }.value
      return [
        "rowsLaidOut": [
          "sessions": rowsAfter.0 - rowsBefore.0, "messages": rowsAfter.1 - rowsBefore.1,
        ],
        "commitsSkipped": rowsAfter.2 - rowsBefore.2,
        "asked": "\(size.width)x\(size.height)",
        "reached": reached,
        "got": "\(finalSize.width)x\(finalSize.height)",
        "msUntilSize": onMain { self.run.milliseconds(from: start, to: applied) }.value,
        "mainThreadWaitMs": Statistics(latencies).report,
        "frameIntervalMs": Statistics(intervals).report,
      ]
    }
  }

  /// Whether the window had the size asked for, exactly or but for GTK's frame, before it was asked.
  private func isAlreadyThere(_ size: WindowSize, _ asked: (width: Int, height: Int)) -> Bool {
    (size.width == asked.width && size.height == asked.height)
      || (size.width == asked.width - 10 && size.height == asked.height - 10)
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
