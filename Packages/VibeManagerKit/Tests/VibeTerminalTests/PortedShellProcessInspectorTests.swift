#if !canImport(Darwin)
  import Foundation
  import Testing
  import VibeApplication
  import VibeDomain

  @testable import VibeTerminal

  #if os(Windows)
    import WinSDK
  #endif

  /// What `ShellProcessInspectorTests` checks on the Mac, checked on Linux and Windows (#504) with
  /// real shells in a terminal: the folder a shell moved to, the command it runs, then none.
  @Suite("Reading a side terminal's shell, outside the Mac", .timeLimit(.minutes(5)))
  struct PortedShellProcessInspectorTests {
    /// A shell to start, how it is told to move and to wait, and the title that command reads as.
    struct Shell: CustomTestStringConvertible, Sendable {
      let name: String
      let executable: String
      let arguments: [String]
      let changeDirectory: @Sendable (String) -> String
      let longCommand: String
      let expectedTitle: String

      var testDescription: String { name }
    }

    #if os(Linux)
      static let shells: [Shell] = [
        Shell(
          name: "bash", executable: "/bin/bash", arguments: ["--norc", "--noprofile", "-i"],
          changeDirectory: { "cd '\($0)'" }, longCommand: "sleep 300", expectedTitle: "sleep 300")
      ]
      static let wait = Duration.seconds(20)
      typealias Inspector = LinuxShellProcessInspector

      static func temporaryDirectory() -> String {
        URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
      }

      static func comparable(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      }
    #else
      /// `cmd.exe`, 64-bit then the 32-bit one under WOW64, whose own folder is in a block of
      /// its own; then the PowerShells as the drawer starts them, with their prompt hook.
      static let shells: [Shell] = {
        let ping = "ping -n 300 127.0.0.1"
        let commandShell = { (name: String, path: String) in
          Shell(
            name: name, executable: path, arguments: [],
            changeDirectory: { "cd /d \"\($0)\"" }, longCommand: ping, expectedTitle: ping)
        }
        let powerShell = { (name: String, shell: DefaultShell) in
          Shell(
            name: name, executable: shell.path, arguments: shell.arguments,
            changeDirectory: { "Set-Location -LiteralPath '\($0)'" }, longCommand: ping,
            // PowerShell names the program by its path: `C:\Windows\system32\PING.EXE`.
            expectedTitle: ping)
        }
        var shells = [commandShell("cmd.exe", TerminalTestSupport.commandShell)]
        let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let wow64 = root + #"\SysWOW64\cmd.exe"#
        if FileManager.default.fileExists(atPath: wow64) {
          shells.append(commandShell("32-bit cmd.exe", wow64))
        }
        shells.append(
          powerShell(
            "Windows PowerShell",
            DefaultShell(
              path: TerminalTestSupport.powerShell, arguments: DefaultShell.powerShellArguments)))
        let environment = ProcessInfo.processInfo.environment
        let found = DefaultShell.windows(environment: environment)
        if found.path.lowercased().hasSuffix("pwsh.exe") {
          shells.append(powerShell("pwsh", found))
        }
        return shells
      }()
      /// PowerShell takes seconds to start on a runner.
      static let wait = Duration.seconds(60)
      typealias Inspector = WindowsShellProcessInspector

      static func temporaryDirectory() -> String {
        WindowsProcessMemory.trimmingSeparator(NSTemporaryDirectory())
      }

      /// The same folder may be named in full or by its short name (`RUNNER~1`), in any case.
      static func comparable(_ path: String) -> String {
        let long = path.withCString(encodedAs: UTF16.self) { source -> String in
          var buffer = [UInt16](repeating: 0, count: 32_768)
          let length = GetLongPathNameW(source, &buffer, DWORD(buffer.count))
          guard length > 0, Int(length) < buffer.count else { return path }
          return String(decoding: buffer[..<Int(length)], as: UTF16.self)
        }
        return WindowsProcessMemory.trimmingSeparator(long)
          .lowercased()
      }
    #endif

    @Test(
      "The folder a shell moved to, and the command it runs in the foreground, then none",
      arguments: shells)
    func followsTheShell(_ shell: Shell) async throws {
      let separator = Self.temporaryDirectory().contains(#"\"#) ? #"\"# : "/"
      let destination =
        Self.temporaryDirectory() + separator + "VibeInspector-\(UUID().uuidString)"
      try FileManager.default.createDirectory(
        atPath: destination, withIntermediateDirectories: true)
      #if os(Windows)
        // Whether a process ignores Ctrl+C is passed down to the processes it starts: a runner
        // that starts its steps ignoring it would leave ⌃C no effect on the shell's command. Not
        // ignored here, as for an application started from the desktop.
        _ = SetConsoleCtrlHandler(nil, false)
      #endif
      let supervisor = PTYTerminalSupervisor()
      // The shell is stopped before its folder is removed: Windows refuses to remove a folder a
      // process is in. Waited for, even when the test ends early.
      do {
        try await follow(shell, into: destination, supervisor: supervisor)
      } catch {
        await supervisor.stopAll(gracePeriod: .milliseconds(500))
        try? FileManager.default.removeItem(atPath: destination)
        throw error
      }
      await supervisor.stopAll(gracePeriod: .milliseconds(500))
      try? FileManager.default.removeItem(atPath: destination)
    }

    private func follow(
      _ shell: Shell, into destination: String, supervisor: PTYTerminalSupervisor
    ) async throws {
      let session = try await supervisor.start(
        TerminalSpec(
          executableURL: URL(fileURLWithPath: shell.executable),
          arguments: shell.arguments,
          environment: TerminalEnvironment.make(),
          workingDirectoryURL: URL(fileURLWithPath: Self.temporaryDirectory(), isDirectory: true),
          role: .auxiliary),
        for: TerminalID())
      var pid: Int32?
      _ = await eventually(timeout: Self.wait) {
        if case .running(let identifier) = await session.state() { pid = identifier }
        return pid != nil
      }
      let shellIdentifier = try #require(pid, "the shell did not start")
      let inspector = Inspector()
      let expected = Self.comparable(destination)

      await session.write(shell.changeDirectory(destination) + "\r")
      var last: ShellProcessSnapshot?
      let moved = await eventually(timeout: Self.wait) {
        last = await inspector.inspect(processIdentifier: shellIdentifier)
        return last?.currentDirectory.map(Self.comparable) == expected
      }
      #expect(moved, "last seen in \(last?.currentDirectory ?? "nothing")")

      await session.write(shell.longCommand + "\r")
      let busy = await eventually(timeout: Self.wait) {
        last = await inspector.inspect(processIdentifier: shellIdentifier)
        return last?.foregroundCommand?.lowercased() == shell.expectedTitle
      }
      #expect(busy, "last seen running \(last?.foregroundCommand ?? "nothing")")

      // ⌃C: back at the prompt, in the same folder, long before the command would have ended.
      await session.write([0x03])
      let idle = await eventually(timeout: .seconds(20)) {
        last = await inspector.inspect(processIdentifier: shellIdentifier)
        return last != nil && last?.foregroundCommand == nil
      }
      #expect(idle, "still running \(last?.foregroundCommand ?? "nothing")")
      #expect(last?.currentDirectory.map(Self.comparable) == expected)

      await session.stop(gracePeriod: .seconds(2))
      #expect(
        await eventually(timeout: Self.wait) {
          await inspector.inspect(processIdentifier: shellIdentifier) == nil
        })
    }

    @Test("A process that is not there says nothing")
    func goneProcess() async {
      #expect(await Inspector().inspect(processIdentifier: 0) == nil)
      #expect(await Inspector().inspect(processIdentifier: -1) == nil)
    }

    #if os(Windows)
      @Test("A Windows program is titled by its name, without its folder nor `.exe`")
      func windowsCommandTitles() {
        #expect(
          CommandTitle.make([#"C:\Windows\system32\PING.EXE"#, "-n", "60", "127.0.0.1"])
            == "PING -n 60 127.0.0.1")
        #expect(
          CommandTitle.make([
            #"C:\Program Files\nodejs\node.exe"#, #"C:\Users\me\AppData\Roaming\npm\vite.js"#,
            "--port", "3000",
          ]) == "vite.js --port 3000")
        #expect(CommandTitle.make(["C:/tools/rg.exe", "TODO"]) == "rg TODO")
        #expect(
          CommandTitle.make([
            #"C:\Program Files\nodejs\node.exe"#,
            #"C:\Program Files\nodejs\node_modules\npm\bin\npm-cli.js"#, "run", "dev",
          ]) == "npm run dev")
        #expect(
          WindowsShellProcessInspector.arguments(of: #""C:\Program Files\x.exe" "a b" c"#)
            == [#"C:\Program Files\x.exe"#, "a b", "c"])
      }

      @Test("A folder is named without the separator Windows keeps after it, but a drive's root")
      func trimsTheSeparator() {
        let memory = WindowsProcessMemory.self
        #expect(memory.trimmingSeparator(#"C:\Users\me\"#) == #"C:\Users\me"#)
        #expect(memory.trimmingSeparator(#"C:\"#) == #"C:\"#)
        #expect(memory.trimmingSeparator(#"\\server\share\dir\"#) == #"\\server\share\dir"#)
      }
    #endif
  }
#endif
