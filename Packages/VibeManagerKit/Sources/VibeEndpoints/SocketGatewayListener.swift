#if !canImport(Network)
  import Foundation
  #if os(Windows)
    import WinSDK
  #elseif canImport(Glibc)
    import Glibc
  #endif

  /// The listener of Windows and Linux (#489): a TCP socket bound to `127.0.0.1`, never to every
  /// interface, and a thread of its own that accepts. Winsock and BSD sockets differ only in the
  /// few calls of `GatewaySocket`; the rest is one code.
  ///
  /// Each connection gets a thread of its own, which reads its request and writes its answer with
  /// blocking calls: libdispatch outside Apple's platforms adds threads only slowly when they
  /// block (ADR 0047, « Processes »). A connection's thread waits on the harness when it reads
  /// slowly, which slows the gateway's reading of the endpoint, as on the Mac.
  final class SocketGatewayListener: GatewayListener, @unchecked Sendable {
    /// More connections at once than any number of sessions makes: beyond, a connection is closed
    /// as soon as accepted, rather than given a thread.
    static let maximumConnections = 256
    /// How long `stop()` waits, at most, for the thread that accepts to see it.
    static let acceptTick: Int32 = 50

    private let port: UInt16
    private let lock = NSLock()
    // Under `lock`.
    private var socket: GatewaySocket.Handle?
    private var stopping = false
    private var acceptorDone: DispatchSemaphore?
    private let connections = ConnectionCount()

    init(port: UInt16) {
      self.port = port
    }

    deinit {
      stop()
    }

    func start(accept: @escaping @Sendable (any GatewayChannel) -> Void) async throws -> UInt16 {
      let listening = try GatewaySocket.listenOnLoopback(port: port)
      let bound: UInt16
      do {
        bound = try GatewaySocket.localPort(listening)
      } catch {
        GatewaySocket.close(listening)
        throw error
      }
      guard let done = register(listening) else {
        GatewaySocket.close(listening)
        throw GatewayHTTPServer.ServerError.couldNotListen("already started or stopped")
      }
      let connections = self.connections
      let thread = Thread { [weak self] in
        defer {
          GatewaySocket.close(listening)
          done.signal()
        }
        while self?.isStopping() == false {
          guard GatewaySocket.waitReadable(listening, milliseconds: Self.acceptTick) else {
            continue
          }
          guard let accepted = GatewaySocket.accept(listening) else {
            // Out of descriptors, say: the connection stays queued and the socket readable, so
            // wait a tick rather than spin.
            Thread.sleep(forTimeInterval: Double(Self.acceptTick) / 1_000)
            continue
          }
          guard connections.enter(limit: Self.maximumConnections) else {
            GatewaySocket.close(accepted)
            continue
          }
          accept(SocketGatewayChannel(socket: accepted, connections: connections))
        }
      }
      thread.name = "Gateway listener"
      thread.start()
      return bound
    }

    /// The listening socket kept, and the semaphore its thread signals once it closed it; `nil`
    /// when already started or stopped.
    private func register(_ listening: GatewaySocket.Handle) -> DispatchSemaphore? {
      lock.lock()
      defer { lock.unlock() }
      guard socket == nil, !stopping else { return nil }
      socket = listening
      let done = DispatchSemaphore(value: 0)
      acceptorDone = done
      return done
    }

    private func isStopping() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return stopping
    }

    /// Returns once the listening socket is closed: the same port can be listened on again at
    /// once.
    func stop() {
      lock.lock()
      stopping = true
      let done = acceptorDone
      lock.unlock()
      // Every caller waits, a second one too; the semaphore is signalled again for the next.
      done?.wait()
      done?.signal()
    }
  }

  /// How many connections are open, to bound their threads.
  private final class ConnectionCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func enter(limit: Int) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard count < limit else { return false }
      count += 1
      return true
    }

    func leave() {
      lock.lock()
      count -= 1
      lock.unlock()
    }
  }

  /// A connection served by a thread of its own: each read and write is a job run there in order.
  private final class SocketGatewayChannel: GatewayChannel, @unchecked Sendable {
    /// A request that stops arriving for this long is dropped: a harness sends its request at
    /// once, and a thread is not kept for a client that never ends it.
    static let requestIdleSeconds = 120

    let failed = GatewayFailureSignal()
    /// Each read waits at most `requestIdleSeconds`; the whole request, at most as long.
    let requestDeadline: Duration? = .seconds(requestIdleSeconds)
    private let socket: GatewaySocket.Handle
    private let connections: ConnectionCount
    private let condition = NSCondition()
    // Under `condition`.
    private var jobs: [() -> Void] = []
    private var closed = false

    init(socket: GatewaySocket.Handle, connections: ConnectionCount) {
      self.socket = socket
      self.connections = connections
    }

    func start() {
      GatewaySocket.configureAccepted(socket, receiveTimeoutSeconds: Self.requestIdleSeconds)
      let thread = Thread { [self] in run() }
      thread.name = "Gateway connection"
      thread.start()
    }

    private func run() {
      while true {
        condition.lock()
        while jobs.isEmpty && !closed { condition.wait() }
        if jobs.isEmpty {
          condition.unlock()
          break
        }
        let job = jobs.removeFirst()
        condition.unlock()
        job()
      }
      GatewaySocket.close(socket)
      connections.leave()
    }

    /// Runs `body` on the connection's thread; `fallback` once it is closed.
    private func perform<T: Sendable>(_ fallback: T, _ body: @escaping () -> T) async -> T {
      await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        condition.lock()
        guard !closed else {
          condition.unlock()
          continuation.resume(returning: fallback)
          return
        }
        jobs.append { continuation.resume(returning: body()) }
        condition.signal()
        condition.unlock()
      }
    }

    private func close() {
      condition.lock()
      closed = true
      condition.signal()
      condition.unlock()
    }

    func receive(maximumLength: Int) async -> Data? {
      await perform(nil) { [self] in
        switch GatewaySocket.receive(socket, maximumLength: maximumLength) {
        case .data(let data): return data
        case .closed: return nil
        case .failed:
          failed.fire()
          return nil
        }
      }
    }

    func send(_ data: Data) async -> Bool {
      await perform(false) { [self] in
        guard GatewaySocket.sendAll(socket, data) else {
          failed.fire()
          return false
        }
        return true
      }
    }

    func finish() async {
      await perform(()) { [self] in GatewaySocket.closeGracefully(socket) }
      close()
    }

    func cancel() {
      close()
    }
  }

  /// The few calls where Winsock and BSD sockets differ.
  enum GatewaySocket {
    #if os(Windows)
      typealias Handle = SOCKET
    #else
      typealias Handle = Int32
    #endif

    enum Received {
      case data(Data)
      case closed
      case failed
    }

    /// 127.0.0.1 in host order.
    private static let loopback: UInt32 = 0x7F00_0001
    /// `IPPROTO_TCP` and `TCP_NODELAY`, the same numbers on every system; their imported types
    /// are not.
    private static let tcpLevel: Int32 = 6
    private static let noDelay: Int32 = 1

    #if os(Windows)
      private static let started: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
      }()

      /// `SO_EXCLUSIVEADDRUSE`, `~SO_REUSEADDR` in `winsock2.h`, a macro Swift does not import.
      /// `SO_REUSEADDR` would let another program bind the same port and take the connections.
      private static let exclusiveAddressUse: Int32 = ~Int32(SO_REUSEADDR)

      private static func lastError() -> String { "WSA error \(WSAGetLastError())" }
    #else
      private static func lastError() -> String { String(cString: strerror(errno)) }
    #endif

    /// A listening socket on `127.0.0.1:port`, not inherited by child processes; port 0 lets the
    /// system choose.
    static func listenOnLoopback(port: UInt16) throws -> Handle {
      try listen(address: loopback, port: port)
    }

    #if DEBUG
      /// Every interface, for the test that tells a refused connection from a firewall (#489).
      /// Debug builds only: the gateway never listens there.
      static func listenOnEveryInterfaceForTests(port: UInt16) throws -> Handle {
        try listen(address: 0, port: port)
      }
    #endif

    /// A listening socket on `address:port`, `address` in host order.
    private static func listen(address host: UInt32, port: UInt16) throws -> Handle {
      func failure(_ step: String) -> GatewayHTTPServer.ServerError {
        .couldNotListen("\(step): \(lastError())")
      }
      #if os(Windows)
        guard started else { throw failure("WSAStartup") }
        let handle = WSASocketW(
          AF_INET, SOCK_STREAM, 0, nil, 0, DWORD(WSA_FLAG_NO_HANDLE_INHERIT))
        guard handle != INVALID_SOCKET else { throw failure("socket") }
        guard setOption(handle, level: SOL_SOCKET, name: exclusiveAddressUse, value: 1) else {
          let error = failure("SO_EXCLUSIVEADDRUSE")
          close(handle)
          throw error
        }
      #else
        let handle = Glibc.socket(
          AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard handle >= 0 else { throw failure("socket") }
        // On Linux it lets the port be listened on again while connections it served are in
        // TIME_WAIT, as `allowLocalEndpointReuse` on the Mac; it never lets two sockets listen
        // on the same port.
        guard setOption(handle, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1) else {
          let error = failure("SO_REUSEADDR")
          close(handle)
          throw error
        }
      #endif
      var address = sockaddr_in()
      address.sin_family = numericCast(AF_INET)
      address.sin_port = port.bigEndian
      #if os(Windows)
        address.sin_addr.S_un.S_addr = host.bigEndian
      #else
        address.sin_addr.s_addr = host.bigEndian
      #endif
      let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(handle, $0, numericCast(MemoryLayout<sockaddr_in>.size))
        }
      }
      guard bound == 0 else {
        let error = failure("bind")
        close(handle)
        throw error
      }
      #if os(Windows)
        let listening = WinSDK.listen(handle, SOMAXCONN)
      #else
        let listening = Glibc.listen(handle, SOMAXCONN)
      #endif
      guard listening == 0 else {
        let error = failure("listen")
        close(handle)
        throw error
      }
      return handle
    }

    static func localPort(_ handle: Handle) throws -> UInt16 {
      var address = sockaddr_in()
      #if os(Windows)
        var length = Int32(MemoryLayout<sockaddr_in>.size)
      #else
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      #endif
      let result = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          getsockname(handle, $0, &length)
        }
      }
      guard result == 0 else {
        throw GatewayHTTPServer.ServerError.couldNotListen("getsockname: \(lastError())")
      }
      return UInt16(bigEndian: address.sin_port)
    }

    /// Whether something can be read — a connection to accept, bytes, or the end — within
    /// `milliseconds`.
    static func waitReadable(_ handle: Handle, milliseconds: Int32) -> Bool {
      #if os(Windows)
        var entry = WSAPOLLFD(fd: handle, events: Int16(POLLRDNORM), revents: 0)
        return WSAPoll(&entry, 1, milliseconds) > 0
      #else
        var entry = pollfd(fd: handle, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, milliseconds) > 0
      #endif
    }

    static func accept(_ handle: Handle) -> Handle? {
      #if os(Windows)
        let accepted = WinSDK.accept(handle, nil, nil)
        guard accepted != INVALID_SOCKET else { return nil }
        // Accepted sockets take the listening socket's attributes; said again, so that no child
        // process ever inherits a connection.
        _ = SetHandleInformation(
          HANDLE(bitPattern: UInt(accepted)), DWORD(HANDLE_FLAG_INHERIT), 0)
        return accepted
      #else
        // `accept4` is not in Swift's Glibc module. The application's children are started with
        // every descriptor but three closed (ADR 0047, « Processes »), so the moment before
        // `FD_CLOEXEC` leaks nothing to them.
        let accepted = Glibc.accept(handle, nil, nil)
        guard accepted >= 0 else { return nil }
        _ = fcntl(accepted, F_SETFD, FD_CLOEXEC)
        return accepted
      #endif
    }

    /// No delay on small writes, which a stream is made of; reads bounded in time while the
    /// request arrives.
    static func configureAccepted(_ handle: Handle, receiveTimeoutSeconds: Int) {
      _ = setOption(handle, level: tcpLevel, name: noDelay, value: 1)
      #if os(Windows)
        var timeout = DWORD(receiveTimeoutSeconds * 1_000)
        _ = withUnsafeBytes(of: &timeout) {
          setsockopt(
            handle, SOL_SOCKET, SO_RCVTIMEO, $0.baseAddress?.assumingMemoryBound(to: CChar.self),
            Int32($0.count))
        }
      #else
        var timeout = timeval(tv_sec: receiveTimeoutSeconds, tv_usec: 0)
        _ = setsockopt(
          handle, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      #endif
    }

    static func receive(_ handle: Handle, maximumLength: Int) -> Received {
      var data = Data(count: maximumLength)
      while true {
        let count = data.withUnsafeMutableBytes { buffer -> Int in
          #if os(Windows)
            Int(
              recv(
                handle, buffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                Int32(buffer.count), 0))
          #else
            recv(handle, buffer.baseAddress, buffer.count, 0)
          #endif
        }
        if count > 0 {
          data.count = count
          return .data(data)
        }
        if count == 0 { return .closed }
        #if !os(Windows)
          if errno == EINTR { continue }
        #endif
        return .failed
      }
    }

    /// Every byte, or `false` once the connection failed.
    static func sendAll(_ handle: Handle, _ data: Data) -> Bool {
      data.withUnsafeBytes { buffer -> Bool in
        guard var pointer = buffer.baseAddress else { return true }
        var remaining = buffer.count
        while remaining > 0 {
          #if os(Windows)
            let sent = Int(
              send(
                handle, pointer.assumingMemoryBound(to: CChar.self), Int32(min(remaining, 1 << 30)),
                0))
          #else
            // Never SIGPIPE for a harness gone: an error, which cancels its turn.
            let sent = send(handle, pointer, remaining, Int32(MSG_NOSIGNAL))
            if sent < 0 && errno == EINTR { continue }
          #endif
          guard sent > 0 else { return false }
          pointer += sent
          remaining -= sent
        }
        return true
      }
    }

    /// Ends the answer, then waits a moment for the harness to close its side: closing a socket
    /// with unread bytes in it resets the connection, and a reset may drop the end of the answer.
    static func closeGracefully(_ handle: Handle) {
      #if os(Windows)
        _ = shutdown(handle, SD_SEND)
      #else
        _ = shutdown(handle, Int32(SHUT_WR))
      #endif
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(1)
      var drained = 0
      while clock.now < deadline, drained < 1_024 * 1_024 {
        guard waitReadable(handle, milliseconds: 100) else { continue }
        guard case .data(let data) = receive(handle, maximumLength: 64 * 1_024) else { break }
        drained += data.count
      }
    }

    static func close(_ handle: Handle) {
      #if os(Windows)
        _ = closesocket(handle)
      #else
        _ = Glibc.close(handle)
      #endif
    }

    private static func setOption(_ handle: Handle, level: Int32, name: Int32, value: Int32) -> Bool
    {
      var value = value
      #if os(Windows)
        return withUnsafeBytes(of: &value) {
          setsockopt(
            handle, level, name, $0.baseAddress?.assumingMemoryBound(to: CChar.self),
            Int32($0.count))
        } == 0
      #else
        return setsockopt(handle, level, name, &value, socklen_t(MemoryLayout<Int32>.size)) == 0
      #endif
    }
  }
#endif
