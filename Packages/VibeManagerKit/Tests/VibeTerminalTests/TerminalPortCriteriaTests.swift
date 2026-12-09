import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeProcess

@testable import VibeTerminal

/// What #501 asks of a terminal on Windows and Linux, checked the same way on the three platforms:
/// a pseudo console on Windows, a pseudo terminal elsewhere.
@Suite("A terminal on every platform (#501)", .timeLimit(.minutes(20)))
struct TerminalPortCriteriaTests {
  private static let marker = "hello-from-the-terminal"

  @Test("A program run in the terminal hands over its output, then its exit code")
  func echoReportsOutputAndExitCode() async throws {
    #if os(Windows)
      let spec = TerminalTestSupport.spec(
        executable: TerminalTestSupport.commandShell, arguments: ["/c", "echo", Self.marker])
    #else
      let spec = TerminalTestSupport.spec(executable: "/bin/echo", arguments: [Self.marker])
    #endif
    let session = try PTYTerminalSession.start(id: TerminalID(), spec: spec)

    let outcome = await runToCompletion(session, timeout: .seconds(60))

    #expect(outcome.text.contains(Self.marker))
    #expect(outcome.state == .exited(code: 0))
  }

  @Test("A program's own exit code is reported as it is")
  func reportsItsExitCode() async throws {
    #if os(Windows)
      let spec = TerminalTestSupport.spec(
        executable: TerminalTestSupport.commandShell, arguments: ["/c", "exit 7"])
    #else
      let spec = TerminalTestSupport.spec(executable: "/bin/sh", arguments: ["-c", "exit 7"])
    #endif
    let session = try PTYTerminalSession.start(id: TerminalID(), spec: spec)

    let outcome = await runToCompletion(session, timeout: .seconds(60))

    #expect(outcome.state == .exited(code: 7))
  }

  /// A program that waits long enough for a test to end it: `exec` so that the child is the
  /// program itself, not a shell that would leave it orphaned.
  private func longRunningSpec() -> TerminalSpec {
    #if os(Windows)
      TerminalTestSupport.spec(
        executable: TerminalTestSupport.systemProgram("PING.EXE"),
        arguments: ["-n", "600", "127.0.0.1"])
    #else
      TerminalTestSupport.spec(executable: "/bin/sh", arguments: ["-c", "exec sleep 600"])
    #endif
  }

  private func runningProcess(of session: PTYTerminalSession) async -> Int32? {
    var identifier: Int32?
    _ = await eventually(timeout: .seconds(30)) {
      if case .running(let processIdentifier) = await session.state() {
        identifier = processIdentifier
      }
      return identifier != nil
    }
    return identifier
  }

  @Test("A child killed from outside ends its session, and leaves no thread of it waiting")
  func childKilledFromOutside() async throws {
    let session = try PTYTerminalSession.start(id: TerminalID(), spec: longRunningSpec())
    let processIdentifier = try #require(await runningProcess(of: session))

    let killedAt = ContinuousClock.now
    #expect(killFromOutside(processIdentifier))

    #expect(await eventually(timeout: .seconds(30)) { await session.state().isFinished })
    let ended = ContinuousClock.now - killedAt
    #expect(await eventually(timeout: .seconds(30)) { session.dedicatedThreadCountForTesting == 0 })
    print("[#501] child killed from outside: session ended \(ended) after the kill")
    #if os(Windows)
      // Ended by `TerminateProcess(…, 9)`: its exit code, as Windows reports it.
      #expect(await session.state() == .exited(code: 9))
    #else
      #expect(await session.state() == .terminated(signal: SIGKILL))
    #endif
    // Nothing of it is written or resized any more, and asking does not block either.
    await session.write(Array("ignored\n".utf8))
    await session.resize(to: TerminalSize(columns: 90, rows: 20))
    await session.stop(gracePeriod: .seconds(1))
  }

  @Test("Killing a session returns at once, and leaves no thread of it waiting")
  func killingTheSession() async throws {
    let session = try PTYTerminalSession.start(id: TerminalID(), spec: longRunningSpec())
    let processIdentifier = try #require(await runningProcess(of: session))

    let killedAt = ContinuousClock.now
    await session.kill()
    let returned = ContinuousClock.now - killedAt

    print("[#501] session killed: kill() returned after \(returned)")
    #expect(returned < .seconds(10))
    #expect(await session.state().isFinished)
    #expect(await eventually(timeout: .seconds(30)) { !isProcessAlive(processIdentifier) })
    #expect(await eventually(timeout: .seconds(30)) { session.dedicatedThreadCountForTesting == 0 })
  }

  /// Run alone, by its own step of the Windows and Linux workflows, with
  /// `VIBE_TERMINAL_OUTPUT_BYTES` set to a gigabyte: the memory it measures is the whole
  /// process's, which other tests running at once would grow too.
  @Test(
    "A flood of output keeps the memory bounded",
    .enabled(if: TerminalPortCriteriaTests.floodByteCount != nil))
  func floodKeepsMemoryBounded() async throws {
    let byteCount = try #require(Self.floodByteCount)
    let line = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_=+\n".utf8)

    #if os(Windows)
      // `type` writes the file to its console as fast as the console takes it. Written by blocks,
      // so that the file costs this process no memory.
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-flood-\(UUID().uuidString).txt")
      FileManager.default.createFile(atPath: file.path, contents: nil)
      defer { try? FileManager.default.removeItem(at: file) }
      let handle = try FileHandle(forWritingTo: file)
      let block = Data((0..<(1_048_576 / line.count)).flatMap { _ in line })
      var written = 0
      while written < byteCount {
        let part = block.prefix(byteCount - written)
        try handle.write(contentsOf: part)
        written += part.count
      }
      try handle.close()
      let spec = TerminalTestSupport.spec(
        executable: TerminalTestSupport.commandShell,
        arguments: ["/c", "type", PseudoConsoleLauncher.nativePath(file)])
    #else
      let text = String(decoding: line.dropLast(), as: UTF8.self)
      let spec = TerminalTestSupport.spec(
        executable: "/bin/sh", arguments: ["-c", "yes '\(text)' | head -c \(byteCount)"])
    #endif

    let baseline = try #require(ProcessMetrics.physicalFootprint())
    let sampler = MemorySampler()
    let sampling = Task {
      while !Task.isCancelled {
        if let footprint = ProcessMetrics.physicalFootprint() { await sampler.note(footprint) }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
    let startedAt = ContinuousClock.now
    let session = try PTYTerminalSession.start(id: TerminalID(), spec: spec)

    // A reader that keeps up, as the view does: every block counted, none kept.
    let attachment = await session.attach()
    var received = attachment.history.bytes.count
    var state = attachment.state
    for await event in attachment.events {
      switch event {
      case .output(let bytes): received += bytes.count
      case .stateChanged(let changed): state = changed
      case .historyTruncated, .outputDropped, .outputPulse: break
      }
    }
    let elapsed = ContinuousClock.now - startedAt
    sampling.cancel()
    let peak = await sampler.peak ?? baseline
    let growth = max(0, peak - baseline)
    let history = await session.history()

    print(
      "[#501] flood: \(byteCount) bytes written by the child, \(received) bytes received, "
        + "in \(elapsed); footprint \(baseline / 1_048_576) MiB before, peak "
        + "\(peak / 1_048_576) MiB, growth \(growth / 1_048_576) MiB; history kept "
        + "\(history.bytes.count) bytes")

    #expect(state == .exited(code: 0))
    #if !os(Windows)
      // A pseudo terminal passes every byte on, each line feed made a carriage return and a line
      // feed. A pseudo console draws its screen instead, and skips the lines that scrolled past
      // between two of its frames: on Windows only the exit says the child wrote everything.
      #expect(received >= byteCount)
    #endif
    #expect(received > 0)
    #expect(history.bytes.count <= 2 * TerminalScrollbackLimits.default.maximumByteCount)
    // Well under the output: what the session holds is bounded by its history, its reader's high
    // water mark and the subscribers' buffers, whatever the child writes.
    #expect(growth < 256 * 1_048_576)
  }

  static var floodByteCount: Int? {
    ProcessInfo.processInfo.environment["VIBE_TERMINAL_OUTPUT_BYTES"].flatMap(Int.init)
  }
}

private actor MemorySampler {
  private(set) var peak: Int?

  func note(_ footprint: Int) {
    peak = max(peak ?? footprint, footprint)
  }
}
