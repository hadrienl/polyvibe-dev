import Darwin
import Foundation
import VibeApplication
import VibeProcess

/// How a CLI forks a conversation for one question, and how it tells its answer (#677).
protocol AsideCommand: Sendable {
  func arguments(for request: AsideRequest) -> [String]
  /// Where the CLI runs: where it finds the conversation, or where it may write.
  func workingDirectoryPath(for request: AsideRequest) -> String
  var additionalEnvironment: [String: String] { get }
  func makeReader() -> any AsideOutputReading
}

/// Reads what a CLI writes, line by line.
protocol AsideOutputReading {
  mutating func read(_ line: Data) -> AsideOutput?
}

enum AsideOutput: Equatable {
  case answer(String)
  case finished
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
        workingDirectoryPath: command.workingDirectoryPath(for: request), mergesError: true)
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
    case .answer, nil: throw AsideError.failed(nil)
    }
  }

  /// Reads until the CLI said how it ended, or left. What is not one of its records is its own
  /// words for an error: the last of them is kept.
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
        var reader = command.makeReader()
        var lines = AsideLines()
        var lastWords: String?
        while let chunk = Self.nextChunk(of: process.output.fileDescriptor) {
          for line in lines.append(chunk) {
            switch reader.read(line) {
            case .answer(let text): report(.answer(text))
            case .finished: return continuation.resume(returning: .finished)
            case .failed(let reason):
              return continuation.resume(returning: .failed(reason ?? lastWords))
            case nil:
              if line.first != UInt8(ascii: "{") {
                let words = String(decoding: line, as: UTF8.self)
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { lastWords = String(words.prefix(500)) }
              }
            }
          }
        }
        continuation.resume(returning: lastWords.map { .failed($0) })
      }
    }
  }
}

extension CommandLineAsideAnswerer {
  /// What the CLI wrote since, as soon as it wrote some: a handle's own read waits for a full
  /// buffer. `nil` at the end.
  private static func nextChunk(of descriptor: Int32) -> Data? {
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(descriptor, &chunk, chunk.count)
      if count > 0 { return Data(chunk[..<count]) }
      guard count < 0, errno == EINTR else { return nil }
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
}
