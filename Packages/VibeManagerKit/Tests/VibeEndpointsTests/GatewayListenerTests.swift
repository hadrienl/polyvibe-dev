import Foundation
import Testing

@testable import VibeEndpoints

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Answers with a few pieces, apart in time, or streams until the harness goes away.
private actor StreamingHandler: GatewayRequestHandling {
  private(set) var requests: [GatewayHTTPRequest] = []
  private(set) var cancelled = false

  func handle(_ request: GatewayHTTPRequest, writer: any GatewayResponseWriter) async {
    requests.append(request)
    await writer.start(status: 200, headers: ["content-type": "text/event-stream"])
    if request.path == "/forever" {
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(20)
      while clock.now < deadline {
        if Task.isCancelled {
          cancelled = true
          return
        }
        await writer.write(Data("data: tick\n\n".utf8))
        try? await Task.sleep(for: .milliseconds(50))
      }
      return
    }
    for piece in ["data: one\n\n", "data: two\n\n", "data: three\n\n"] {
      await writer.write(Data(piece.utf8))
      try? await Task.sleep(for: .milliseconds(20))
    }
  }
}

/// Opened once, by the test.
private actor Gate {
  private var opened = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func open() {
    opened = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }

  func wait() async {
    if opened { return }
    await withCheckedContinuation { waiters.append($0) }
  }
}

/// Writes a first piece, waits for the gate, then a second.
private struct GatedHandler: GatewayRequestHandling {
  let gate: Gate

  func handle(_ request: GatewayHTTPRequest, writer: any GatewayResponseWriter) async {
    await writer.start(status: 200, headers: ["content-type": "text/event-stream"])
    await writer.write(Data("data: first\n\n".utf8))
    await gate.wait()
    await writer.write(Data("data: second\n\n".utf8))
  }
}

/// What a data task received so far, piece by piece.
private final class ChunkReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var received = Data()

  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: received, as: UTF8.self)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    received.append(data)
    lock.unlock()
  }

  func wait(until condition: (String) -> Bool, seconds: Int) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
      if condition(text) { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition(text)
  }
}

/// The listener under the gateway's HTTP, on every platform (#489): `Network.framework` on the Mac,
/// sockets on Windows and Linux.
@Suite("The gateway's listener", .serialized)
struct GatewayListenerTests {
  private func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 30
    return URLSession(configuration: configuration)
  }

  private func post(_ url: URL, body: String) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Data(body.utf8)
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    return request
  }

  @Test("A request is read whole and its answer arrives in all its pieces")
  func servesAStream() async throws {
    let handler = StreamingHandler()
    let server = try GatewayHTTPServer(port: 0, handler: handler)
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/s/token/v1/messages?beta=true"))
    let (data, response) = try await session().data(for: post(url, body: #"{"stream":true}"#))
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(String(decoding: data, as: UTF8.self) == "data: one\n\ndata: two\n\ndata: three\n\n")
    let request = try #require(await handler.requests.first)
    #expect(request.method == "POST")
    #expect(request.path == "/s/token/v1/messages")
    #expect(request.query == "beta=true")
    #expect(request.body == Data(#"{"stream":true}"#.utf8))
  }

  @Test("Each piece of an answer reaches the harness before the next is written")
  func streamsPieceByPiece() async throws {
    let gate = Gate()
    let server = try GatewayHTTPServer(port: 0, handler: GatedHandler(gate: gate))
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/"))
    let receiver = ChunkReceiver()
    let session = URLSession(
      configuration: .ephemeral, delegate: receiver, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    session.dataTask(with: post(url, body: "{}")).resume()
    // The second piece is written only once the first has arrived: an answer held back until the
    // end would never get here.
    let first = await receiver.wait(until: { $0.contains("data: first") }, seconds: 10)
    #expect(first, "the first piece did not arrive before the answer ended")
    #expect(!receiver.text.contains("data: second"))
    await gate.open()
    #expect(await receiver.wait(until: { $0.contains("data: second") }, seconds: 10))
  }

  @Test("Listening on 127.0.0.1 only: the machine's other addresses and ::1 are refused")
  func loopbackOnly() async throws {
    let server = try GatewayHTTPServer(port: 0, handler: StreamingHandler())
    let port = try await server.start()
    defer { server.stop() }
    let session = session()
    // The loopback answers…
    let local = try #require(URL(string: "http://127.0.0.1:\(port)/"))
    let (_, response) = try await session.data(for: post(local, body: "{}"))
    #expect((response as? HTTPURLResponse)?.statusCode == 200)

    // …another machine reaches this one by an address of its network: the same connection made
    // to it is refused — a reset, not a silence a firewall could explain.
    let addresses = Host.current().addresses.filter {
      $0.contains(".") && !$0.hasPrefix("127.") && !$0.hasPrefix("169.254.")
    }
    #expect(!addresses.isEmpty, "no address but the loopback to try")
    #if os(Windows)
      // Windows' firewall drops what reaches a closed port rather than reset it: a timeout there
      // proves something only if the same address answers a listener on every interface, started
      // by this same process.
      let control = try ControlServer()
      defer { control.stop() }
    #endif
    for address in addresses {
      let remote = try #require(URL(string: "http://\(address):\(port)/"))
      do {
        _ = try await session.data(for: post(remote, body: "{}"))
        Issue.record("the gateway answered on \(address)")
      } catch let error as URLError {
        #if os(Windows)
          #expect([.cannotConnectToHost, .timedOut].contains(error.code), "\(address): \(error.code)")
          let reachable = try #require(URL(string: "http://\(address):\(control.port)/"))
          let (_, answer) = try await session.data(for: post(reachable, body: "{}"))
          #expect((answer as? HTTPURLResponse)?.statusCode == 204, "\(address) unreachable")
        #else
          #expect(error.code == .cannotConnectToHost, "\(address): \(error.code)")
        #endif
      }
    }
    // Nor on IPv6's loopback, which the listener never binds. swift-corelibs-foundation's
    // URLSession refuses a bracketed address as a bad URL, which would prove nothing: outside the
    // Mac, the real curl of Scripts/ci/gateway-smoke.py checks ::1.
    #if canImport(Darwin)
      let ipv6 = try #require(URL(string: "http://[::1]:\(port)/"))
      do {
        _ = try await session.data(for: post(ipv6, body: "{}"))
        Issue.record("the gateway answered on ::1")
      } catch let error as URLError {
        #expect(error.code == .cannotConnectToHost, "::1: \(error.code)")
      }
    #endif
  }

  @Test("Stopped after serving, its port can be listened on again at once")
  func stopFreesThePort() async throws {
    let first = try GatewayHTTPServer(port: 0, handler: StreamingHandler())
    let port = try await first.start()
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/"))
    // A connection served first: the gateway closes it, and it stays in TIME_WAIT on this port.
    _ = try await session().data(for: post(url, body: "{}"))
    first.stop()

    // Sockets close when `stop()` returns; Network.framework cancels its listener a moment
    // later.
    #if canImport(Network)
      let attempts = 50
    #else
      let attempts = 1
    #endif
    var again: GatewayHTTPServer?
    for attempt in 1...attempts {
      let server = try GatewayHTTPServer(port: port, handler: StreamingHandler())
      if (try? await server.start()) == port {
        again = server
        break
      }
      server.stop()
      if attempt < attempts { try await Task.sleep(for: .milliseconds(100)) }
    }
    let server = try #require(again, "port \(port) still taken")
    defer { server.stop() }
    let (_, response) = try await session().data(for: post(url, body: "{}"))
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
  }

  @Test("Two listeners never share a port")
  func exclusivePort() async throws {
    let first = try GatewayHTTPServer(port: 0, handler: StreamingHandler())
    let port = try await first.start()
    defer { first.stop() }
    let second = try GatewayHTTPServer(port: port, handler: StreamingHandler())
    await #expect(throws: GatewayHTTPServer.ServerError.self) { _ = try await second.start() }
    second.stop()
  }

  @Test("A harness that goes away cancels the turn it asked for")
  func harnessGone() async throws {
    let handler = StreamingHandler()
    let server = try GatewayHTTPServer(port: 0, handler: handler)
    let port = try await server.start()
    defer { server.stop() }
    let url = try #require(URL(string: "http://127.0.0.1:\(port)/forever"))
    let task = session().dataTask(with: post(url, body: "{}"))
    task.resume()
    try await Task.sleep(for: .milliseconds(500))
    task.cancel()
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(10)
    while clock.now < deadline, await !handler.cancelled {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(await handler.cancelled)
  }
}

#if os(Windows)
  /// Answers 204 on every interface, for as long as the test runs.
  private final class ControlServer: @unchecked Sendable {
    let port: UInt16
    private let socket: GatewaySocket.Handle
    private let lock = NSLock()
    private var stopping = false
    private let done = DispatchSemaphore(value: 0)

    init() throws {
      socket = try GatewaySocket.listenOnEveryInterfaceForTests(port: 0)
      port = try GatewaySocket.localPort(socket)
      let thread = Thread { [self] in
        defer { done.signal() }
        while !isStopping() {
          guard GatewaySocket.waitReadable(socket, milliseconds: 50),
            let accepted = GatewaySocket.accept(socket)
          else { continue }
          _ = GatewaySocket.receive(accepted, maximumLength: 64 * 1_024)
          _ = GatewaySocket.sendAll(
            accepted,
            Data("HTTP/1.1 204 No Content\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".utf8))
          GatewaySocket.closeGracefully(accepted)
          GatewaySocket.close(accepted)
        }
      }
      thread.start()
    }

    private func isStopping() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return stopping
    }

    func stop() {
      lock.lock()
      stopping = true
      lock.unlock()
      done.wait()
      GatewaySocket.close(socket)
    }
  }
#endif
