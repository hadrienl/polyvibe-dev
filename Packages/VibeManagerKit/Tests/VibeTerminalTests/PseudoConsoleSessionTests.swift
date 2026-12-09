#if os(Windows)
  import Foundation
  import Testing
  import VibeApplication
  import VibeDomain

  @testable import VibeTerminal

  /// What `PTYTerminalSessionTests` and `PTYTerminalSupervisorTests` check with `/bin/sh` on the
  /// Mac and Linux, checked on Windows with `cmd.exe` and PowerShell in a pseudo console (#501).
  /// Waits are longer: PowerShell takes seconds to start on a runner.
  @Suite("A terminal in a Windows pseudo console", .timeLimit(.minutes(5)))
  struct PseudoConsoleSessionTests {
    private static let wait = Duration.seconds(60)

    /// A PowerShell that prints the size its console has whenever it changes, for a minute.
    private static let sizeWatcher = """
      $last = ''
      for ($i = 0; $i -lt 600; $i++) {
        $size = 'size:{0}x{1}' -f [Console]::WindowWidth, [Console]::WindowHeight
        if ($size -ne $last) { Write-Host $size; $last = $size }
        Start-Sleep -Milliseconds 100
      }
      """

    @Test("The program reads the size its console was started with, then each resize")
    func followsResizes() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          Self.sizeWatcher, size: TerminalSize(columns: 100, rows: 30)))
      let observer = await TerminalObserver.attach(to: session)

      #expect(await observer.waitForText("size:100x30", timeout: Self.wait))

      await session.resize(to: TerminalSize(columns: 132, rows: 43))
      #expect(await observer.waitForText("size:132x43", timeout: Self.wait))

      // A redraw makes the console a row shorter, then gives its size back (#367).
      await session.redraw(holdingFor: .seconds(1))
      #expect(await observer.waitForText("size:132x42", timeout: Self.wait))
      #expect(await observer.waitForText("size:132x43", occurrences: 2, timeout: Self.wait))
      await session.stop(gracePeriod: .seconds(2))
    }

    @Test("An unusable or unchanged size is ignored")
    func ignoresUnusableResize() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          Self.sizeWatcher, size: TerminalSize(columns: 100, rows: 30)))
      let observer = await TerminalObserver.attach(to: session)
      #expect(await observer.waitForText("size:100x30", timeout: Self.wait))

      await session.resize(to: TerminalSize(columns: 0, rows: 0))
      await session.resize(to: TerminalSize(columns: 100, rows: 30))
      await session.resize(to: TerminalSize(columns: 120, rows: 40))

      #expect(await observer.waitForText("size:120x40", timeout: Self.wait))
      #expect(await !observer.text.contains("size:0x0"))
      await session.stop(gracePeriod: .seconds(2))
    }

    @Test("Input written to the session reaches the program")
    func writesInput() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          "Write-Host 'ready'; $line = Read-Host; Write-Host \"got:$line\""))
      let observer = await TerminalObserver.attach(to: session)
      #expect(await observer.waitForText("ready", timeout: Self.wait))

      // Enter is a carriage return on a console's keyboard.
      await session.write(Array("ping\r".utf8))

      #expect(await observer.waitForText("got:ping", timeout: Self.wait))
      #expect(await observer.waitForCompletion(timeout: Self.wait))
      #expect(await session.state() == .exited(code: 0))
    }

    @Test("The initial input reaches the program unchanged")
    func deliversInitialInput() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          "$line = Read-Host; Write-Host \"prompt:$line\"",
          initialInput: "a&b|\"c\"'d'%PATH%\r"))

      let outcome = await runToCompletion(session, timeout: Self.wait)

      #expect(outcome.text.contains("prompt:a&b|\"c\"'d'%PATH%"))
      #expect(outcome.state == .exited(code: 0))
    }

    @Test("The program runs on a console, not a pipe")
    func runsOnAConsole() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          "if ([Console]::IsOutputRedirected) { 'REDIRECTED' } else { 'ON_CONSOLE' }"))

      let outcome = await runToCompletion(session, timeout: Self.wait)

      #expect(outcome.text.contains("ON_CONSOLE"))
      #expect(!outcome.text.contains("REDIRECTED"))
    }

    @Test("A batch file runs through cmd.exe, its arguments reaching it as given")
    func runsABatchFile() async throws {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-batch-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let script = directory.appendingPathComponent("echo-args.cmd")
      // `%1` as it came, quotes included: unquoted by `%~1`, the `&` would end the script's own
      // `echo` there.
      try "@echo batch:%1\r\n@exit /b 3\r\n".write(to: script, atomically: true, encoding: .utf8)

      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.spec(
          executable: PseudoConsoleLauncher.nativePath(script), arguments: ["a&b"]))
      let outcome = await runToCompletion(session, timeout: Self.wait)

      #expect(outcome.text.contains("batch:\"a&b\""), "\(outcome.text)")
      #expect(outcome.state == .exited(code: 3))
    }

    @Test("A program that writes and leaves at once is read to its last line, every time")
    func shortProgramsKeepTheirLastLine() async throws {
      // The console draws a frame at a time, and is closed as soon as the child has left: its last
      // frame must still bring the line. Twenty in a row, each must keep it.
      for index in 1...20 {
        let session = try PTYTerminalSession.start(
          id: TerminalID(),
          spec: TerminalTestSupport.spec(
            executable: TerminalTestSupport.commandShell,
            arguments: ["/c", "echo", "last-line-\(index)"]))
        let outcome = await runToCompletion(session, timeout: Self.wait)
        #expect(outcome.text.contains("last-line-\(index)"), "run \(index)")
        #expect(outcome.state == .exited(code: 0))
      }
    }

    @Test("Stopping a session stops every process its child started")
    func stopsTheWholeTree() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec(
          """
          $child = Start-Process -FilePath ping -ArgumentList '-n','600','127.0.0.1' -PassThru -WindowStyle Hidden
          Write-Host "child:$($child.Id)"
          Start-Sleep -Seconds 120
          """))
      let observer = await TerminalObserver.attach(to: session)
      #expect(await observer.waitForText("child:", timeout: Self.wait))
      #expect(
        await eventually(timeout: .seconds(10)) {
          await observer.text.components(separatedBy: "child:").dropFirst().first?
            .contains { !$0.isNumber } ?? false
        })
      let text = await observer.text
      let digits = text.components(separatedBy: "child:").dropFirst().first?.prefix(
        while: \.isNumber)
      let child = try #require(Int32(String(digits ?? "")))
      #expect(isProcessAlive(child))

      await session.stop(gracePeriod: .milliseconds(500))

      #expect(await session.state().isFinished)
      #expect(await eventually(timeout: .seconds(30)) { !isProcessAlive(child) })
      #expect(
        await eventually(timeout: .seconds(30)) { session.dedicatedThreadCountForTesting == 0 })
    }

    @Test("Stopping a session closes its console first, then kills what is left")
    func stopEndsTheSession() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec("Write-Host 'waiting'; Start-Sleep -Seconds 120"))
      let observer = await TerminalObserver.attach(to: session)
      #expect(await observer.waitForText("waiting", timeout: Self.wait))
      let processIdentifier = await session.processIdentifierForTesting

      let stoppedAt = ContinuousClock.now
      await session.stop(gracePeriod: .seconds(3))
      let stopped = ContinuousClock.now - stoppedAt

      print("[#501] PowerShell stopped in \(stopped), as \(await session.state())")
      // Within the grace period, and as a console's closing ends a program
      // (`STATUS_CONTROL_C_EXIT`): the close did it, not the job killed after it.
      #expect(stopped < .seconds(3))
      #expect(await session.state() == .exited(code: Int32(bitPattern: 0xC000_013A)))
      #expect(await eventually(timeout: .seconds(30)) { !isProcessAlive(processIdentifier) })
    }

    @Test("Writes, resizes and stops on a finished session are ignored")
    func ignoresOperationsAfterTheEnd() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.spec(
          executable: TerminalTestSupport.commandShell, arguments: ["/c", "exit 0"]))
      _ = await runToCompletion(session, timeout: Self.wait)

      await session.write(Array("ignored\r".utf8))
      await session.resize(to: TerminalSize(columns: 200, rows: 60))
      await session.redraw(holdingFor: .zero)
      await session.stop(gracePeriod: .milliseconds(100))
      await session.kill()

      #expect(await session.state() == .exited(code: 0))
    }

    @Test("A late attachment replays the history")
    func replaysHistory() async throws {
      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.powerShellSpec("Write-Host 'EARLY'; Start-Sleep -Seconds 60"))
      let observer = await TerminalObserver.attach(to: session)
      #expect(await observer.waitForText("EARLY", timeout: Self.wait))

      let attachment = await session.attach()

      #expect(String(decoding: attachment.history.bytes, as: UTF8.self).contains("EARLY"))
      await session.stop(gracePeriod: .seconds(1))
    }

    @Test("A missing program, or a missing folder, is reported as such")
    func reportsLaunchFailures() throws {
      let missing = TerminalTestSupport.systemProgram("definitely-not-a-program.exe")
      #expect(throws: TerminalError.executableNotFound(path: missing)) {
        _ = try PTYTerminalSession.start(
          id: TerminalID(), spec: TerminalTestSupport.spec(executable: missing, arguments: []))
      }

      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-missing-\(UUID().uuidString)", isDirectory: true)
      let spec = TerminalTestSupport.spec(
        executable: TerminalTestSupport.commandShell, arguments: ["/c", "exit 0"],
        workingDirectory: folder)
      #expect(
        throws: TerminalError.workingDirectoryUnavailable(
          path: PseudoConsoleLauncher.nativePath(folder))
      ) {
        _ = try PTYTerminalSession.start(id: TerminalID(), spec: spec)
      }
    }

    @Test("The program runs in the folder it was given")
    func runsInItsFolder() async throws {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-folder-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      try "present".write(
        to: directory.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)

      let session = try PTYTerminalSession.start(
        id: TerminalID(),
        spec: TerminalTestSupport.spec(
          executable: TerminalTestSupport.commandShell, arguments: ["/c", "type", "marker.txt"],
          workingDirectory: directory))
      let outcome = await runToCompletion(session, timeout: Self.wait)

      #expect(outcome.text.contains("present"))
      #expect(outcome.state == .exited(code: 0))
    }

    @Test("The default shell starts, and runs what is typed into it")
    func startsTheDefaultShell() async throws {
      let spec = TerminalSpec.loginShell(
        workingDirectoryURL: FileManager.default.temporaryDirectory)
      let session = try PTYTerminalSession.start(id: TerminalID(), spec: spec)
      let observer = await TerminalObserver.attach(to: session)

      // `echo` in PowerShell and in cmd.exe alike: typed, then printed.
      await session.write(Array("echo SHELL_READY\r".utf8))

      #expect(await observer.waitForText("SHELL_READY", occurrences: 2, timeout: Self.wait))
      await session.stop(gracePeriod: .seconds(3))
      #expect(await session.state().isFinished)
    }

    @Test("The supervisor refuses a second terminal for a live one, and restarts a finished one")
    func supervisorKeepsOneTerminalPerIdentifier() async throws {
      let supervisor = PTYTerminalSupervisor()
      let id = TerminalID()
      let waiting = TerminalTestSupport.spec(
        executable: TerminalTestSupport.systemProgram("PING.EXE"),
        arguments: ["-n", "600", "127.0.0.1"])
      let first = try await supervisor.start(waiting, for: id)

      await #expect(throws: TerminalError.sessionAlreadyRunning(id)) {
        _ = try await supervisor.start(waiting, for: id)
      }

      await first.kill()
      let second = try await supervisor.start(waiting, for: id)
      #expect(await supervisor.session(for: id) != nil)
      await second.stop(gracePeriod: .milliseconds(300))
    }

    @Test("Stopping every session leaves no process behind")
    func stopAllLeavesNothing() async throws {
      let supervisor = PTYTerminalSupervisor()
      var identifiers: [Int32] = []
      for _ in 0..<3 {
        let session = try await supervisor.start(
          TerminalTestSupport.spec(
            executable: TerminalTestSupport.systemProgram("PING.EXE"),
            arguments: ["-n", "600", "127.0.0.1"]),
          for: TerminalID())
        _ = await eventually(timeout: .seconds(30)) {
          if case .running = await session.state() { return true }
          return false
        }
        if case .running(let processIdentifier) = await session.state() {
          identifiers.append(processIdentifier)
        }
      }
      #expect(identifiers.count == 3)

      await supervisor.stopAll(gracePeriod: .milliseconds(300))

      for identifier in identifiers {
        #expect(await eventually(timeout: .seconds(30)) { !isProcessAlive(identifier) })
      }
      #expect(await supervisor.runningCount() == 0)
    }
  }
#endif
