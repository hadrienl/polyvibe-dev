import Foundation

/// What listens for the gateway's connections, and the connections it accepts (#489).
///
/// The HTTP of `GatewayHTTPServer` — reading a request, answering it, streaming — is the same on
/// every platform; only accepting, reading, writing and closing differ. The Mac keeps
/// `Network.framework` (`NetworkGatewayListener`); Windows and Linux use sockets
/// (`SocketGatewayListener`), Winsock or BSD. Every one listens on `127.0.0.1` and nowhere else.
protocol GatewayListener: Sendable {
  /// Starts listening and returns the port actually bound. Each accepted connection is handed to
  /// `accept`, not started: the handler arms its failure signal, then starts it.
  func start(accept: @escaping @Sendable (any GatewayChannel) -> Void) async throws -> UInt16

  /// Stops accepting and gives the port back. The connections already accepted go on.
  func stop()
}

/// One accepted connection.
protocol GatewayChannel: Sendable {
  /// Called once, when the connection fails or the peer resets it: the turn it carries is
  /// cancelled. A failure before the action is set runs it as soon as it is.
  var failed: GatewayFailureSignal { get }

  func start()

  /// How long the whole request may take to arrive, from `start()`; `nil` for no limit, as on the
  /// Mac, where no thread is held per connection.
  var requestDeadline: Duration? { get }

  /// The next bytes, at most `maximumLength`; `nil` once the peer closed or the connection failed.
  func receive(maximumLength: Int) async -> Data?

  /// Returns once the bytes are handed to the network; `false` when the connection failed.
  @discardableResult
  func send(_ data: Data) async -> Bool

  /// Sends what is left, ends the stream, and closes.
  func finish() async

  /// Closes at once, without an answer.
  func cancel()
}

/// Fires its action once, whether the failure comes before or after the action is set.
final class GatewayFailureSignal: @unchecked Sendable {
  private let lock = NSLock()
  private var fired = false
  private var action: (@Sendable () -> Void)?

  func set(_ action: @escaping @Sendable () -> Void) {
    lock.lock()
    if fired {
      lock.unlock()
      action()
      return
    }
    self.action = action
    lock.unlock()
  }

  func fire() {
    lock.lock()
    guard !fired else {
      lock.unlock()
      return
    }
    fired = true
    let action = self.action
    self.action = nil
    lock.unlock()
    action?()
  }
}

/// One connection: its request read, handed to the handler, its answer written, then closed.
enum GatewayConnection {
  /// What is read before a request parses: its head, its largest body, and the chunk framing
  /// around it. A client that sends more without the request ever completing — chunk extensions
  /// without end — is answered 413 rather than buffered.
  static let maximumBufferedBytes =
    GatewayHTTPServer.maximumRequestBytes + 8 * 1_024 * 1_024

  static func serve(_ channel: any GatewayChannel, handler: any GatewayRequestHandling) {
    // Started first: its reads are asked for once the connection runs, as before #489.
    channel.start()
    let clock = ContinuousClock()
    let deadline = channel.requestDeadline.map { clock.now + $0 }
    let handling = Task {
      var buffer = Data()
      while true {
        guard let data = await channel.receive(maximumLength: 256 * 1_024) else {
          channel.cancel()
          return
        }
        // A client that trickles its request does not keep its thread past the deadline.
        if let deadline, clock.now > deadline {
          channel.cancel()
          return
        }
        buffer.append(data)
        guard buffer.count <= maximumBufferedBytes else {
          await reject(channel, status: 413)
          return
        }
        switch HTTPRequestParser.parse(buffer) {
        case .complete(let request):
          let writer = ConnectionWriter(channel: channel)
          await handler.handle(request, writer: writer)
          await writer.finish()
          return
        case .invalid:
          await reject(channel, status: 400)
          return
        case .tooLarge:
          await reject(channel, status: 413)
          return
        case .incomplete:
          continue
        }
      }
    }
    // A harness that goes away — Escape in Claude Code, its own timeout — cancels the turn it
    // asked for: the gateway stops reading the endpoint, and stops paying for its tokens.
    channel.failed.set { handling.cancel() }
  }

  private static func reject(_ channel: any GatewayChannel, status: Int) async {
    let head =
      "HTTP/1.1 \(status) \(HTTPStatus.reason(status))\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
    await channel.send(Data(head.utf8))
    await channel.finish()
  }
}

/// Writes an answer on a connection, waiting for each piece to be handed to the network: a harness
/// that reads slowly slows the gateway, which slows its reading of the endpoint, rather than
/// letting an answer pile up in memory.
actor ConnectionWriter: GatewayResponseWriter {
  private let channel: any GatewayChannel
  private var started = false
  private var finished = false

  init(channel: any GatewayChannel) {
    self.channel = channel
  }

  func start(status: Int, headers: [String: String]) async {
    guard !started else { return }
    started = true
    var head = "HTTP/1.1 \(status) \(HTTPStatus.reason(status))\r\n"
    var headers = headers
    headers["connection"] = "close"
    for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
      head += "\(name): \(value)\r\n"
    }
    head += "\r\n"
    await channel.send(Data(head.utf8))
  }

  func write(_ data: Data) async {
    guard !finished, !data.isEmpty else { return }
    if !started { await start(status: 200, headers: [:]) }
    await channel.send(data)
  }

  func finish() async {
    guard !finished else { return }
    if !started { await start(status: 500, headers: ["content-length": "0"]) }
    finished = true
    await channel.finish()
  }
}
