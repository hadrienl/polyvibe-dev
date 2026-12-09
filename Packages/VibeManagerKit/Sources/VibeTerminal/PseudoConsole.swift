#if os(Windows)
  import Foundation
  import VibeApplication
  import VibeProcess
  import WinSDK

  /// `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`, a macro Swift does not import.
  private let procThreadAttributePseudoConsole = DWORD_PTR(0x0002_0016)
  /// `WAIT_OBJECT_0`: what a wait answers once the process has exited.
  private let signalled = DWORD(0)

  /// A child run in a Windows pseudo console (ConPTY, #501): what `PseudoTerminal` is on the Mac
  /// and Linux.
  ///
  /// The console host (`conhost.exe`, started by `CreatePseudoConsole`) sits between the session
  /// and the child: it reads what the session writes on one pipe, and writes what the child draws
  /// on the other, as VT sequences. Two things differ from a pseudo terminal:
  /// - the output pipe does not end when the child exits, only when the pseudo console is closed:
  ///   the session closes it once the child has exited, and reads until the pipe breaks;
  /// - closing it waits, before Windows 11 24H2, until the host has written its last frame: it is
  ///   called from a thread of its own while the reader goes on draining the pipe, never from the
  ///   reader's.
  ///
  /// The child is created suspended, put in a Job Object of its own that kills every process in it
  /// once closed, registered with `ChildProcessGroupGuard`, then resumed, as `VibeProcess` starts
  /// its children (#485): the job stands for the process group.
  final class PseudoConsole: @unchecked Sendable {
    let processIdentifier: pid_t
    /// Read by the session's reader; closed by it once the pipe broke.
    let output: HANDLE
    /// Written by the session's writer; closed by it once it stopped.
    let input: HANDLE
    /// The child's own handle, kept until the session ended so that its number is not another's.
    let process: HANDLE

    private let lock = NSLock()
    private var console: HPCON?

    fileprivate init(
      console: HPCON, processIdentifier: pid_t, process: HANDLE, input: HANDLE, output: HANDLE
    ) {
      self.console = console
      self.processIdentifier = processIdentifier
      self.process = process
      self.input = input
      self.output = output
    }

    var isClosed: Bool {
      lock.withLock { console == nil }
    }

    /// Resizes the console. Every program attached to it is told by the console itself, as a
    /// window-size event: no signal is needed, nor any process group.
    func resize(to size: TerminalSize) {
      guard size.isUsable else { return }
      lock.withLock {
        guard let console else { return }
        _ = ResizePseudoConsole(console, coordinates(of: size))
      }
    }

    /// Closes the console, once: its host tells every program still attached that its console is
    /// closing (`CTRL_CLOSE_EVENT`, the hang-up of a console), writes its last frame, then exits,
    /// which breaks the output pipe. Waits for all of it, hence a thread of its own.
    func close(on threads: DedicatedThreads) {
      let console: HPCON? = lock.withLock {
        defer { self.console = nil }
        return self.console
      }
      guard let console else { return }
      // Closed by that thread alone, once: nothing else holds the console any more.
      nonisolated(unsafe) let closing = console
      threads.start { ClosePseudoConsole(closing) }
    }

    /// The child's exit code, once it has exited. Asked of its handle's state rather than of the
    /// code, which a program may set to `STILL_ACTIVE` itself.
    func exitCode() -> Int32? {
      var code: DWORD = 0
      guard WaitForSingleObject(process, 0) == signalled, GetExitCodeProcess(process, &code)
      else { return nil }
      return Int32(bitPattern: code)
    }

    /// Blocks until the child has exited.
    func waitForExit() {
      _ = WaitForSingleObject(process, INFINITE)
    }

    /// Stops every process of the child's job at once, as `VibeProcess` stops a command.
    func terminateTree() {
      ChildProcessGroupGuard.terminate(processIdentifier)
    }

    /// The end of the session: the job is closed, which kills whatever the child left in it, and
    /// the child's handle let go of.
    func release() {
      ChildProcessGroupGuard.unregister(processIdentifier)
      _ = CloseHandle(process)
    }
  }

  private func coordinates(of size: TerminalSize) -> COORD {
    COORD(X: SHORT(clamping: size.columns), Y: SHORT(clamping: size.rows))
  }

  enum PseudoConsoleLauncher {
    static func launch(_ spec: TerminalSpec) throws -> PseudoConsole {
      let executablePath = nativePath(spec.executableURL)
      let workingDirectoryPath = nativePath(spec.workingDirectoryURL)
      try validate(executablePath: executablePath, workingDirectoryPath: workingDirectoryPath)

      // Two pipes: the session writes the keyboard into one, the host draws into the other. The
      // host's ends are duplicated into it by `CreatePseudoConsole`; ours are inherited by nobody.
      var inputRead: HANDLE?
      var inputWrite: HANDLE?
      guard CreatePipe(&inputRead, &inputWrite, nil, 0), let inputRead, let inputWrite else {
        throw TerminalError.pseudoTerminalUnavailable(code: lastError())
      }
      var outputRead: HANDLE?
      var outputWrite: HANDLE?
      guard CreatePipe(&outputRead, &outputWrite, nil, 0), let outputRead, let outputWrite else {
        let failure = lastError()
        _ = CloseHandle(inputRead)
        _ = CloseHandle(inputWrite)
        throw TerminalError.pseudoTerminalUnavailable(code: failure)
      }
      // The host's ends are its own once the console exists, or useless if it does not.
      defer {
        _ = CloseHandle(inputRead)
        _ = CloseHandle(outputWrite)
      }

      var console: HPCON?
      let size = spec.initialSize.isUsable ? spec.initialSize : .default
      let created = CreatePseudoConsole(coordinates(of: size), inputRead, outputWrite, 0, &console)
      guard created >= 0, let console else {
        _ = CloseHandle(inputWrite)
        _ = CloseHandle(outputRead)
        throw TerminalError.pseudoTerminalUnavailable(code: created)
      }

      do {
        let (processIdentifier, process) = try spawn(
          spec, executablePath: executablePath, workingDirectoryPath: workingDirectoryPath,
          console: console)
        return PseudoConsole(
          console: console, processIdentifier: processIdentifier, process: process,
          input: inputWrite, output: outputRead)
      } catch {
        // No program is attached. Our ends go first, so that a host still writing its first frame
        // finds the pipe broken rather than waits on it, and the console closes at once.
        _ = CloseHandle(inputWrite)
        _ = CloseHandle(outputRead)
        ClosePseudoConsole(console)
        throw error
      }
    }

    /// The path Windows names a file by: `C:\…`, never Foundation's `/C:/…`.
    static func nativePath(_ url: URL) -> String {
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    private static func validate(executablePath: String, workingDirectoryPath: String) throws {
      var isDirectory: ObjCBool = false
      // A failing working directory would surface as an opaque `CreateProcessW` error instead of
      // an actionable message, so it is checked before anything is started, as on the Mac.
      guard
        FileManager.default.fileExists(atPath: workingDirectoryPath, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw TerminalError.workingDirectoryUnavailable(path: workingDirectoryPath)
      }
      guard FileManager.default.fileExists(atPath: executablePath, isDirectory: &isDirectory)
      else {
        throw TerminalError.executableNotFound(path: executablePath)
      }
      guard !isDirectory.boolValue else {
        throw TerminalError.notExecutable(path: executablePath)
      }
    }

    private static func spawn(
      _ spec: TerminalSpec, executablePath: String, workingDirectoryPath: String, console: HPCON
    ) throws -> (pid_t, HANDLE) {
      var attributeSize: SIZE_T = 0
      _ = InitializeProcThreadAttributeList(nil, 1, 0, &attributeSize)
      let attributeStorage = UnsafeMutableRawPointer.allocate(
        byteCount: Int(attributeSize), alignment: MemoryLayout<UInt64>.alignment)
      defer { attributeStorage.deallocate() }
      let attributeList: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(attributeStorage)
      guard InitializeProcThreadAttributeList(attributeList, 1, 0, &attributeSize) else {
        throw TerminalError.spawnFailed(code: lastError())
      }
      defer { DeleteProcThreadAttributeList(attributeList) }
      // The console itself is the attribute's value, not a pointer to it.
      guard
        UpdateProcThreadAttribute(
          attributeList, 0, procThreadAttributePseudoConsole, console,
          SIZE_T(MemoryLayout<HPCON>.size), nil, nil)
      else { throw TerminalError.spawnFailed(code: lastError()) }

      var startup = STARTUPINFOEXW()
      startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
      // Standard handles named, and none: the child takes the console's. Without the flag, a child
      // of an application whose own output is redirected — a test run, a service — would write
      // there instead of to its console.
      startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
      startup.lpAttributeList = attributeList

      // A batch file — the shim npm writes for `claude` or `codex` — runs through the system's
      // `cmd.exe`, with a command line `cmd.exe` reads back (#487).
      let application: String
      let line: String
      if BatchFileCommandLine.isBatchFile(executablePath) {
        application = BoundedProcess.systemCommandShell()
        do {
          line = try BatchFileCommandLine.make(script: executablePath, arguments: spec.arguments)
        } catch {
          throw TerminalError.spawnFailed(code: Int32(ERROR_INVALID_PARAMETER))
        }
      } else {
        application = executablePath
        line = BoundedProcess.commandLine(path: executablePath, arguments: spec.arguments)
      }
      var commandLine = Array(line.utf16) + [0]
      var environmentBlock = BoundedProcess.environmentBlock(spec.environment)
      // No `CREATE_NO_WINDOW`: it would keep the child from any console, the pseudo console too.
      // The host has no window of its own.
      let flags =
        DWORD(CREATE_SUSPENDED) | DWORD(CREATE_UNICODE_ENVIRONMENT)
        | DWORD(EXTENDED_STARTUPINFO_PRESENT)
      var information = PROCESS_INFORMATION()
      let created = application.withCString(encodedAs: UTF16.self) { application in
        workingDirectoryPath.withCString(encodedAs: UTF16.self) { directory in
          withUnsafeMutablePointer(to: &startup) { startup in
            startup.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startup in
              CreateProcessW(
                application, &commandLine, nil, nil, false, flags, &environmentBlock, directory,
                startup, &information)
            }
          }
        }
      }
      guard created else {
        throw launchError(code: GetLastError(), executablePath: application)
      }
      defer { _ = CloseHandle(information.hThread) }

      let processIdentifier = pid_t(bitPattern: information.dwProcessId)
      guard let job = ChildProcessGroupGuard.makeKillOnCloseJob() else {
        throw abandon(information.hProcess)
      }
      guard AssignProcessToJobObject(job, information.hProcess) else {
        let failure = abandon(information.hProcess)
        _ = CloseHandle(job)
        throw failure
      }
      ChildProcessGroupGuard.register(processIdentifier, job: job)
      guard ResumeThread(information.hThread) != DWORD.max else {
        let failure = TerminalError.spawnFailed(code: lastError())
        ChildProcessGroupGuard.unregister(processIdentifier)
        _ = WaitForSingleObject(information.hProcess, INFINITE)
        _ = CloseHandle(information.hProcess)
        throw failure
      }
      return (processIdentifier, information.hProcess)
    }

    /// What `CreateProcessW` refused, told as `posix_spawn`'s refusals are on the Mac.
    private static func launchError(code: DWORD, executablePath: String) -> TerminalError {
      switch Int32(bitPattern: code) {
      case Int32(ERROR_FILE_NOT_FOUND), Int32(ERROR_PATH_NOT_FOUND):
        return .executableNotFound(path: executablePath)
      case Int32(ERROR_ACCESS_DENIED):
        return .executableNotPermitted(path: executablePath)
      case Int32(ERROR_BAD_EXE_FORMAT), Int32(ERROR_EXE_MACHINE_TYPE_MISMATCH):
        return .notExecutable(path: executablePath)
      case Int32(ERROR_NOT_ENOUGH_MEMORY), Int32(ERROR_NO_SYSTEM_RESOURCES):
        return .resourceLimitReached(code: Int32(bitPattern: code))
      default:
        return .spawnFailed(code: Int32(bitPattern: code))
      }
    }

    /// A child created but never resumed: it is killed, and the reason it could not run kept.
    private static func abandon(_ process: HANDLE) -> TerminalError {
      let failure = TerminalError.spawnFailed(code: lastError())
      _ = TerminateProcess(process, 1)
      _ = CloseHandle(process)
      return failure
    }

    private static func lastError() -> Int32 {
      Int32(bitPattern: GetLastError())
    }
  }
#endif
