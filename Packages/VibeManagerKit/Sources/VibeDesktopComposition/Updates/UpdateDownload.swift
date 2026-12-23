import Foundation
import VibeApplication

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Why a version could not be read, downloaded or put in place.
enum UpdateFailure: Error, Equatable {
  case unexpectedResponse(Int)
  case tooLarge
  /// The archive is not the one the maintainer signed: cut, damaged, or replaced on the way.
  case notTheSigned
  case unreadableFeed
}

/// Reads the feed, and downloads an archive into a file as it comes, checked against what was signed.
final class UpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  /// Ten versions of each channel, with their notes, are far below.
  private static let feedLimit: Int64 = 4 << 20

  private let limit: Int64
  private let sink: (Data) throws -> Void
  private let progress: @Sendable (Double) -> Void
  private let lock = NSLock()
  private var received: Int64 = 0
  private var told = 0.0
  private var isCancelled = false
  private var task: URLSessionTask?
  private var continuation: CheckedContinuation<Void, any Error>?

  private init(
    limit: Int64, sink: @escaping (Data) throws -> Void,
    progress: @escaping @Sendable (Double) -> Void
  ) {
    self.limit = limit
    self.sink = sink
    self.progress = progress
  }

  private final class Buffer { var data = Data() }

  static func feed(
    at url: URL, configuration: URLSessionConfiguration = .ephemeral
  ) async throws -> UpdateFeed {
    let buffer = Buffer()
    try await UpdateDownload(limit: feedLimit, sink: { buffer.data.append($0) }, progress: { _ in })
      .run(url, configuration)
    do {
      return try JSONDecoder().decode(UpdateFeed.self, from: buffer.data)
    } catch {
      throw UpdateFailure.unreadableFeed
    }
  }

  /// Leaves at `destination`, a file that does not exist yet, exactly what was signed, or nothing.
  static func archive(
    of item: UpdateFeed.Item, to destination: URL,
    configuration: URLSessionConfiguration = .ephemeral,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    guard UpdatePackage.isAllowed(item.archive), item.length > 0 else {
      throw UpdateFailure.notTheSigned
    }
    // The user's alone until it is known for what it is, and not executable.
    guard
      FileManager.default.createFile(
        atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    do {
      let handle = try FileHandle(forWritingTo: destination)
      defer { try? handle.close() }
      try await UpdateDownload(
        limit: item.length, sink: { try handle.write(contentsOf: $0) }, progress: progress
      ).run(item.archive, configuration)
      try handle.synchronize()
      guard try matches(destination, item) else { throw UpdateFailure.notTheSigned }
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  /// Whether the file is, byte for byte, the archive signed. Read again from the disk: what is
  /// installed is what was checked last, however long it waited there.
  static func matches(_ file: URL, _ item: UpdateFeed.Item) throws -> Bool {
    let (sum, length) = try digest(of: file)
    return length == item.length && sum == item.sha256.lowercased()
  }

  /// The SHA-256 of a file, in hexadecimal, and its length.
  static func digest(of file: URL) throws -> (sum: String, length: Int64) {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var digest = SHA256()
    var length: Int64 = 0
    while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
      digest.update(data: part)
      length += Int64(part.count)
    }
    return (digest.finalize().map { String(format: "%02x", $0) }.joined(), length)
  }

  private func run(_ url: URL, _ configuration: URLSessionConfiguration) async throws {
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 60
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
      .keptOnLinux()
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: URLRequest(url: url))
    lock.withLock { self.task = task }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let isCancelled = lock.withLock {
          self.continuation = continuation
          return self.isCancelled
        }
        if isCancelled { return finish(throwing: CancellationError()) }
        task.resume()
      }
    } onCancel: {
      lock.withLock { isCancelled = true }
      finish(throwing: CancellationError())
    }
  }

  /// Ends the wait once, with what stopped it first.
  private func finish(throwing error: (any Error)?) {
    let (continuation, task) = lock.withLock {
      defer { self.continuation = nil }
      return (self.continuation, self.task)
    }
    if let error {
      task?.cancel()
      continuation?.resume(throwing: error)
    } else {
      continuation?.resume()
    }
  }

  /// GitHub sends an asset elsewhere: over TLS as well, whatever it answers.
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(request.url.map(UpdatePackage.isAllowed) == true ? request : nil)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
      completionHandler(.cancel)
      return finish(throwing: UpdateFailure.unexpectedResponse(status))
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let outcome: Result<Double?, any Error> = lock.withLock {
      // Ended meanwhile: its file may be closed already.
      guard continuation != nil else { return .success(nil) }
      received += Int64(data.count)
      guard received <= limit else { return .failure(UpdateFailure.tooLarge) }
      do { try sink(data) } catch { return .failure(error) }
      let fraction = Double(received) / Double(limit)
      // Each step is drawn: a hundred of them, not one for each packet.
      guard fraction - told >= 0.01 else { return .success(nil) }
      told = fraction
      return .success(fraction)
    }
    switch outcome {
    case .success(let fraction): if let fraction { progress(fraction) }
    case .failure(let error): finish(throwing: error)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    finish(throwing: error)
  }
}
