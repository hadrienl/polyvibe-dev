import Foundation
import VibeApplication
import VibeProcess

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import ucrt
#endif

/// How a CLI forks a conversation for one question, and how it tells its answer (#677).
protocol AsideCommand: Sendable {
  func arguments(for request: AsideRequest) -> [String]
  /// Where the CLI runs: where it finds the conversation, or where it may write.
  func workingDirectoryPath(for request: AsideRequest) -> String
  var additionalEnvironment: [String: String] { get }
  func makeReader() -> any AsideOutputReading
  /// What the CLI always says on its standard error, which is no reason for a failure.
  var notices: [String] { get }
}

extension AsideCommand {
  var notices: [String] { [] }
}

/// Reads what a CLI writes, line by line.
protocol AsideOutputReading {
  mutating func read(_ line: Data) -> AsideOutput?
}

enum AsideOutput: Equatable {
  case answer(String)
  case finished
  /// What may turn out to be why it failed.
  case problem(String)
  case failed(String?)
}

/// One question of an aside: the agent's CLI, with its own account and the prompt on its standard
/// input, in a process of its own that ends with the answer — or with the stream.
struct CommandLineAsideAnswerer: AsideAnswering {
  let provider: any AgentProvider
  let command: any AsideCommand

  func answer(_ request: AsideRequest) -> AsyncThrowingStream<AsideEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await run(request) { continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func run(
    _ request: AsideRequest, report: @escaping @Sendable (AsideEvent) -> Void
  ) async throws {
    let plan: AgentLaunchPlan
    do {
      plan = try await provider.launchPlan(
        for: AgentLaunchRequest(workingDirectoryPath: request.workingDirectoryPath))
    } catch AgentLaunchError.unavailable(let state) {
      throw AsideError.unavailable(state)
    } catch {
      throw AsideError.couldNotStart
    }
    try Task.checkCancellation()
    let process: StreamingProcess
    do {
      process = try StreamingProcess(
        executablePath: plan.executablePath, arguments: command.arguments(for: request),
        environment: plan.environment.merging(command.additionalEnvironment) { $1 },
        workingDirectoryPath: command.workingDirectoryPath(for: request), capturesError: true)
    } catch {
      throw AsideError.couldNotStart
    }
    report(.started(processIdentifier: process.processIdentifier))
    let outcome = await withTaskCancellationHandler {
      await Self.converse(with: process, prompt: request.prompt, command: command, report: report)
    } onCancel: {
      process.stop()
    }
    process.stop()
    try Task.checkCancellation()
    switch outcome {
    case .finished: report(.finished)
    case .failed(let reason): throw AsideError.failed(reason)
    case .answer, .problem, nil: throw AsideError.failed(nil)
    }
  }

  /// Reads until the CLI said how it ended, or left. What it says of a failure is, in this order,
  /// the reason it ended with, a problem it reported, and the last of its words out of its records.
  private static func converse(
    with process: StreamingProcess, prompt: String, command: any AsideCommand,
    report: @escaping @Sendable (AsideEvent) -> Void
  ) async -> AsideOutput? {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        // A CLI that leaves without reading closes the pipe: the write fails, and the reading
        // below says why it left.
        try? process.input.write(contentsOf: Data(prompt.utf8))
        try? process.input.close()
        let errors = AsideErrors(reading: process.error, notices: command.notices)
        var reader = command.makeReader()
        var lines = AsideLines()
        var problem: String?
        var words: String?
        while true {
          let chunk = Self.nextChunk(of: process.output)
          for line in chunk.map({ lines.append($0) }) ?? lines.rest() {
            switch reader.read(line) {
            case .answer(let text): report(.answer(text))
            case .finished: return continuation.resume(returning: .finished)
            case .problem(let text): problem = text
            case .failed(let reason):
              return continuation.resume(
                returning: .failed(reason ?? problem ?? words ?? errors.lastWords()))
            case nil:
              if line.first != UInt8(ascii: "{") { words = AsideErrors.words(in: line) ?? words }
            }
          }
          if chunk == nil { break }
        }
        continuation.resume(
          returning: (problem ?? words ?? errors.lastWords()).map { .failed($0) })
      }
    }
  }
}

extension CommandLineAsideAnswerer {
  /// What the CLI wrote since, as soon as it wrote some: a handle's own read waits for a full
  /// buffer. `nil` at the end.
  fileprivate static func nextChunk(of handle: FileHandle) -> Data? {
    #if os(Windows)
      // A handle there reads a pipe with one `ReadFile`, which returns as soon as some bytes came:
      // what is available is what was written. Empty at the end.
      let data = handle.availableData
      return data.isEmpty ? nil : data
    #else
      var chunk = [UInt8](repeating: 0, count: 64 * 1024)
      while true {
        #if canImport(Darwin)
          let count = Darwin.read(handle.fileDescriptor, &chunk, chunk.count)
        #else
          let count = Glibc.read(handle.fileDescriptor, &chunk, chunk.count)
        #endif
        if count > 0 { return Data(chunk[..<count]) }
        guard count < 0, errno == EINTR else { return nil }
      }
    #endif
  }
}

/// What a CLI says on its standard error, read as it comes: left unread, a full pipe would hold it.
private final class AsideErrors: @unchecked Sendable {
  private let lock = NSLock()
  private let ended = DispatchSemaphore(value: 0)
  private var last: String?

  init(reading handle: FileHandle?, notices: [String]) {
    guard let handle else {
      ended.signal()
      return
    }
    Thread.detachNewThread { [self] in
      var lines = AsideLines()
      while let chunk = CommandLineAsideAnswerer.nextChunk(of: handle) {
        keep(lines.append(chunk), but: notices)
      }
      keep(lines.rest(), but: notices)
      ended.signal()
    }
  }

  /// The last thing said. The pipe ends with the process; a child it leaves behind does not make
  /// this wait.
  func lastWords() -> String? {
    _ = ended.wait(timeout: .now() + 1)
    return lock.withLock { last }
  }

  static func words(in line: Data) -> String? {
    let words = String(decoding: line, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return words.isEmpty ? nil : String(words.prefix(500))
  }

  private func keep(_ lines: [Data], but notices: [String]) {
    for line in lines {
      guard let words = Self.words(in: line), !notices.contains(words) else { continue }
      lock.withLock { last = words }
    }
  }
}

/// Whole lines out of a stream cut anywhere.
struct AsideLines {
  private var buffer = Data()

  mutating func append(_ chunk: Data) -> [Data] {
    buffer.append(chunk)
    var lines = buffer.split(separator: 0x0A, omittingEmptySubsequences: false)
    buffer = Data(lines.popLast() ?? Data())
    return lines.filter { !$0.isEmpty }.map { Data($0) }
  }
  /// What a stream that ended without a newline leaves.
  mutating func rest() -> [Data] {
    defer { buffer = Data() }
    return buffer.isEmpty ? [] : [buffer]
  }
}
