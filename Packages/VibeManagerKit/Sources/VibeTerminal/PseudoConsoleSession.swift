#if os(Windows)
  import Foundation
  import VibeApplication
  import VibeDomain
  import VibeProcess
  import WinSDK

  /// A terminal session in a Windows pseudo console (#501): the same type, and the same contract,
  /// as the pseudo terminal's on the Mac and Linux, so that the supervisor and everything above it
  /// do not know which one runs.
  ///
  /// What differs is underneath: no file descriptor to watch, but two pipes, each read or written
  /// by a thread of its own, and a third thread waiting for the child. The child's exit does not
  /// end the output: the session then closes the pseudo console, and the session ends once the
  /// pipe broke — every byte the console drew handed over first, the exit after it, as on the Mac.
  ///
  /// Stopping follows the Mac's steps with what Windows has. The hang-up comes first: the console
  /// is closed, which tells every program attached to it (`CTRL_CLOSE_EVENT`) and lets it leave,
  /// as `SIGTERM` does; after the grace period the child's Job Object is terminated, as `SIGKILL`
  /// kills its group. A program stopped so reports its exit code — `TerminateJobObject` gives 1 —,
  /// never a signal, as a command of `VibeProcess` does (#485).
  public actor PTYTerminalSession: VibeApplication.TerminalSession {
    private static let forcedStopTimeout = Duration.seconds(2)
    private static let statePollInterval = Duration.milliseconds(20)

    public nonisolated let id: TerminalID

    private let console: PseudoConsole
    private let reader: PseudoConsoleReader
    private nonisolated let writer: PseudoConsoleWriter
    private let threads = DedicatedThreads()

    private var historyBuffer: TerminalHistory
    private var currentState: TerminalProcessState
    private let subscribers = TerminalSubscribers()
    private var lastSize: TerminalSize
    /// Counts the redraws, and the resizes that overtake one, so that only the last redraw gives
    /// the console its size back.
    private var redrawGeneration = 0
    /// The child has exited, with this code.
    private var exitCode: Int32?
    /// The output pipe broke: every byte the console drew has been handed over.
    private var isReaderFinished = false
    /// A stop or a kill is under way: the pipe breaking is its doing, not the host's failure.
    private var isStopping = false
    private var isFinalized = false

    public static func start(id: TerminalID, spec: TerminalSpec) throws -> PTYTerminalSession {
      let console = try PseudoConsoleLauncher.launch(spec)
      let session = PTYTerminalSession(id: id, console: console, spec: spec)
      // Enqueued before the session is handed out, so that a caller writing at once cannot get its
      // bytes in front of it: the writer keeps the order.
      if let initialInput = spec.initialInput, !initialInput.isEmpty {
        session.writer.write([UInt8](initialInput.utf8))
      }
      Task { await session.begin() }
      return session
    }

    private init(id: TerminalID, console: PseudoConsole, spec: TerminalSpec) {
      self.id = id
      self.console = console
      reader = PseudoConsoleReader(handle: console.output, threads: threads)
      writer = PseudoConsoleWriter(handle: console.input, threads: threads)
      historyBuffer = TerminalHistory(limits: spec.scrollback)
      currentState = .starting
      lastSize = spec.initialSize
    }

    private func begin() {
      transition(to: .running(processIdentifier: console.processIdentifier))
      let console = console
      threads.start { [weak self] in
        console.waitForExit()
        guard let self else { return }
        Task { await self.handleProcessExit() }
      }
      Task { [reader] in
        // One consumer keeps the output in the order it was read.
        for await event in reader.events {
          await self.consume(event)
        }
      }
    }

    public func attach() -> TerminalAttachment {
      subscribe(.everything)
    }

    // Declared `async`, as the requirement is: a synchronous one would lose to the relay the
    // protocol's extension offers stand-ins, wherever the caller awaits.
    public func attach(_ interest: TerminalEventInterest) async -> TerminalAttachment {
      subscribe(interest)
    }

    private func subscribe(_ interest: TerminalEventInterest) -> TerminalAttachment {
      subscribers.attach(
        interest, state: currentState, history: historyBuffer.snapshot, hasEnded: isFinalized)
    }

    public func lastOutputAt() async -> ContinuousClock.Instant? {
      subscribers.lastOutputAt
    }

    public func synchronizedUpdateBeganAt() async -> ContinuousClock.Instant? {
      subscribers.synchronizedUpdateBeganAt
    }

    public func state() -> TerminalProcessState {
      currentState
    }

    public func history() -> TerminalHistorySnapshot {
      historyBuffer.snapshot
    }

    public func write(_ bytes: [UInt8]) {
      guard !isFinalized else { return }
      writer.write(bytes)
    }

    public func resize(to size: TerminalSize) {
      guard size.isUsable, size != lastSize, !isFinalized else { return }
      lastSize = size
      redrawGeneration += 1
      console.resize(to: size)
    }

    /// How long a redraw keeps the console a row shorter, as on the Mac.
    public static let redrawHold: Duration = .milliseconds(250)

    /// Has the program draw its whole screen again, at the size it already has: the console is
    /// made a row shorter, then given its size back once `hold` has passed (#367).
    public func redraw() async {
      redraw(holdingFor: Self.redrawHold)
    }

    public func redraw(holdingFor hold: Duration) {
      guard !isFinalized else { return }
      let size = lastSize
      console.resize(
        to: TerminalSize(
          columns: size.columns, rows: size.rows > 1 ? size.rows - 1 : size.rows + 1))
      redrawGeneration += 1
      let generation = redrawGeneration
      Task { [weak self] in
        try? await Task.sleep(for: hold)
        await self?.endRedraw(generation)
      }
    }

    private func endRedraw(_ generation: Int) {
      guard generation == redrawGeneration, !isFinalized else { return }
      console.resize(to: lastSize)
    }

    public func stop(gracePeriod: Duration) async {
      guard !isFinalized else { return }
      // A program cannot finish leaving while its output waits to be read.
      reader.stopThrottling()
      isStopping = true

      // The hang-up: every program attached to the console is told it closes.
      console.close()
      if await waitForCompletion(within: gracePeriod) { return }

      console.terminateTree()
      if await waitForCompletion(within: Self.forcedStopTimeout) { return }

      // The process is unreachable. The session still reports an outcome, which says it is
      // unknown rather than claiming a stop that was never confirmed; the job stays with the
      // guard, which kills it when the application exits.
      finalize(
        with: .failed(.processOutcomeUnknown(processIdentifier: console.processIdentifier)),
        didReap: false)
    }

    public func kill() async {
      guard !isFinalized else { return }
      reader.stopThrottling()
      isStopping = true
      console.terminateTree()
      if await waitForCompletion(within: Self.forcedStopTimeout) { return }
      finalize(
        with: .failed(.processOutcomeUnknown(processIdentifier: console.processIdentifier)),
        didReap: false)
    }

    var processIdentifierForTesting: pid_t {
      console.processIdentifier
    }

    /// The threads this session started that have not returned yet.
    nonisolated var dedicatedThreadCountForTesting: Int {
      threads.live
    }

    private func consume(_ event: TerminalReadEvent) {
      switch event {
      case .bytes(let bytes):
        guard !isFinalized else { return reader.didConsume(byteCount: bytes.count) }
        historyBuffer.append(bytes)
        subscribers.output(bytes)
        reader.didConsume(byteCount: bytes.count)
      case .endOfFile:
        isReaderFinished = true
        // The host went away while the child still runs, and nobody asked it to: the child has
        // no console any more. It is stopped, as the Mac reclaims a child whose terminal ended.
        if exitCode == nil, !isStopping {
          isStopping = true
          console.terminateTree()
        }
        endIfComplete()
      }
    }

    /// How long the output must have been quiet, once the child has exited, before the console is
    /// closed; and the longest the close waits for that.
    static let exitQuiet = Duration.milliseconds(100)
    static let exitQuietLimit = Duration.seconds(1)

    private func handleProcessExit() async {
      guard !isFinalized else { return }
      exitCode = console.exitCode() ?? 1
      // The output ends only with the console. But the host draws what the child wrote on its own
      // pace, a frame at a time, and closing it at once lost the last lines of a child that wrote
      // and left at once (a batch file, measured on the runner), whatever the documentation says
      // of a final frame. It is closed once its output has been quiet for a few frames, as
      // node-pty waits after a child's exit; a stop does not wait, it has closed it already.
      let exitedAt = ContinuousClock.now
      while !isStopping, !console.isClosed {
        let now = ContinuousClock.now
        let lastOutput = max(reader.lastReadAt ?? exitedAt, exitedAt)
        if now - lastOutput >= Self.exitQuiet || now - exitedAt >= Self.exitQuietLimit { break }
        try? await Task.sleep(for: Self.statePollInterval)
      }
      console.close()
      endIfComplete()
    }

    private func endIfComplete() {
      guard isReaderFinished, let exitCode, !isFinalized else { return }
      finalize(with: .exited(code: exitCode), didReap: true)
    }

    private func waitForCompletion(within timeout: Duration) async -> Bool {
      let deadline = ContinuousClock.now + timeout
      while ContinuousClock.now < deadline {
        if currentState.isFinished { return true }
        try? await Task.sleep(for: Self.statePollInterval)
      }
      return currentState.isFinished
    }

    private func transition(to state: TerminalProcessState) {
      guard currentState != state else { return }
      currentState = state
      subscribers.stateChanged(state)
    }

    /// The job stays with the guard until the child has been seen to exit: a child whose end was
    /// never confirmed may still run, and the guard's `atexit` is then what stops it.
    private func finalize(with state: TerminalProcessState, didReap: Bool) {
      guard !isFinalized else { return }
      isFinalized = true
      writer.close()
      console.close()
      if didReap {
        console.release()
      }
      transition(to: state)
      subscribers.finishAll()
    }
  }

  /// Reads what the pseudo console draws, on a thread of its own: a pipe cannot be watched as a
  /// descriptor is, and a read blocks until the host writes or goes away.
  ///
  /// Back pressure as on the Mac: once more than `highWaterMark` bytes were handed over and not yet
  /// consumed, the thread stops reading until they fall under `lowWaterMark`; the pipe fills, the
  /// host stops, and so does the child's output. Memory stays bounded whatever the child writes.
  final class PseudoConsoleReader: @unchecked Sendable {
    private static let readBufferSize = 64 * 1_024
    private static let highWaterMark = 4 * 1_024 * 1_024
    private static let lowWaterMark = 1 * 1_024 * 1_024

    let events: AsyncStream<TerminalReadEvent>
    private let continuation: AsyncStream<TerminalReadEvent>.Continuation
    private let condition = NSCondition()
    private var outstandingByteCount = 0
    private var isSuspended = false
    private var isThrottling = true
    private var lastRead: ContinuousClock.Instant?

    /// When the host last wrote something.
    var lastReadAt: ContinuousClock.Instant? {
      condition.withLock { lastRead }
    }

    init(handle: HANDLE, threads: DedicatedThreads) {
      (events, continuation) = AsyncStream<TerminalReadEvent>.makeStream()
      // The pipe's end is this thread's alone, which closes it.
      nonisolated(unsafe) let handle = handle
      threads.start { [self] in
        read(handle)
      }
    }

    func didConsume(byteCount: Int) {
      condition.withLock {
        outstandingByteCount = max(0, outstandingByteCount - byteCount)
        if isSuspended, outstandingByteCount <= Self.lowWaterMark {
          isSuspended = false
          condition.broadcast()
        }
      }
    }

    /// Reads whatever the subscribers keep up with: a program being stopped cannot finish leaving
    /// while its output waits in the pipe.
    func stopThrottling() {
      condition.withLock {
        isThrottling = false
        isSuspended = false
        condition.broadcast()
      }
    }

    private func read(_ handle: HANDLE) {
      var buffer = [UInt8](repeating: 0, count: Self.readBufferSize)
      while true {
        var count: DWORD = 0
        let succeeded = buffer.withUnsafeMutableBytes { bytes in
          ReadFile(handle, bytes.baseAddress, DWORD(bytes.count), &count, nil)
        }
        // A broken pipe is the end: the console was closed and its host has left.
        guard succeeded else { break }
        guard count > 0 else { continue }
        condition.withLock {
          lastRead = .now
          outstandingByteCount += Int(count)
          if isThrottling, outstandingByteCount > Self.highWaterMark { isSuspended = true }
        }
        continuation.yield(.bytes(Array(buffer[0..<Int(count)])))
        condition.withLock {
          while isSuspended { condition.wait() }
        }
      }
      _ = CloseHandle(handle)
      continuation.yield(.endOfFile)
      continuation.finish()
    }
  }

  /// Writes the keyboard to the pseudo console, in order, on a thread of its own: a write that
  /// blocks never holds up the reader, nor the session.
  final class PseudoConsoleWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: [[UInt8]] = []
    private var isClosed = false

    init(handle: HANDLE, threads: DedicatedThreads) {
      // The pipe's end is this thread's alone, which closes it.
      nonisolated(unsafe) let handle = handle
      threads.start { [self] in
        run(handle)
      }
    }

    func write(_ bytes: [UInt8]) {
      guard !bytes.isEmpty else { return }
      condition.withLock {
        guard !isClosed else { return }
        pending.append(bytes)
        condition.signal()
      }
    }

    /// What is still queued is dropped, as on the Mac: the program it was for has left. A write
    /// under way ends with the console, whose host stops reading.
    func close() {
      condition.withLock {
        isClosed = true
        pending.removeAll()
        condition.signal()
      }
    }

    private func run(_ handle: HANDLE) {
      while true {
        let next: [UInt8]? = condition.withLock {
          while pending.isEmpty, !isClosed { condition.wait() }
          return isClosed ? nil : pending.removeFirst()
        }
        guard let next else { break }
        guard writeAll(next, to: handle) else { break }
      }
      _ = CloseHandle(handle)
    }

    private func writeAll(_ bytes: [UInt8], to handle: HANDLE) -> Bool {
      var offset = 0
      while offset < bytes.count {
        var written: DWORD = 0
        let succeeded = bytes.withUnsafeBytes { buffer in
          WriteFile(
            handle, buffer.baseAddress?.advanced(by: offset), DWORD(bytes.count - offset),
            &written, nil)
        }
        // The host is gone: nobody will read what is left.
        guard succeeded else { return false }
        offset += Int(written)
      }
      return true
    }
  }
#endif
