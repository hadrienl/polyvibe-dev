#if os(Windows)
  import Foundation
  import VibeApplication
  import WinSDK

  /// Reads a side terminal's shell from Windows (#504), as `DarwinShellProcessInspector` reads it
  /// from the Mac's kernel: the folder it is in, and the command it runs.
  ///
  /// Windows has no process group and no foreground group of a terminal. The shell waits for the
  /// program it runs, which is its child: the command is its newest child alive, found in a
  /// Toolhelp snapshot. Two differences with the Mac follow, both in ADR 0047: a job left in the
  /// background (`start /b`, `Start-Job`) or a window opened from the shell (`notepad`) reads as
  /// a command running, and what PowerShell runs in its own process (`Start-Sleep`, a script's
  /// cmdlets) does not.
  ///
  /// The folder and the command line are no property of a process that Windows answers: they live
  /// in the process's own memory, in its `RTL_USER_PROCESS_PARAMETERS`, which this reads.
  public struct WindowsShellProcessInspector: ShellProcessInspector {
    public init() {}

    /// On a queue of its own, as on the Mac: nothing here should hold a thread of the pool.
    public func inspect(processIdentifier: Int32) async -> ShellProcessSnapshot? {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: Self.inspectBlocking(processIdentifier))
        }
      }
    }

    static func inspectBlocking(_ processIdentifier: Int32) -> ShellProcessSnapshot? {
      guard processIdentifier > 0, let shell = WindowsProcessMemory.open(processIdentifier) else {
        return nil
      }
      defer { _ = CloseHandle(shell) }
      var exitCode: DWORD = 0
      // `STILL_ACTIVE`, 259, which Swift does not import: a macro of a macro with a cast.
      guard GetExitCodeProcess(shell, &exitCode), exitCode == 259,
        let startedAt = WindowsProcessMemory.creationTime(of: shell)
      else { return nil }
      let command = newestChild(
        of: processIdentifier, startedSince: startedAt,
        settledBefore: WindowsProcessMemory.now() &- settlingTime
      ).flatMap {
        commandTitle(of: $0.processIdentifier) ?? CommandTitle.make([$0.name])
      }
      return ShellProcessSnapshot(
        currentDirectory: WindowsProcessMemory.currentDirectory(of: shell),
        foregroundCommand: command)
    }

    /// A child younger than this, in 100 ns units, is not yet taken for a command: the programs a
    /// prompt runs to draw itself (`starship`, `oh-my-posh`, posh-git's `git`) live a fraction of
    /// it, and would make a tab say "busy" between two commands. A command reads as running a
    /// second late, two inspections at most.
    static let settlingTime: UInt64 = 10_000_000

    /// The consoles' own hosts are no command of the shell's.
    static let consoleHosts: Set<String> = ["conhost.exe", "openconsole.exe"]

    /// The shell's newest child alive, from a Toolhelp snapshot. A process whose parent's number is
    /// the shell's but that started before it had a parent since gone, whose number the shell
    /// took: it is left out, and so is a child that started after `settledBefore`.
    static func newestChild(
      of processIdentifier: Int32, startedSince shellStart: UInt64, settledBefore: UInt64
    ) -> (
      processIdentifier: Int32, name: String
    )? {
      let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
      guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return nil }
      defer { _ = CloseHandle(snapshot) }
      var entry = PROCESSENTRY32W()
      entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
      guard Process32FirstW(snapshot, &entry) else { return nil }
      var newest: (processIdentifier: Int32, name: String, start: UInt64)?
      repeat {
        guard entry.th32ParentProcessID == DWORD(bitPattern: processIdentifier) else { continue }
        let child = Int32(bitPattern: entry.th32ProcessID)
        let name = withUnsafeBytes(of: entry.szExeFile) { bytes in
          String(decoding: bytes.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
        guard child > 0, !consoleHosts.contains(name.lowercased()),
          let start = startTime(of: child), start >= shellStart, start <= settledBefore
        else { continue }
        if newest.map({ start >= $0.start }) ?? true { newest = (child, name, start) }
      } while Process32NextW(snapshot, &entry)
      return newest.map { ($0.processIdentifier, $0.name) }
    }

    static func startTime(of processIdentifier: Int32) -> UInt64? {
      guard
        let process = OpenProcess(
          DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: processIdentifier))
      else { return nil }
      defer { _ = CloseHandle(process) }
      return WindowsProcessMemory.creationTime(of: process)
    }

    /// The command as it was typed, near enough: `ping -n 30 127.0.0.1`.
    static func commandTitle(of processIdentifier: Int32) -> String? {
      guard let process = WindowsProcessMemory.open(processIdentifier) else { return nil }
      defer { _ = CloseHandle(process) }
      guard let line = WindowsProcessMemory.commandLine(of: process) else { return nil }
      return CommandTitle.make(arguments(of: line))
    }

    /// A command line split as Windows splits it for a program's `argv`.
    static func arguments(of commandLine: String) -> [String] {
      var count: Int32 = 0
      let split = commandLine.withCString(encodedAs: UTF16.self) {
        CommandLineToArgvW($0, &count)
      }
      guard let split else { return [] }
      defer { LocalFree(split) }
      return (0..<Int(count)).compactMap { index in
        split[index].map { String(decodingCString: $0, as: UTF16.self) }
      }
    }
  }

  /// Another process's folder and command line, read from its memory (#504): its process
  /// environment block (PEB) points to its `RTL_USER_PROCESS_PARAMETERS`, which hold both as
  /// `UNICODE_STRING`s. Neither structure is documented beyond their first fields; the offsets are
  /// those every 64-bit Windows since XP has kept, and those of a 32-bit process under WOW64,
  /// whose own folder is in its 32-bit block alone.
  enum WindowsProcessMemory {
    /// What is needed to read a process's memory. Windows allows it for a process of the same
    /// user, unless that process is elevated or protected and this one is not: then nothing is
    /// read.
    static func open(_ processIdentifier: Int32) -> HANDLE? {
      OpenProcess(
        DWORD(PROCESS_QUERY_INFORMATION) | DWORD(PROCESS_VM_READ), false,
        DWORD(bitPattern: processIdentifier))
    }

    /// Now, in 100 ns units since 1601, as a process's start is given.
    static func now() -> UInt64 {
      var time = FILETIME()
      GetSystemTimeAsFileTime(&time)
      return UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }

    /// When the process started, in 100 ns units since 1601.
    static func creationTime(of process: HANDLE) -> UInt64? {
      var creation = FILETIME()
      var exit = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard GetProcessTimes(process, &creation, &exit, &kernel, &user) else { return nil }
      return UInt64(creation.dwHighDateTime) << 32 | UInt64(creation.dwLowDateTime)
    }

    /// Read twice, without the lock the process takes to change it: a `cd` between the reads of
    /// its length and of its characters would give half of each folder. Two reads that differ say
    /// nothing; the next inspection reads it again.
    static func currentDirectory(of process: HANDLE) -> String? {
      guard let layout = parameters(of: process) else { return nil }
      let read = {
        string(in: process, at: layout.address + layout.currentDirectory, is32Bit: layout.is32Bit)
      }
      guard let path = read(), !path.isEmpty, read() == path else { return nil }
      return trimmingSeparator(path)
    }

    static func commandLine(of process: HANDLE) -> String? {
      guard let layout = parameters(of: process) else { return nil }
      return string(in: process, at: layout.address + layout.commandLine, is32Bit: layout.is32Bit)
    }

    /// The folder ends with a separator, `C:\Users\me\`; a path here has none but a drive's root.
    static func trimmingSeparator(_ path: String) -> String {
      guard path.count > 3, path.hasSuffix(#"\"#) else { return path }
      return String(path.dropLast())
    }

    // MARK: - The process's parameters

    private struct ParametersLayout {
      let address: UInt64
      let is32Bit: Bool
      var currentDirectory: UInt64 { is32Bit ? 0x24 : 0x38 }
      var commandLine: UInt64 { is32Bit ? 0x40 : 0x70 }
    }

    /// `ProcessBasicInformation` and `ProcessWow64Information` of `NtQueryInformationProcess`.
    private static let basicInformation: Int32 = 0
    private static let wow64Information: Int32 = 26

    private static func parameters(of process: HANDLE) -> ParametersLayout? {
      // A 32-bit process's own block: its parameters' pointer at 0x10.
      var wow64Block: UInt64 = 0
      if query(process, wow64Information, into: &wow64Block), wow64Block != 0 {
        guard let address = read(UInt32.self, in: process, at: wow64Block + 0x10), address != 0
        else { return nil }
        return ParametersLayout(address: UInt64(address), is32Bit: true)
      }
      // `PROCESS_BASIC_INFORMATION`: the block's address after the exit status, padded to 8.
      var basic = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))
      guard query(process, basicInformation, into: &basic), basic.1 != 0,
        let address = read(UInt64.self, in: process, at: basic.1 + 0x20), address != 0
      else { return nil }
      return ParametersLayout(address: address, is32Bit: false)
    }

    private typealias QueryFunction =
      @convention(c) (
        HANDLE?, Int32, UnsafeMutableRawPointer?, ULONG, UnsafeMutablePointer<ULONG>?
      ) -> LONG

    /// `NtQueryInformationProcess`, which `ntdll.dll` exports and no import library of the SDK the
    /// toolchain links declares for Swift: found by name.
    nonisolated(unsafe) private static let queryInformation: QueryFunction? = {
      let module = "ntdll.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) }
      guard let module, let function = GetProcAddress(module, "NtQueryInformationProcess") else {
        return nil
      }
      return unsafeBitCast(function, to: QueryFunction.self)
    }()

    private static func query<T>(_ process: HANDLE, _ kind: Int32, into value: inout T) -> Bool {
      guard let queryInformation else { return false }
      let size = ULONG(MemoryLayout<T>.size)
      return withUnsafeMutableBytes(of: &value) { bytes in
        queryInformation(process, kind, bytes.baseAddress, size, nil) >= 0
      }
    }

    private static func bytes(in process: HANDLE, at address: UInt64, count: Int) -> [UInt8]? {
      guard address != 0, count > 0 else { return nil }
      var buffer = [UInt8](repeating: 0, count: count)
      var copied: SIZE_T = 0
      let read = buffer.withUnsafeMutableBytes { target in
        ReadProcessMemory(
          process, UnsafeRawPointer(bitPattern: UInt(address)), target.baseAddress,
          SIZE_T(count), &copied)
      }
      return read && copied == SIZE_T(count) ? buffer : nil
    }

    private static func read<T: FixedWidthInteger>(
      _ type: T.Type, in process: HANDLE, at address: UInt64
    ) -> T? {
      bytes(in: process, at: address, count: MemoryLayout<T>.size).map { buffer in
        buffer.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
      }
    }

    /// A `UNICODE_STRING`: its length in bytes, then, aligned to a pointer, its characters'
    /// address. A path is at most 32 767 characters.
    private static func string(in process: HANDLE, at address: UInt64, is32Bit: Bool) -> String? {
      guard let length = read(UInt16.self, in: process, at: address), length > 0, length % 2 == 0
      else { return nil }
      let characters: UInt64? =
        is32Bit
        ? read(UInt32.self, in: process, at: address + 4).map(UInt64.init)
        : read(UInt64.self, in: process, at: address + 8)
      guard let characters, characters != 0,
        let buffer = bytes(in: process, at: characters, count: Int(length))
      else { return nil }
      let units = buffer.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
      return String(decoding: units, as: UTF16.self)
    }
  }
#endif
