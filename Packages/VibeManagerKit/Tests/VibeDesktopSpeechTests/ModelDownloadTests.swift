import Crypto
import Foundation
import Testing
import VibeApplication

@testable import VibeDesktopSpeech

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A model downloaded (#511): kept only whole and verified, and nothing left of the others.
@Suite("A speech model's download", .serialized, .timeLimit(.minutes(1)))
struct ModelDownloadTests {
  /// Answers `http://model.test/<name>` with the bytes set for it, by pieces.
  final class Server: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    /// Never ends: what a cancellation is tried on.
    nonisolated(unsafe) static var hangs = false

    override class func canInit(with request: URLRequest) -> Bool {
      request.url?.host == "model.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: [:])
      else { return }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      var rest = Self.body
      while !rest.isEmpty {
        client?.urlProtocol(self, didLoad: Data(rest.prefix(1_000)))
        rest = Data(rest.dropFirst(1_000))
      }
      if !Self.hangs { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {
      // Nothing under way: it is all sent at the start.
    }
  }

  private static let model = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

  private static func fetch(
    _ body: Data, status: Int = 200, hangs: Bool = false, into folder: URL,
    progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws {
    Server.status = status
    Server.body = body
    Server.hangs = hangs
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Server.self]
    let hash = SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
    let url = try #require(URL(string: "http://model.test/model.bin"))
    try await ModelDownload.fetch(
      DownloadableFile(url: url, size: Int64(model.count), sha256: hash),
      to: folder.appendingPathComponent("model.bin"), configuration: configuration,
      progress: progress)
  }

  private static func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeSpeech-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    var all: [Double] { lock.withLock { values } }
    func append(_ value: Double) { lock.withLock { values.append(value) } }
  }

  @Test("The file expected is kept, its progress told without ever saying it is done")
  func whole() async throws {
    let folder = try Self.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let steps = Steps()
    try await Self.fetch(Self.model, into: folder) { steps.append($0) }
    let file = folder.appendingPathComponent("model.bin")
    #expect(try Data(contentsOf: file) == Self.model)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["model.bin"])
    #expect(!steps.all.isEmpty)
    #expect(steps.all == steps.all.sorted())
    #expect(steps.all.allSatisfy { $0 > 0 && $0 < 1 })
  }

  @Test("A file damaged, cut, too long or refused is thrown away, and the one before is kept")
  func refused() async throws {
    let folder = try Self.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("model.bin")
    try Data("before".utf8).write(to: file)
    var damaged = Self.model
    damaged[10_000] ^= 1
    let cases: [(Data, Int, ModelDownload.Failure)] = [
      (damaged, 200, .corrupted), (Self.model.dropLast(1), 200, .truncated),
      (Self.model + [0], 200, .tooLarge), (Self.model, 404, .unexpectedResponse(404)),
    ]
    for (body, status, failure) in cases {
      await #expect(throws: failure) {
        try await Self.fetch(Data(body), status: status, into: folder)
      }
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["model.bin"])
      #expect(try Data(contentsOf: file) == Data("before".utf8))
    }
  }

  @Test("A download cancelled stops at once and leaves nothing")
  func cancelled() async throws {
    let folder = try Self.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let steps = Steps()
    let task = Task {
      try await Self.fetch(Self.model.prefix(5_000), hangs: true, into: folder) {
        steps.append($0)
      }
    }
    while steps.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  }
}
