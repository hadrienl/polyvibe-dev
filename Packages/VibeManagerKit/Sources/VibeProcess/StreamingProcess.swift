import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A child that runs for as long as its caller wants and talks through its standard input and
/// output: a bridge to a simulator or an emulator (#480), an aside's agent (#677).
///
/// Launched as `BoundedProcess` launches: a process group of its own, no descriptor but its three,
/// default signal dispositions, an explicit environment, standard error on `/dev/null` unless
/// `error` is asked for. It has no timeout: `stop()` ends it, as does the application's exit through
/// `ChildProcessGroupGuard`, and a bridge leaves by itself once its input closes. On Windows, its
/// Job Object stands for the group (#485).
public final class StreamingProcess: @unchecked Sendable {
  /// What the child reads. A write once it has left fails, and never raises `SIGPIPE`.
  public let input: FileHandle
  /// What the child writes, at its end once the child has left.
  public let output: FileHandle
  /// What the child says of its failures, when asked for: a pipe of its own, never in the middle of
  /// a line of `output`.
  public let error: FileHandle?
  public let processIdentifier: pid_t
  private let grace: Double
  private let exit = ExitState()

  public init(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String? = nil,
    capturesError: Bool = false,
    terminationGrace: Duration = .seconds(1)
  ) throws {
    let pipes = try Pipes.make(capturesError ? 3 : 2)
    let input = pipes[0]
    let output = pipes[1]
    let error = pipes.count > 2 ? pipes[2] : nil
    Pipes.preventBrokenPipeSignal(input.write)
    let child: SpawnedChild
    do {
      // Registered with `ChildProcessGroupGuard` until it is reaped, whenever that is.
      child = try BoundedProcess.spawn(
        path: executablePath, arguments: arguments, environment: environment,
        workingDirectoryPath: workingDirectoryPath, input: input.read, output: output.write,
        error: error?.write)
    } catch let failure {
      Pipes.close(pipes)
      throw failure
    }
    Pipes.closeEnd(input.read)
    Pipes.closeEnd(output.write)
    if let error { Pipes.closeEnd(error.write) }
    self.input = Pipes.fileHandle(input.write)
    self.output = Pipes.fileHandle(output.read)
    self.error = error.map { Pipes.fileHandle($0.read) }
    processIdentifier = child.processIdentifier
    grace =
      Double(terminationGrace.components.seconds)
      + Double(terminationGrace.components.attoseconds) / 1e18

    // The child leads its group.
    let group = processIdentifier
    let exit = exit
    BlockingWork.start(.utility) {
      _ = BoundedProcess.waitForExit(child)
      exit.markReaped()
      ChildProcessGroupGuard.unregister(group)
      BoundedProcess.release(child)
    }
  }

  deinit {
    stop()
  }

  /// Whether the child has left and been reaped.
  public var hasExited: Bool { exit.isReaped }

  /// Closes the child's input, then stops its group: `SIGTERM`, `SIGKILL` after the grace period.
  /// Returns at once.
  public func stop() {
    try? input.close()
    let group = processIdentifier
    let grace = grace
    let exit = exit
    BlockingWork.start(.utility) {
      // Once reaped, the number may already be another group's.
      guard !exit.isReaped else { return }
      BoundedProcess.terminateGroup(group, grace: grace)
    }
  }
}

private final class ExitState: @unchecked Sendable {
  private let lock = NSLock()
  private var reaped = false

  var isReaped: Bool { lock.withLock { reaped } }

  func markReaped() {
    lock.withLock { reaped = true }
  }
}
