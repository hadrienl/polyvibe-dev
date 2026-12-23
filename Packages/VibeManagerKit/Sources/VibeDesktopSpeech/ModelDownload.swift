import Crypto
import Foundation
import VibeApplication

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A file Polyvibe downloads when it is needed, and what it must be: its size and its SHA-256.
struct DownloadableFile: Sendable {
  let url: URL
  let size: Int64
  let sha256: String
}

/// Downloads a file beside its destination, checked as it arrives, and puts it there only once it is
/// whole and the one expected (#511): a file at the destination is always a file verified.
///
/// Written to disk as it comes: a model weighs hundreds of megabytes, which are never held in
/// memory.
final class ModelDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  enum Failure: Error, Equatable {
    case unexpectedResponse(Int)
    case tooLarge
    case truncated
    /// Not the file expected: damaged on the way, or replaced at its source.
    case corrupted
  }

  static let partialExtension = "partial"

  private let file: DownloadableFile
  private let handle: FileHandle
  private let progress: @Sendable (Double) -> Void
  private let lock = NSLock()
  private var digest = SHA256()
  private var received: Int64 = 0
  private var told = 0.0
  private var failure: (any Error)?
  private var isCancelled = false
  private var task: URLSessionTask?
  private var continuation: CheckedContinuation<Void, any Error>?

  private init(
    _ file: DownloadableFile, handle: FileHandle, progress: @escaping @Sendable (Double) -> Void
  ) {
    self.file = file
    self.handle = handle
    self.progress = progress
  }

  /// - Parameter progress: from 0 up to, and never at, 1: what is left is the check.
  static func fetch(
    _ file: DownloadableFile, to destination: URL,
    configuration: URLSessionConfiguration = .ephemeral,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    let partial = destination.appendingPathExtension("\(UUID().uuidString).\(partialExtension)")
    guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    // Moved once it is verified: whatever else happens, nothing of it stays.
    defer { try? FileManager.default.removeItem(at: partial) }
    let handle = try FileHandle(forWritingTo: partial)
    let download = ModelDownload(file, handle: handle, progress: progress)
    do {
      try await download.run(configuration)
      try handle.close()
    } catch {
      try? handle.close()
      throw error
    }
    try Task.checkCancellation()
    if FileManager.default.fileExists(atPath: destination.path) {
      try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.moveItem(at: partial, to: destination)
  }

  private func run(_ configuration: URLSessionConfiguration) async throws {
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
      .keptOnLinux()
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: URLRequest(url: file.url))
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
    if error != nil { task?.cancel() }
    if let error {
      continuation?.resume(throwing: error)
    } else {
      continuation?.resume()
    }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
      completionHandler(.cancel)
      return finish(throwing: Failure.unexpectedResponse(status))
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let outcome: Result<Double?, any Error> = lock.withLock {
      // Ended meanwhile: its file may be closed already.
      guard continuation != nil else { return .success(nil) }
      received += Int64(data.count)
      guard received <= file.size else { return .failure(Failure.tooLarge) }
      do {
        try handle.write(contentsOf: data)
      } catch {
        return .failure(error)
      }
      digest.update(data: data)
      let fraction = min(Double(received) / Double(file.size), 0.999)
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
    if let error { return finish(throwing: error) }
    let failure: Failure? = lock.withLock {
      guard received == file.size else { return .truncated }
      let sum = digest.finalize().map { String(format: "%02x", $0) }.joined()
      return sum == file.sha256 ? nil : .corrupted
    }
    finish(throwing: failure)
  }
}
