// Windows (#485): the commands are Windows's own, a Job Object stands for the process group, and
// `TerminateJobObject` for the signals. The Mac and Linux run `BoundedProcessTests`.
#if os(Windows)
  import Foundation
  import Testing
  import WinSDK

  @testable import VibeProcess

  @Suite("Windows process", .timeLimit(.minutes(3)))
  struct WindowsProcessTests {
    private static let systemRoot =
      ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
    private static let commandShell = systemRoot + #"\System32\cmd.exe"#
    private static let powerShell = systemRoot + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#
    private static let ping = systemRoot + #"\System32\PING.EXE"#
    private static let find = systemRoot + #"\System32\find.exe"#
    /// What a Windows program needs to start, in a test: the test's own environment.
    private static let environment = ProcessInfo.processInfo.environment

    private func commandShell(
      _ script: String,
      environment: [String: String] = Self.environment,
      timeout: Duration = .seconds(30),
      outputByteLimit: Int = BoundedProcess.defaultOutputByteLimit
    ) -> BoundedProcessRequest {
      BoundedProcessRequest(
        executablePath: Self.commandShell, arguments: ["/d", "/s", "/c", script],
        environment: environment, timeout: timeout, outputByteLimit: outputByteLimit,
        terminationGrace: .milliseconds(300))
    }

    /// PowerShell takes seconds to start on a busy runner: its timeouts leave room for that.
    private func powerShell(_ script: String, timeout: Duration) -> BoundedProcessRequest {
      BoundedProcessRequest(
        executablePath: Self.powerShell,
        arguments: [
          "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command",
          script,
        ],
        environment: Self.environment, timeout: timeout, terminationGrace: .milliseconds(300))
    }

    /// A script that starts a grandchild — `ping`, for a minute — then writes its own pid and the
    /// grandchild's to `file`.
    private func startingGrandchild(writingTo file: String) -> String {
      "$child = Start-Process -FilePath '\(Self.ping)' -ArgumentList '-n','60','127.0.0.1' "
        + "-NoNewWindow -PassThru; Set-Content -LiteralPath '\(file)' -Value \"$PID $($child.Id)\"; "
    }

    private func temporaryFile() -> String {
      var directory = NSTemporaryDirectory()
      if !directory.hasSuffix("\\") && !directory.hasSuffix("/") { directory += "\\" }
      return directory + "vibe-process-\(UUID().uuidString).txt"
    }

    /// The two pids the script wrote, once it has written them.
    private func writtenProcesses(_ file: String) -> (parent: pid_t, grandchild: pid_t)? {
      guard let data = FileManager.default.contents(atPath: file) else { return nil }
      let pids = text(data).split(separator: " ").compactMap { pid_t($0) }
      guard pids.count == 2 else { return nil }
      return (pids[0], pids[1])
    }

    private func text(_ data: Data) -> String {
      String(decoding: data, as: UTF8.self)
        .replacingOccurrences(of: "\r\n", with: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAlive(_ pid: pid_t) -> Bool {
      guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid)) else {
        return false
      }
      defer { _ = CloseHandle(process) }
      return WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
    }

    @Test("It captures both streams and the exit status")
    func capturesOutput() async throws {
      let result = try await BoundedProcess.run(commandShell("echo out& echo err 1>&2& exit /b 3"))

      #expect(result.termination == .exited(3))
      #expect(text(result.standardOutput) == "out")
      #expect(text(result.standardError) == "err")
      #expect(!result.outputTruncated)
    }

    @Test("The environment is exactly the one given: nothing of the application leaks")
    func explicitEnvironment() async throws {
      let result = try await BoundedProcess.run(
        commandShell("echo [%ONLY%] [%USERNAME%]", environment: ["ONLY": "this"]))

      // An undefined variable is left as written.
      #expect(text(result.standardOutput) == "[this] [%USERNAME%]")
    }

    @Test("Without input, a command reads the end of it at once")
    func noInput() async throws {
      let result = try await BoundedProcess.run(commandShell("findstr x & echo done"))
      #expect(text(result.standardOutput) == "done")
    }

    @Test("An input is written, then closed: a command reading to the end gets all of it")
    func input() async throws {
      var request = BoundedProcessRequest(
        executablePath: Self.find, arguments: ["/c", "/v", ""], environment: Self.environment,
        timeout: .seconds(30))
      request.standardInput = BoundedProcessInput(
        data: Data(String(repeating: "aaaaaaaaa\n", count: 20_000).utf8))
      let result = try await BoundedProcess.run(request)
      #expect(text(result.standardOutput) == "20000")
    }

    @Test("An input can stay open until the output holds an answer, and not a moment longer")
    func inputKeptOpenUntilAnswered() async throws {
      var request = powerShell(
        "while (($line = [Console]::In.ReadLine()) -ne $null) { "
          + "[Console]::Out.WriteLine(\"got $line\"); [Console]::Out.Flush() }; "
          + "[Console]::Out.WriteLine('end')",
        timeout: .seconds(90))
      request.standardInput = BoundedProcessInput(
        data: Data("one\ntwo\n".utf8), closeOnceOutputContains: Data("got two".utf8))
      let result = try await BoundedProcess.run(request)
      #expect(text(result.standardOutput) == "got one\ngot two\nend")
      #expect(!result.didTimeOut)
    }

    @Test("A command that never answers is still bounded by its timeout")
    func inputKeptOpenTimesOut() async throws {
      var request = BoundedProcessRequest(
        executablePath: Self.find, arguments: ["/c", "/v", ""], environment: Self.environment,
        timeout: .seconds(1))
      request.standardInput = BoundedProcessInput(
        data: Data("x\n".utf8), closeOnceOutputContains: Data("never".utf8))
      let result = try await BoundedProcess.run(request)
      #expect(result.didTimeOut)
    }

    @Test("A command that leaves without reading its input costs nothing")
    func unreadInput() async throws {
      var request = commandShell("exit /b 3")
      request.standardInput = BoundedProcessInput(data: Data(repeating: 0x61, count: 1_000_000))
      let result = try await BoundedProcess.run(request)
      #expect(result.termination == .exited(3))
    }

    @Test("Output beyond the limit is drained, dropped and reported")
    func truncates() async throws {
      let result = try await BoundedProcess.run(
        commandShell(
          "for /L %i in (1,1,20000) do @echo 0123456789", timeout: .seconds(60),
          outputByteLimit: 4096))

      #expect(result.termination == .exited(0))
      #expect(result.standardOutput.count == 4096)
      #expect(result.outputTruncated)
    }

    @Test("A timeout stops the command and every process it started")
    func timeoutStopsTree() async throws {
      let file = temporaryFile()
      defer { try? FileManager.default.removeItem(atPath: file) }
      let clock = ContinuousClock()
      let start = clock.now
      let result = try await BoundedProcess.run(
        powerShell(startingGrandchild(writingTo: file) + "Start-Sleep 120", timeout: .seconds(30)))

      #expect(result.didTimeOut)
      #expect(clock.now - start < .seconds(90))
      let written = try #require(writtenProcesses(file))
      await waitUntil("the command is gone") { !isAlive(written.parent) }
      await waitUntil("the grandchild is gone") { !isAlive(written.grandchild) }
    }

    @Test("What a command leaves behind when it exits is stopped with it")
    func sweepsLeftovers() async throws {
      let file = temporaryFile()
      defer { try? FileManager.default.removeItem(atPath: file) }
      let result = try await BoundedProcess.run(
        powerShell(startingGrandchild(writingTo: file) + "exit 0", timeout: .seconds(90)))

      #expect(result.termination == .exited(0))
      let written = try #require(writtenProcesses(file))
      #expect(!ChildProcessGroupGuard.isRegistered(written.parent))
      await waitUntil("what the command left behind is gone") { !isAlive(written.grandchild) }
    }

    @Test("Cancelling the task stops the command and its tree instead of waiting for the timeout")
    func cancellation() async throws {
      let file = temporaryFile()
      defer { try? FileManager.default.removeItem(atPath: file) }
      let request = powerShell(
        startingGrandchild(writingTo: file) + "Start-Sleep 120", timeout: .seconds(120))
      let clock = ContinuousClock()
      let start = clock.now
      let task = Task { try await BoundedProcess.run(request) }

      await waitUntil("the command has written its pids") { writtenProcesses(file) != nil }
      let written = try #require(writtenProcesses(file))
      #expect(ChildProcessGroupGuard.isRegistered(written.parent))
      task.cancel()

      await #expect(throws: BoundedProcessError.cancelled) { try await task.value }
      #expect(clock.now - start < request.timeout)
      await waitUntil("the command is gone") { !isAlive(written.parent) }
      await waitUntil("the grandchild is gone") { !isAlive(written.grandchild) }
    }

    @Test("Closing a child's job, as the application's exit or crash does, kills its tree")
    func guardKillsTrees() async throws {
      let file = temporaryFile()
      defer { try? FileManager.default.removeItem(atPath: file) }
      let process = try StreamingProcess(
        executablePath: Self.powerShell,
        arguments: [
          "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
          startingGrandchild(writingTo: file) + "Start-Sleep 120",
        ],
        environment: Self.environment)
      defer { process.stop() }

      await waitUntil("the command has written its pids") { writtenProcesses(file) != nil }
      let written = try #require(writtenProcesses(file))
      // Not `killRegisteredGroups()`: it would kill the other tests' commands, which run alongside.
      // Closing the only handle to the job is what the application's end does, however it ends.
      ChildProcessGroupGuard.unregister(process.processIdentifier)

      await waitUntil("the command is gone") { !isAlive(written.parent) }
      await waitUntil("the grandchild is gone") { !isAlive(written.grandchild) }
    }

    @Test("A missing executable or working directory is a launch failure, with its code")
    func launchFailure() async {
      await #expect {
        try await BoundedProcess.run(
          BoundedProcessRequest(
            executablePath: #"C:\nonexistent\binary.exe"#, arguments: [], environment: [:],
            timeout: .seconds(5)))
      } throws: { error in
        // ERROR_FILE_NOT_FOUND or ERROR_PATH_NOT_FOUND.
        [.launchFailed(code: 2), .launchFailed(code: 3)].contains(error as? BoundedProcessError)
      }
      await #expect(throws: BoundedProcessError.launchFailed(code: 267)) {  // ERROR_DIRECTORY
        try await BoundedProcess.run(
          BoundedProcessRequest(
            executablePath: Self.commandShell, arguments: ["/c", "echo"],
            environment: Self.environment, workingDirectoryPath: #"C:\nonexistent\folder"#,
            timeout: .seconds(5)))
      }
    }

    @Test("The working directory is the one given")
    func workingDirectory() async throws {
      let result = try await BoundedProcess.run(
        BoundedProcessRequest(
          executablePath: Self.commandShell, arguments: ["/d", "/c", "cd"],
          environment: Self.environment, workingDirectoryPath: Self.systemRoot,
          timeout: .seconds(30)))

      #expect(text(result.standardOutput).lowercased() == Self.systemRoot.lowercased())
    }

    @Test("Each argument is quoted the way the C runtime reads it back")
    func quoting() {
      #expect(BoundedProcess.quoted("plain") == "plain")
      #expect(BoundedProcess.quoted("") == #""""#)
      #expect(BoundedProcess.quoted("two words") == #""two words""#)
      #expect(BoundedProcess.quoted(#"say "hi""#) == #""say \"hi\"""#)
      #expect(BoundedProcess.quoted(#"C:\dir\"#) == #"C:\dir\"#)
      #expect(BoundedProcess.quoted(#"C:\my dir\"#) == #""C:\my dir\\""#)
      #expect(BoundedProcess.quoted(#"a\\"b"#) == #""a\\\\\"b""#)
      // A quote that a combining mark joins into one character is still a quote.
      #expect(BoundedProcess.quoted("a\"\u{301}b") == "\"a\\\"\u{301}b\"")
      #expect(
        BoundedProcess.commandLine(path: #"C:\a b\c.exe"#, arguments: ["-x", ""])
          == #""C:\a b\c.exe" -x """#)
    }

    @Test("The environment block is sorted without regard to case, and ended twice")
    func environmentBlock() {
      let block = BoundedProcess.environmentBlock(["b": "2", "A": "1"])
      #expect(block == Array("A=1".utf16) + [0] + Array("b=2".utf16) + [0, 0])
      #expect(BoundedProcess.environmentBlock([:]) == [0, 0])
    }

    @Test("A streaming child echoes what it is given, registered while it runs")
    func streamingEchoes() async throws {
      let process = try StreamingProcess(
        executablePath: Self.find, arguments: ["/v", ""], environment: Self.environment)
      #expect(ChildProcessGroupGuard.isRegistered(process.processIdentifier))
      try process.input.write(contentsOf: Data("ping\n".utf8))
      try process.input.close()
      let echoed = try process.output.readToEnd() ?? Data()
      #expect(text(echoed) == "ping")
      await waitUntil("the child has exited") { process.hasExited }
      #expect(!ChildProcessGroupGuard.isRegistered(process.processIdentifier))
    }

    @Test("Stopping a streaming child ends it, and a write afterwards only fails")
    func streamingStops() async throws {
      let process = try StreamingProcess(
        executablePath: Self.ping, arguments: ["-n", "60", "127.0.0.1"],
        environment: Self.environment)
      process.stop()
      await waitUntil("the child has exited") { process.hasExited }
      #expect(throws: (any Error).self) {
        try process.input.write(contentsOf: Data("late\n".utf8))
      }
    }

    @Test("A missing executable is a launch failure, for a streaming child too")
    func streamingMissing() {
      #expect(throws: BoundedProcessError.self) {
        try StreamingProcess(
          executablePath: #"C:\nonexistent\bridge.exe"#, arguments: [],
          environment: Self.environment)
      }
    }
  }
#endif
