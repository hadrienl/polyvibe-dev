#if os(Windows)
  import Dispatch
  import Foundation
  import WinSDK

  private let waitObject0: DWORD = 0
  private let waitTimeout: DWORD = 0x0000_0102

  /// One connection to or from the terminal host over a named pipe (#502): the socket's contract,
  /// with Windows' overlapped reads and writes.
  ///
  /// Reading runs on a thread of its own and hands whole frames to a single stream, so they are
  /// consumed in the order they arrived. Writing runs on a serial queue, so frames leave in the
  /// order they were sent, and a peer that stops reading blocks the writer, never the reader. Both
  /// wait on their own event and on the connection's closing: a pipe handle opened for overlapped
  /// work lets a read and a write be pending together, which a plain one would serialise.
  final class TerminalHostConnection: @unchecked Sendable {
    private static let readBufferSize = 64 * 1_024
    /// How long a closing connection waits for a peer that reads nothing, before dropping the rest.
    private static let drainLimit: Duration = .seconds(2)

    let descriptor: HANDLE
    let frames: AsyncStream<TerminalHostFrame>

    private let continuation: AsyncStream<TerminalHostFrame>.Continuation
    private let writeQueue = DispatchQueue(label: "com.hadrienl.VibeManager.terminal-host.write")
    /// Set once the connection is closing: the reader and the writer stop waiting on the pipe.
    private let closeEvent: HANDLE
    /// The writer's, only ever touched on the write queue.
    private let writeOverlapped: UnsafeMutablePointer<OVERLAPPED>
    private let lock = NSLock()
    private var isClosed = false
    /// Set while closing: until then a peer that reads nothing is waited for, since it may only be
    /// paused — the application under a debugger — and giving up would read as its crash.
    private var drainDeadline: ContinuousClock.Instant?

    init(descriptor: HANDLE) {
      self.descriptor = descriptor
      closeEvent = CreateEventW(nil, true, false, nil)
      writeOverlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
      writeOverlapped.initialize(to: OVERLAPPED())
      writeOverlapped.pointee.hEvent = CreateEventW(nil, true, false, nil)

      var streamContinuation: AsyncStream<TerminalHostFrame>.Continuation?
      frames = AsyncStream { streamContinuation = $0 }
      guard let streamContinuation else {
        preconditionFailure("AsyncStream did not provide a continuation")
      }
      continuation = streamContinuation

      let thread = Thread { [self] in readUntilClosed() }
      thread.name = "com.hadrienl.VibeManager.terminal-host.read"
      thread.start()
    }

    /// Once the reader has closed the pipe and nothing can be written any more.
    deinit {
      CloseHandle(closeEvent)
      if let event = writeOverlapped.pointee.hEvent { CloseHandle(event) }
      writeOverlapped.deallocate()
    }

    /// Queues a frame and returns at once. Order with every other send is kept.
    func send(_ frame: TerminalHostFrame) {
      let bytes = frame.encoded
      writeQueue.async { [weak self] in
        self?.writeAll(bytes)
      }
    }

    /// Queues a frame and returns once it has left, or once the connection is known to be gone.
    @discardableResult
    func sendAndWait(_ frame: TerminalHostFrame) async -> Bool {
      let bytes = frame.encoded
      return await withCheckedContinuation { continuation in
        writeQueue.async { [weak self] in
          continuation.resume(returning: self?.writeAll(bytes) ?? false)
        }
      }
    }

    /// Ends the connection once every frame already sent has left — or could not, within its
    /// bound. See the socket's connection for why a departure must not be cut off by its close.
    func closeAfterPendingWrites() async {
      lock.withLock { drainDeadline = ContinuousClock.now + Self.drainLimit }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        writeQueue.async { continuation.resume() }
      }
      close()
    }

    /// Ends the connection in both directions, dropping whatever is still queued. The stream of
    /// frames finishes when the reader sees it.
    func close() {
      lock.withLock { isClosed = true }
      _ = SetEvent(closeEvent)
    }

    private var closed: Bool {
      lock.withLock { isClosed }
    }

    /// Waits for an overlapped operation on the pipe, or for the connection to close. Gives up,
    /// cancelling it, when the connection closes or when `giveUp` says so at a quarter-second
    /// tick; in every case the system has let go of the buffer and of `overlapped` on return.
    private func complete(
      _ overlapped: UnsafeMutablePointer<OVERLAPPED>, giveUp: () -> Bool = { false }
    ) -> DWORD? {
      guard let event = overlapped.pointee.hEvent else { return nil }
      let handles: [HANDLE?] = [event, closeEvent]
      var transferred: DWORD = 0
      while true {
        let result = handles.withUnsafeBufferPointer {
          WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, 250)
        }
        if result == waitObject0 {
          return GetOverlappedResult(descriptor, overlapped, &transferred, false)
            ? transferred : nil
        }
        if result == waitTimeout, !giveUp() { continue }
        _ = CancelIoEx(descriptor, overlapped)
        _ = GetOverlappedResult(descriptor, overlapped, &transferred, true)
        return nil
      }
    }

    @discardableResult
    private func writeAll(_ bytes: [UInt8]) -> Bool {
      var offset = 0
      while offset < bytes.count {
        guard !closed, let event = writeOverlapped.pointee.hEvent else { return false }
        writeOverlapped.initialize(to: OVERLAPPED())
        writeOverlapped.pointee.hEvent = event
        _ = ResetEvent(event)
        // The bytes stay where they are until the write has completed or been cancelled: the wait
        // is inside the closure that lends them.
        let written: DWORD? = bytes[offset...].withUnsafeBytes { buffer in
          let started = WriteFile(
            descriptor, buffer.baseAddress, DWORD(buffer.count), nil, writeOverlapped)
          guard started || GetLastError() == DWORD(ERROR_IO_PENDING) else { return nil }
          // The peer is not reading. Waiting here is the back pressure: the writer is its own
          // queue, so nothing else stalls behind it. Once closing, not for ever: the departure
          // must leave.
          return complete(writeOverlapped) { [self] in
            guard let deadline = lock.withLock({ drainDeadline }) else { return false }
            return ContinuousClock.now > deadline
          }
        }
        guard let written, written > 0 else {
          close()
          return false
        }
        offset += Int(written)
      }
      return true
    }

    private func readUntilClosed() {
      let buffer = UnsafeMutableRawPointer.allocate(
        byteCount: Self.readBufferSize, alignment: MemoryLayout<UInt64>.alignment)
      let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
      let event = CreateEventW(nil, true, false, nil)
      var decoder = TerminalHostFrameDecoder()
      defer {
        finish()
        if let event { CloseHandle(event) }
        overlapped.deallocate()
        buffer.deallocate()
      }
      guard let event else { return }
      while !closed {
        overlapped.initialize(to: OVERLAPPED())
        overlapped.pointee.hEvent = event
        _ = ResetEvent(event)
        let started = ReadFile(descriptor, buffer, DWORD(Self.readBufferSize), nil, overlapped)
        guard started || GetLastError() == DWORD(ERROR_IO_PENDING),
          let count = complete(overlapped)
        else { return }
        guard count > 0 else { continue }
        do {
          let bytes = UnsafeRawBufferPointer(start: buffer, count: Int(count))
          for frame in try decoder.append(bytes) {
            continuation.yield(frame)
          }
        } catch {
          // A frame that cannot be read means the two ends no longer agree on where frames
          // begin, and nothing after it can be trusted either.
          return
        }
      }
    }

    /// On the reader's thread, once: the pipe is closed once nothing can write to it any more,
    /// since a handle closed under a pending write could be reused and receive bytes meant for
    /// this one.
    private func finish() {
      close()
      continuation.finish()
      writeQueue.sync {}
      CloseHandle(descriptor)
    }
  }
#endif
