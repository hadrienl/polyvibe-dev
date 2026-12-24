import Foundation

#if os(Linux)
  import Glibc

  /// The Mac's probe on Linux (#484): the same signals, and `/proc` where the Mac asks `sysctl`.
  public struct SystemProcessLivenessProbe: ProcessLivenessProbe {
    public init() {
      // The system is the state: this probe holds nothing of its own.
    }

    public func isAlive(processIdentifier: Int32) -> Bool {
      guard processIdentifier > 0 else { return false }
      // `EPERM` is an answer too: a process we are not allowed to signal is still a process.
      if kill(processIdentifier, 0) == 0 { return true }
      return errno == EPERM
    }

    /// The boot time plus the clock ticks `/proc/<pid>/stat` counts from it. Both readings come
    /// from here, the recorded one and the one it is compared with, so they agree to the tick.
    public func startTime(of processIdentifier: Int32) -> Date? {
      guard processIdentifier > 0, let status = ProcStat(processIdentifier),
        let boot = bootTime()
      else { return nil }
      return boot.addingTimeInterval(Double(status.startTicks) / ProcStat.ticksPerSecond)
    }

    /// The file a process runs, as the kernel loaded it: `/proc/<pid>/exe`, which still names
    /// a build an updater has deleted since (#409), with ` (deleted)` after it.
    public func imagePath(of processIdentifier: Int32) -> String? {
      guard processIdentifier > 0,
        let path = try? FileManager.default.destinationOfSymbolicLink(
          atPath: "/proc/\(processIdentifier)/exe")
      else { return nil }
      let deleted = " (deleted)"
      return path.hasSuffix(deleted) ? String(path.dropLast(deleted.count)) : path
    }

    @discardableResult
    public func terminate(processGroup: Int32) -> Bool {
      guard processGroup > 0 else { return false }
      return kill(-processGroup, SIGKILL) == 0
    }

    public func jobGroups(inSessionOf leader: Int32, startedSince date: Date) -> Set<Int32> {
      guard leader > 0, let boot = bootTime(),
        let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc")
      else { return [] }
      // A second's tolerance, as for a group's identity: the two clocks are not the same one.
      let earliest = date.timeIntervalSince1970 - 1
      var groups = Set<Int32>()
      var foreign = Set<Int32>()
      for entry in entries {
        guard let pid = Int32(entry), pid > 0, let status = ProcStat(pid),
          status.processGroup > 0, status.processGroup != leader, status.session == leader
        else { continue }
        let startedAt =
          boot.timeIntervalSince1970 + Double(status.startTicks) / ProcStat.ticksPerSecond
        if startedAt >= earliest {
          groups.insert(status.processGroup)
        } else {
          foreign.insert(status.processGroup)
        }
      }
      // A group with one member older than the shell is not one of its jobs.
      return groups.subtracting(foreign)
    }

    /// `btime` in `/proc/stat`: when the machine started, in seconds.
    public func bootTime() -> Date? {
      // Past 4096 bytes on a machine of many cores.
      guard let stat = ProcFile.text(of: "/proc/stat") else { return nil }
      for line in stat.split(separator: "\n")
      where line.hasPrefix("btime ") {
        guard let seconds = Double(line.dropFirst("btime ".count)), seconds > 0 else {
          return nil
        }
        return Date(timeIntervalSince1970: seconds)
      }
      return nil
    }
  }

  /// The fields of `/proc/<pid>/stat` the probe reads.
  struct ProcStat {
    let processGroup: Int32
    let session: Int32
    /// When the process started, in clock ticks since the machine did.
    let startTicks: UInt64

    static let ticksPerSecond = Double(max(sysconf(Int32(_SC_CLK_TCK)), 1))

    init?(_ processIdentifier: Int32) {
      guard let data = FileManager.default.contents(atPath: "/proc/\(processIdentifier)/stat")
      else { return nil }
      self.init(String(decoding: data, as: UTF8.self))
    }

    /// `pid (comm) state ppid pgrp session … starttime …`: the command's name may hold spaces
    /// and parentheses, so the fields are counted from the last `)`.
    init?(_ line: String) {
      guard let close = line.lastIndex(of: ")") else { return nil }
      let fields = line[line.index(after: close)...].split(separator: " ")
      // Field 3, the state, comes first; field 22, the start time, is 19 further.
      guard fields.count > 19, let group = Int32(fields[2]), let session = Int32(fields[3]),
        let start = UInt64(fields[19])
      else { return nil }
      processGroup = group
      self.session = session
      startTicks = start
    }
  }
#elseif os(Windows)
  import WinSDK

  /// The Mac's probe on Windows (#484). Windows has neither signals nor process groups: a group is
  /// the process that leads it, which is opened to be asked about or stopped.
  public struct SystemProcessLivenessProbe: ProcessLivenessProbe {
    public init() {
      // The system is the state: this probe holds nothing of its own.
    }

    public func isAlive(processIdentifier: Int32) -> Bool {
      guard processIdentifier > 0 else { return false }
      guard let process = Self.open(processIdentifier) else {
        // Access denied is an answer too: a process we may not open is still a process.
        return GetLastError() == DWORD(ERROR_ACCESS_DENIED)
      }
      defer { CloseHandle(process) }
      var code: DWORD = 0
      return GetExitCodeProcess(process, &code) && code == Self.stillActive
    }

    /// When Windows says the process was created.
    public func startTime(of processIdentifier: Int32) -> Date? {
      guard processIdentifier > 0, let process = Self.open(processIdentifier) else { return nil }
      defer { CloseHandle(process) }
      return Self.creationTime(of: process)
    }

    /// The process's identity read through one handle: whether it still runs and when it was
    /// created are answers about the same process, even as it ends — its job closed with the
    /// host that ran it, say — where two openings could find it running and then gone, and call it
    /// unknown.
    public func identify(processGroup: Int32, startedAt: Date?) -> ProcessIdentity {
      guard processGroup > 0 else { return .gone }
      guard let process = Self.open(processGroup) else {
        // Refused: a process runs there, someone else's, which cannot be told ours. Any other
        // failure: none does.
        return GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? .unknown : .gone
      }
      defer { CloseHandle(process) }
      var code: DWORD = 0
      guard GetExitCodeProcess(process, &code), code == Self.stillActive else { return .gone }
      guard let startedAt, let actual = Self.creationTime(of: process) else { return .unknown }
      return abs(actual.timeIntervalSince(startedAt)) < 1 ? .matches : .differs
    }

    private static func creationTime(of process: HANDLE) -> Date? {
      var creation = FILETIME()
      var exit = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard GetProcessTimes(process, &creation, &exit, &kernel, &user) else {
        return nil
      }
      // Hundreds of nanoseconds since 1601.
      let ticks = UInt64(creation.dwHighDateTime) << 32 | UInt64(creation.dwLowDateTime)
      guard ticks > Self.unixEpochTicks else { return nil }
      return Date(timeIntervalSince1970: Double(ticks - Self.unixEpochTicks) / 10_000_000)
    }

    /// The file a process runs, as Windows loaded it.
    public func imagePath(of processIdentifier: Int32) -> String? {
      guard processIdentifier > 0, let process = Self.open(processIdentifier) else { return nil }
      defer { CloseHandle(process) }
      var buffer = [WCHAR](repeating: 0, count: 32_768)
      var length = DWORD(buffer.count)
      guard QueryFullProcessImageNameW(process, 0, &buffer, &length), length > 0 else {
        return nil
      }
      return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
    }

    /// Stops the process that leads the group. Its children are not reached this way: the job
    /// object a process is started in stops them (#485). A process that ends meanwhile — its job
    /// closed with the host that ran it — is stopped too: gone before it could be opened, the
    /// way `isAlive` and `identify` read an absent process, or refusing to be terminated while it
    /// ends, which it is given a moment to finish.
    @discardableResult
    public func terminate(processGroup: Int32) -> Bool {
      guard processGroup > 0 else { return false }
      guard
        let process = OpenProcess(
          DWORD(PROCESS_TERMINATE) | DWORD(SYNCHRONIZE), false, DWORD(processGroup))
      else {
        // Refused is someone else's process, still running; anything else, none is left.
        return GetLastError() != DWORD(ERROR_ACCESS_DENIED)
      }
      defer { CloseHandle(process) }
      if TerminateProcess(process, 1) { return true }
      return WaitForSingleObject(process, Self.endingWait) == Self.signalled
    }

    /// How long a process already ending is waited for, in milliseconds.
    private static let endingWait: DWORD = 1_000
    /// `WAIT_OBJECT_0`, which Swift does not import.
    private static let signalled: DWORD = 0

    /// Now, less the milliseconds Windows has been running.
    public func bootTime() -> Date? {
      Date(timeIntervalSinceNow: -Double(GetTickCount64()) / 1_000)
    }

    /// `STILL_ACTIVE`, which Swift does not import: `STATUS_PENDING`.
    private static let stillActive: DWORD = 0x103
    /// 1970 in hundreds of nanoseconds since 1601.
    private static let unixEpochTicks: UInt64 = 116_444_736_000_000_000

    private static func open(_ processIdentifier: Int32) -> HANDLE? {
      OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(processIdentifier))
    }
  }
#endif
