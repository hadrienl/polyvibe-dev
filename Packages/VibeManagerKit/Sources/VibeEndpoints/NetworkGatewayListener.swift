#if canImport(Network)
  import Foundation
  import Network

  /// The Mac's listener: `Network.framework`, on `127.0.0.1` only.
  final class NetworkGatewayListener: GatewayListener {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.hadrienl.VibeManager.gateway.server")

    init(port: UInt16) throws {
      let parameters = NWParameters.tcp
      parameters.allowLocalEndpointReuse = true
      parameters.acceptLocalOnly = true
      parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
        host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
      do {
        listener = try NWListener(using: parameters)
      } catch {
        throw GatewayHTTPServer.ServerError.couldNotListen(String(describing: error))
      }
    }

    func start(accept: @escaping @Sendable (any GatewayChannel) -> Void) async throws -> UInt16 {
      let listener = self.listener
      let queue = self.queue
      listener.newConnectionHandler = { connection in
        accept(NetworkGatewayChannel(connection: connection, queue: queue))
      }
      return try await withCheckedThrowingContinuation { continuation in
        let resumed = ResumeOnce(continuation)
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready:
            resumed.resume(returning: listener.port?.rawValue ?? 0)
          case .failed(let error):
            resumed.resume(
              throwing: GatewayHTTPServer.ServerError.couldNotListen(String(describing: error)))
          case .cancelled:
            resumed.resume(throwing: GatewayHTTPServer.ServerError.couldNotListen("cancelled"))
          default:
            break
          }
        }
        listener.start(queue: queue)
      }
    }

    func stop() {
      listener.cancel()
    }
  }

  private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, any Error>?

    init(_ continuation: CheckedContinuation<UInt16, any Error>) {
      self.continuation = continuation
    }

    func resume(returning value: UInt16) {
      take()?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
      take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<UInt16, any Error>? {
      lock.lock()
      defer { lock.unlock() }
      let taken = continuation
      continuation = nil
      return taken
    }
  }

  private final class NetworkGatewayChannel: GatewayChannel {
    private let connection: NWConnection
    private let queue: DispatchQueue
    let failed = GatewayFailureSignal()
    let requestDeadline: Duration? = nil

    init(connection: NWConnection, queue: DispatchQueue) {
      self.connection = connection
      self.queue = queue
    }

    func start() {
      let failed = self.failed
      connection.stateUpdateHandler = { state in
        switch state {
        case .failed, .cancelled: failed.fire()
        default: break
        }
      }
      connection.start(queue: queue)
    }

    func receive(maximumLength: Int) async -> Data? {
      let connection = self.connection
      return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
        connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) {
          data, _, isComplete, error in
          if let data, !data.isEmpty {
            continuation.resume(returning: data)
          } else if error != nil || isComplete {
            continuation.resume(returning: nil)
          } else {
            continuation.resume(returning: Data())
          }
        }
      }
    }

    func send(_ data: Data) async -> Bool {
      let connection = self.connection
      return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        connection.send(
          content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
      }
    }

    func finish() async {
      let connection = self.connection
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        connection.send(
          content: nil, contentContext: .finalMessage, isComplete: true,
          completion: .contentProcessed { _ in
            connection.cancel()
            continuation.resume()
          })
      }
    }

    func cancel() {
      connection.cancel()
    }
  }
#endif
