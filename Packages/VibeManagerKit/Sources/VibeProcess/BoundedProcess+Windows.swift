#if os(Windows)
  import Foundation
  import WinSDK

  /// `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`, a macro Swift does not import.
  private let procThreadAttributeHandleList = DWORD_PTR(0x0002_0002)

  extension BoundedProcess {
    /// The launch every child of `VibeProcess` shares on Windows (#485), as `posix_spawn` launches
    /// it on the Mac and Linux. A `nil` input or error is `NUL`.
    ///
    /// The child is created suspended, put in a Job Object of its own that kills every process in
    /// it once closed, registered with `ChildProcessGroupGuard`, and only then resumed: nothing it
    /// starts can escape the job. It inherits its three handles and no other
    /// (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`), gets no window (`CREATE_NO_WINDOW`), and exactly the
    /// environment given. `path` is the executable's full path: nothing is looked up in `PATH`.
    static func spawn(
      path: String,
      arguments: [String],
      environment: [String: String],
      workingDirectoryPath: String?,
      input: HANDLE?,
      output: HANDLE,
      error: HANDLE?
    ) throws -> SpawnedChild {
      var opened: [HANDLE] = []
      defer {
        for handle in opened { _ = CloseHandle(handle) }
      }
      func nullDevice(writing: Bool) throws -> HANDLE {
        let handle = "NUL".withCString(encodedAs: UTF16.self) { name in
          CreateFileW(
            name, writing ? DWORD(GENERIC_WRITE) : DWORD(GENERIC_READ),
            DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING),
            DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw lastError() }
        opened.append(handle)
        return handle
      }
      let standardInput = try input ?? nullDevice(writing: false)
      let standardError = try error ?? nullDevice(writing: true)
      let inherited = [standardInput, output, standardError]

      // Inheritable for this launch only, and only by this child: the handle list names them.
      for handle in inherited {
        _ = SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), DWORD(HANDLE_FLAG_INHERIT))
      }
      defer {
        for handle in inherited { _ = SetHandleInformation(handle, DWORD(HANDLE_FLAG_INHERIT), 0) }
      }

      var attributeSize: SIZE_T = 0
      _ = InitializeProcThreadAttributeList(nil, 1, 0, &attributeSize)
      let attributeStorage = UnsafeMutableRawPointer.allocate(
        byteCount: Int(attributeSize), alignment: MemoryLayout<UInt64>.alignment)
      defer { attributeStorage.deallocate() }
      let attributeList: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(attributeStorage)
      guard InitializeProcThreadAttributeList(attributeList, 1, 0, &attributeSize) else {
        throw lastError()
      }
      defer { DeleteProcThreadAttributeList(attributeList) }
      // Read when the process is created, not when the attribute is set: it outlives this call.
      let handleList = UnsafeMutablePointer<HANDLE?>.allocate(capacity: inherited.count)
      handleList.initialize(from: inherited.map { Optional($0) }, count: inherited.count)
      defer { handleList.deallocate() }
      guard
        UpdateProcThreadAttribute(
          attributeList, 0, procThreadAttributeHandleList, handleList,
          SIZE_T(MemoryLayout<HANDLE?>.stride * inherited.count), nil, nil
        )
      else { throw lastError() }

      var startup = STARTUPINFOEXW()
      startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
      startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
      startup.StartupInfo.hStdInput = standardInput
      startup.StartupInfo.hStdOutput = output
      startup.StartupInfo.hStdError = standardError
      startup.lpAttributeList = attributeList

      // A batch file runs through the system's `cmd.exe`, with a command line `cmd.exe` reads
      // back (#487): never through `CreateProcessW`'s own, which quotes for the C runtime.
      let application: String
      let line: String
      if BatchFileCommandLine.isBatchFile(path) {
        application = systemCommandShell()
        do {
          line = try BatchFileCommandLine.make(script: path, arguments: arguments)
        } catch BatchFileCommandLine.Failure.tooLong {
          // What `CreateProcessW` says of a command line longer than it takes.
          throw BoundedProcessError.launchFailed(code: Int32(ERROR_FILENAME_EXCED_RANGE))
        } catch {
          throw BoundedProcessError.launchFailed(code: Int32(ERROR_INVALID_PARAMETER))
        }
      } else {
        application = path
        line = Self.commandLine(path: path, arguments: arguments)
      }
      var commandLine = Array(line.utf16) + [0]
      var environmentBlock = Self.environmentBlock(environment)
      let flags =
        DWORD(CREATE_SUSPENDED) | DWORD(CREATE_UNICODE_ENVIRONMENT) | DWORD(CREATE_NO_WINDOW)
        | DWORD(EXTENDED_STARTUPINFO_PRESENT)
      var information = PROCESS_INFORMATION()
      let created = application.withCString(encodedAs: UTF16.self) { application in
        withWideString(workingDirectoryPath) { directory in
          withUnsafeMutablePointer(to: &startup) { startup in
            startup.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startup in
              CreateProcessW(
                application, &commandLine, nil, nil, true, flags, &environmentBlock, directory,
                startup, &information)
            }
          }
        }
      }
      guard created else { throw lastError() }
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
        let failure = lastError()
        ChildProcessGroupGuard.unregister(processIdentifier)
        _ = WaitForSingleObject(information.hProcess, INFINITE)
        _ = CloseHandle(information.hProcess)
        throw failure
      }
      return SpawnedChild(processIdentifier: processIdentifier, process: information.hProcess)
    }

    /// The command line Windows hands to the child, each argument quoted the way the C runtime's
    /// `CommandLineToArgvW` reads it back.
    package static func commandLine(path: String, arguments: [String]) -> String {
      ([path] + arguments).map(quoted).joined(separator: " ")
    }

    static func quoted(_ argument: String) -> String {
      // By Unicode scalar, not by character: a quote followed by a combining mark is one
      // `Character`, and would otherwise slip through unescaped.
      let special: Set<Unicode.Scalar> = [" ", "\t", "\n", "\u{0B}", "\""]
      let scalars = argument.unicodeScalars
      if !scalars.isEmpty, !scalars.contains(where: special.contains) {
        return argument
      }
      var result = "\""
      var backslashes = 0
      for scalar in scalars {
        if scalar == "\\" {
          backslashes += 1
          continue
        }
        if scalar == "\"" {
          // Each backslash before a quote is doubled, and the quote escaped.
          result += String(repeating: "\\", count: backslashes * 2 + 1)
        } else {
          result += String(repeating: "\\", count: backslashes)
        }
        result.unicodeScalars.append(scalar)
        backslashes = 0
      }
      // Backslashes before the closing quote are doubled, so that it stays a quote.
      result += String(repeating: "\\", count: backslashes * 2)
      return result + "\""
    }

    /// `KEY=value` strings, each ended by a nul, the block ended by another, sorted by name without
    /// regard to case as Windows requires.
    package static func environmentBlock(_ environment: [String: String]) -> [UInt16] {
      let entries = environment.sorted { $0.key.uppercased() < $1.key.uppercased() }
      var block: [UInt16] = []
      for (key, value) in entries {
        block += Array("\(key)=\(value)".utf16) + [0]
      }
      if block.isEmpty { block.append(0) }
      return block + [0]
    }

    /// `cmd.exe` in the system's folder, never one a `PATH` or the working directory would find.
    package static func systemCommandShell() -> String {
      var buffer = [UInt16](repeating: 0, count: Int(MAX_PATH) + 1)
      let length = GetSystemDirectoryW(&buffer, UINT(buffer.count))
      guard length > 0, Int(length) < buffer.count else { return #"C:\Windows\System32\cmd.exe"# }
      return String(decoding: buffer[..<Int(length)], as: UTF16.self) + #"\cmd.exe"#
    }

    private static func lastError() -> BoundedProcessError {
      .launchFailed(code: Int32(bitPattern: GetLastError()))
    }

    /// A child created but never resumed: it is killed, and the reason it could not run kept.
    private static func abandon(_ process: HANDLE) -> BoundedProcessError {
      let failure = lastError()
      _ = TerminateProcess(process, 1)
      _ = CloseHandle(process)
      return failure
    }
  }

  private func withWideString<Result>(
    _ string: String?, _ body: (UnsafePointer<UInt16>?) -> Result
  ) -> Result {
    guard let string else { return body(nil) }
    return string.withCString(encodedAs: UTF16.self) { body($0) }
  }
#endif
