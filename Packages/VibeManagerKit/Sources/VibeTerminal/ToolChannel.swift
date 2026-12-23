import Dispatch
import Foundation
import VibeApplication
import VibeProcess

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// One end of the channel between the application and the bridges its agents start (#69): a
/// Unix-domain socket, or a named pipe on Windows (#505). Lines are its users' business: this
/// reads and writes bytes, blocking the calling thread.
///
/// One thread reads and one writes at a time. `close()` may be called from any other: it ends what
/// they wait for. The descriptor itself goes with the object, never under a call that uses it.
public final class ToolChannelConnection: @unchecked Sendable {
  private let channel: TerminalHostChannel
  #if os(Windows)
    private let closeEvent: HANDLE?
    private let readEvent: HANDLE?
    private let writeEvent: HANDLE?
  #endif

  init(_ channel: TerminalHostChannel) {
    self.channel = channel
    #if os(Windows)
      closeEvent = CreateEventW(nil, true, false, nil)
      readEvent = CreateEventW(nil, true, false, nil)
      writeEvent = CreateEventW(nil, true, false, nil)
    #elseif canImport(Darwin)
      var noSignal: Int32 = 1
      setsockopt(
        channel, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    #endif
  }

  deinit {
    #if os(Windows)
      CloseHandle(channel)
      for case let event? in [closeEvent, readEvent, writeEvent] { CloseHandle(event) }
    #else
      UnixSocket.close(channel)
    #endif
  }

  /// Connects to what listens at `address`, or `nil` when nothing does.
  public static func connect(to address: String) -> ToolChannelConnection? {
    #if os(Windows)
      NamedPipe.connect(to: address).map(ToolChannelConnection.init)
    #else
      UnixSocket.connect(to: address).map(ToolChannelConnection.init)
    #endif
  }

  public func isAccepted(by verifier: any TerminalHostPeerVerifier) -> Bool {
    verifier.accepts(peerOf: channel)
  }

  /// The process at the other end, as the system recorded it when the connection was made; `nil`
  /// for another user's.
  public func ownPeerProcessIdentifier() -> Int32? {
    #if canImport(Darwin)
      guard UnixSocket.peerUserIdentifier(of: channel) == getuid(),
        let token = UnixSocket.peerAuditToken(of: channel)
      else { return nil }
      // The pid is read from the audit token, which the kernel filled in at connection time.
      return pid_t(bitPattern: token.val.5)
    #elseif os(Windows)
      guard let peer = NamedPipe.peer(of: channel), let user = peer.user,
        user == WindowsAccount.currentUser
      else { return nil }
      return peer.processIdentifier
    #else
      guard let peer = UnixSocket.peerCredentials(of: channel), peer.user == getuid() else {
        return nil
      }
      return peer.process
    #endif
  }

  /// Reads what is there into `buffer`, waiting for some: the count, 0 at the end.
  public func read(into buffer: UnsafeMutableRawBufferPointer) -> Int {
    #if os(Windows)
      return overlapped(on: readEvent) {
        ReadFile(channel, buffer.baseAddress, DWORD(buffer.count), nil, $0)
      } ?? 0
    #else
      while true {
        let count = recv(channel, buffer.baseAddress, buffer.count, 0)
        if count < 0, errno == EINTR { continue }
        return max(count, 0)
      }
    #endif
  }

  /// Writes all of `data`; `false` when the other end is gone.
  @discardableResult
  public func write(_ data: Data) -> Bool {
    data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        guard let base = buffer.baseAddress else { return false }
        #if os(Windows)
          let written =
            overlapped(on: writeEvent) {
              WriteFile(channel, base + offset, DWORD(buffer.count - offset), nil, $0)
            } ?? 0
        #else
          #if canImport(Darwin)
            let flags: Int32 = 0
          #else
            let flags = Int32(MSG_NOSIGNAL)
          #endif
          let written = send(channel, base + offset, buffer.count - offset, flags)
          if written < 0, errno == EINTR { continue }
        #endif
        guard written > 0 else { return false }
        offset += written
      }
      return true
    }
  }

  /// Ends the connection in both directions. What was written before is still delivered.
  public func close() {
    #if os(Windows)
      if let closeEvent { _ = SetEvent(closeEvent) }
    #else
      _ = shutdown(channel, Int32(SHUT_RDWR))
    #endif
  }

  #if os(Windows)
    /// Starts an operation on the pipe and waits for it, or for the connection's closing: the
    /// bytes moved, or `nil`. The system has let go of the buffer in every case.
    private func overlapped(
      on event: HANDLE?, _ start: (UnsafeMutablePointer<OVERLAPPED>) -> Bool
    ) -> Int? {
      guard let event, let closeEvent, WaitForSingleObject(closeEvent, 0) != 0 else { return nil }
      let operation = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
      defer { operation.deallocate() }
      operation.initialize(to: OVERLAPPED())
      operation.pointee.hEvent = event
      _ = ResetEvent(event)
      guard start(operation) || GetLastError() == DWORD(ERROR_IO_PENDING) else { return nil }
      let handles: [HANDLE?] = [event, closeEvent]
      let result = handles.withUnsafeBufferPointer {
        WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, INFINITE)
      }
      var transferred: DWORD = 0
      if result != 0 { _ = CancelIoEx(channel, operation) }
      guard GetOverlappedResult(channel, operation, &transferred, result != 0), result == 0 else {
        return nil
      }
      return Int(transferred)
    }
  #endif
}

/// The application's listening end of the channel: hands over each connection until stopped.
public final class ToolChannelListener: @unchecked Sendable {
  private let address: String
  #if os(Windows)
    private let listener: NamedPipeListener
  #else
    private let descriptor: Int32
    private var source: (any DispatchSourceRead)?
  #endif

  /// Listens at `address`, or throws when another copy of the application, running on the same
  /// data, already does: it keeps it. A socket nobody answers on was left by a run that ended, and
  /// is replaced; a pipe goes with the process that made it.
  public init(address: String) throws {
    self.address = address
    #if os(Windows)
      listener = try NamedPipeListener(name: address)
    #else
      if let other = UnixSocket.connect(to: address) {
        UnixSocket.close(other)
        throw POSIXError(.EADDRINUSE)
      }
      unlink(address)
      descriptor = try UnixSocket.listen(at: address)
    #endif
  }

  /// Starts accepting, once. `admit` is called on a thread or a queue of the listener's own.
  public func start(_ admit: @escaping @Sendable (ToolChannelConnection) -> Void) {
    #if os(Windows)
      listener.start { admit(ToolChannelConnection($0)) }
    #else
      let descriptor = descriptor
      let source = DispatchSource.makeReadSource(
        fileDescriptor: descriptor, queue: DispatchQueue(label: "vibe.browser.accept"))
      source.setEventHandler {
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { return }
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        admit(ToolChannelConnection(client))
      }
      source.setCancelHandler { UnixSocket.close(descriptor) }
      source.resume()
      self.source = source
    #endif
  }

  /// Stops listening. A connection already handed over is not affected.
  public func stop() {
    #if os(Windows)
      listener.cancel()
    #else
      source?.cancel()
      source = nil
      unlink(address)
    #endif
  }
}
