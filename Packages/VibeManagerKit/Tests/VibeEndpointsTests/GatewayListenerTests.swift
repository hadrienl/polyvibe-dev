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
    for address in addresses {
      let remote = try #require(URL(string: "http://\(address):\(port)/"))
      do {
        _ = try await session.data(for: post(remote, body: "{}"))
        Issue.record("the gateway answered on \(address)")
      } catch let error as URLError {
        #expect(error.code == .cannotConnectToHost, "\(address): \(error.code)")
      }
    }
    // Nor on IPv6's loopback, which the listener never binds.
    let ipv6 = try #require(URL(string: "http://[::1]:\(port)/"))
    await #expect(throws: (any Error).self) { _ = try await session.data(for: post(ipv6, body: "{}")) }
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
