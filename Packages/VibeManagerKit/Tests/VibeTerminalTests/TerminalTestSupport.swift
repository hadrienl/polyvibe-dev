import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeTerminal

#if os(Windows)
  import WinSDK
#endif

enum TerminalTestSupport {
  /// Copies an executable a test is about to run. On Linux, a copy written by this process can't be
  /// run while a descriptor open on it for writing exists anywhere: a test running alongside that
  /// forks while the copy is being written gives its child that descriptor until the child's
  /// `exec`, and running the copy then fails with `ETXTBSY` (Text file busy). `cp` writes it in a
  /// process of its own, whose descriptors no fork of this one ever holds.
  static func copyExecutable(from source: URL, to destination: URL) throws {
    #if os(Windows)
      try FileManager.default.copyItem(at: source, to: destination)
    #else
      let copy = Process()
      copy.executableURL = URL(fileURLWithPath: "/bin/cp")
      copy.arguments = [source.path, destination.path]
      try copy.run()
      copy.waitUntilExit()
      guard copy.terminationStatus == 0 else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
      }
    #endif
  }

  /// Whether the host a test starts answers for itself to TCC, as the application's does. A test
  /// run inside a sandbox that kills such a child — an agent's command sandbox — sets
  /// `VIBE_TESTS_WITHOUT_DISCLAIM` to run everything else about the host.
  static var disclaimsResponsibility: Bool {
    ProcessInfo.processInfo.environment["VIBE_TESTS_WITHOUT_DISCLAIM"] == nil
  }

  static func spec(
    script: String,
    size: TerminalSize = .default,
    initialInput: String? = nil,
    scrollback: TerminalScrollbackLimits = .default,
    workingDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
  ) -> TerminalSpec {
    TerminalSpec(
      executableURL: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", script],
      environment: TerminalEnvironment.make(),
      workingDirectoryURL: workingDirectory,
      initialSize: size,
      initialInput: initialInput,
      scrollback: scrollback
    )
  }

  /// A terminal running `executable` with `arguments`, as given: no shell between them.
  static func spec(
    executable: String,
    arguments: [String],
    size: TerminalSize = .default,
    initialInput: String? = nil,
    scrollback: TerminalScrollbackLimits = .default,
    workingDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
  ) -> TerminalSpec {
    TerminalSpec(
      executableURL: URL(fileURLWithPath: executable),
      arguments: arguments,
      environment: TerminalEnvironment.make(),
      workingDirectoryURL: workingDirectory,
      initialSize: size,
      initialInput: initialInput,
      scrollback: scrollback
    )
  }

  #if os(Windows)
    /// A program of the system's folder: `cmd.exe`, `PING.EXE`, Windows PowerShell.
    static func systemProgram(_ relativePath: String) -> String {
      let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
      return root + #"\System32\"# + relativePath
    }

    static var commandShell: String { systemProgram("cmd.exe") }
    static var powerShell: String { systemProgram(#"WindowsPowerShell\v1.0\powershell.exe"#) }

    /// Windows PowerShell running `script`, without a profile nor a banner. Interactive: `Read-Host`
    /// refuses to read otherwise.
    static func powerShellSpec(
      _ script: String,
      size: TerminalSize = .default,
      initialInput: String? = nil
    ) -> TerminalSpec {
      spec(
        executable: powerShell,
        arguments: ["-NoLogo", "-NoProfile", "-Command", script],
        size: size,
        initialInput: initialInput)
    }
  #endif

  static func makeSession(
    script: String,
    size: TerminalSize = .default,
    initialInput: String? = nil,
    scrollback: TerminalScrollbackLimits = .default
  ) throws -> PTYTerminalSession {
    try PTYTerminalSession.start(
      id: TerminalID(),
      spec: spec(
        script: script,
        size: size,
        initialInput: initialInput,
        scrollback: scrollback
      )
    )
  }
}

struct TerminalOutcome: Sendable {
  var state: TerminalProcessState
  var bytes: [UInt8]

  var text: String {
    String(decoding: bytes, as: UTF8.self)
  }
}

// Collects every event until the session finalizes. A watchdog kills the process so that a
// regression fails the test instead of hanging the suite.
func runToCompletion(
  _ session: PTYTerminalSession,
  timeout: Duration = .seconds(15)
) async -> TerminalOutcome {
  let attachment = await session.attach()
  let watchdog = Task {
    try? await Task.sleep(for: timeout)
    await session.kill()
  }
  defer { watchdog.cancel() }

  var outcome = TerminalOutcome(state: attachment.state, bytes: attachment.history.bytes)
  for await event in attachment.events {
    switch event {
    case .output(let chunk):
      outcome.bytes.append(contentsOf: chunk)
    case .stateChanged(let state):
      outcome.state = state
    case .historyTruncated, .outputDropped, .outputPulse:
      break
    }
  }
  return outcome
}

actor TerminalObserver {
  private var bytes: [UInt8] = []
  private var lastState: TerminalProcessState
  private var isFinished = false
  private var consumer: Task<Void, Never>?

  init(state: TerminalProcessState) {
    lastState = state
  }

  static func attach(to session: PTYTerminalSession) async -> TerminalObserver {
    let attachment = await session.attach()
    let observer = TerminalObserver(state: attachment.state)
    await observer.consume(attachment.events)
    return observer
  }

  private func consume(_ events: AsyncStream<TerminalEvent>) {
    consumer = Task { [weak self] in
      for await event in events {
        await self?.ingest(event)
      }
      await self?.markFinished()
    }
  }

  private func ingest(_ event: TerminalEvent) {
    switch event {
    case .output(let chunk):
      bytes.append(contentsOf: chunk)
    case .stateChanged(let state):
      lastState = state
    case .historyTruncated, .outputDropped, .outputPulse:
      break
    }
  }

  private func markFinished() {
    isFinished = true
  }

  var text: String {
    String(decoding: bytes, as: UTF8.self)
  }

  var state: TerminalProcessState {
    lastState
  }

  func waitForText(
    _ needle: String,
    occurrences: Int = 1,
    timeout: Duration = .seconds(10)
  ) async -> Bool {
    var waited = Duration.zero
    while waited < timeout {
      if text.components(separatedBy: needle).count > occurrences { return true }
      waited += await sleepCountingRunTime()
    }
    return text.components(separatedBy: needle).count > occurrences
  }

  func waitForCompletion(timeout: Duration = .seconds(10)) async -> Bool {
    var waited = Duration.zero
    while waited < timeout {
      if isFinished { return true }
      waited += await sleepCountingRunTime()
    }
    return isFinished
  }

  func cancel() {
    consumer?.cancel()
  }
}

/// Sleeps a poll's interval, and says how much of the wait to count: a runner that stalled the
/// process wakes it much later than asked, and that time is not the condition's.
func sleepCountingRunTime(_ interval: Duration = .milliseconds(20)) async -> Duration {
  let asleep = ContinuousClock.now
  try? await Task.sleep(for: interval)
  return min(ContinuousClock.now - asleep, interval * 5)
}

func eventually(
  timeout: Duration = .seconds(10),
  _ condition: () async -> Bool
) async -> Bool {
  var waited = Duration.zero
  // A cancelled test stops waiting: its sleeps would no longer sleep, and the loop would spin.
  while waited < timeout, !Task.isCancelled {
    if await condition() { return true }
    waited += await sleepCountingRunTime()
  }
  return await condition()
}

#if os(Windows)
  func isProcessAlive(_ processIdentifier: Int32) -> Bool {
    let access = DWORD(SYNCHRONIZE) | DWORD(PROCESS_QUERY_LIMITED_INFORMATION)
    guard let process = OpenProcess(access, false, DWORD(bitPattern: processIdentifier)) else {
      return false
    }
    defer { _ = CloseHandle(process) }
    return WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
  }

  /// Ends a process from outside the session, as the Task Manager does.
  @discardableResult
  func killFromOutside(_ processIdentifier: Int32) -> Bool {
    guard
      let process = OpenProcess(
        DWORD(PROCESS_TERMINATE), false, DWORD(bitPattern: processIdentifier))
    else { return false }
    defer { _ = CloseHandle(process) }
    return TerminateProcess(process, 9)
  }
#else
  func isProcessAlive(_ processIdentifier: pid_t) -> Bool {
    kill(processIdentifier, 0) == 0 || errno == EPERM
  }

  /// Ends a process from outside the session, as `kill -9` does.
  @discardableResult
  func killFromOutside(_ processIdentifier: pid_t) -> Bool {
    kill(processIdentifier, SIGKILL) == 0
  }
#endif

#if !canImport(Darwin)
  /// The host fixture, built next to the test executable (#502): Windows and Linux run the tests
  /// from an executable, not from a bundle the Mac loads.
  func hostFixtureURL() throws -> URL {
    let executable = try #require(Bundle.main.executableURL)
    #if os(Windows)
      let name = "VibeTerminalHostFixture.exe"
    #else
      let name = "VibeTerminalHostFixture"
    #endif
    let fixture = executable.deletingLastPathComponent().appendingPathComponent(name)
    try #require(FileManager.default.isExecutableFile(atPath: fixture.path))
    return fixture
  }
#endif
