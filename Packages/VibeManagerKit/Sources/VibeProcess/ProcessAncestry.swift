#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// Who started a process, and when it started, read from the kernel (#69).
///
/// The start time is what tells a process apart from a later one given the same number: a check
/// that walks up from a process compares it at each step. Linux reads both in `/proc/<pid>/stat`,
/// Windows in a Toolhelp snapshot and `GetProcessTimes` (#485).
public enum ProcessAncestry {
  public struct Entry: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let parentProcessIdentifier: pid_t
    public let startSeconds: UInt64
    public let startMicroseconds: UInt64
  }

  /// One process, or `nil` when it is gone or belongs to someone else.
  public static func entry(of processIdentifier: pid_t) -> Entry? {
    guard processIdentifier > 0 else { return nil }
    #if canImport(Darwin)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      guard proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size else {
        return nil
      }
      return Entry(
        processIdentifier: processIdentifier,
        parentProcessIdentifier: pid_t(info.pbi_ppid),
        startSeconds: info.pbi_start_tvsec,
        startMicroseconds: info.pbi_start_tvusec)
    #elseif os(Linux)
      // Field 4 is the parent, field 22 the start, in clock ticks since the system started.
      guard let fields = ProcFileSystem.statFields(of: processIdentifier), fields.count > 19,
        let parent = pid_t(fields[1]), let ticks = UInt64(fields[19]),
        let bootTime = ProcFileSystem.bootTime
      else { return nil }
      let perSecond = ProcFileSystem.clockTicksPerSecond
      return Entry(
        processIdentifier: processIdentifier,
        parentProcessIdentifier: parent,
        startSeconds: bootTime + ticks / perSecond,
        startMicroseconds: ticks % perSecond * 1_000_000 / perSecond)
    #elseif os(Windows)
      guard let parent = WindowsProcesses.parent(of: processIdentifier),
        let process = OpenProcess(
          DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: processIdentifier))
      else { return nil }
      defer { _ = CloseHandle(process) }
      guard let times = WindowsProcesses.times(of: process) else { return nil }
      // FILETIME counts 100 ns since 1601.
      let sinceEpoch = times.creation &- 116_444_736_000_000_000
      return Entry(
        processIdentifier: processIdentifier,
        parentProcessIdentifier: parent,
        startSeconds: sinceEpoch / 10_000_000,
        startMicroseconds: sinceEpoch % 10_000_000 / 10)
    #endif
  }

  /// The process and its ancestors, nearest first, up to `launchd` or the first that cannot be
  /// read. Bounded: a chain longer than this is not one a terminal makes.
  public static func lineage(of processIdentifier: pid_t, limit: Int = 64) -> [Entry] {
    var result: [Entry] = []
    var next = processIdentifier
    while result.count < limit, let entry = entry(of: next) {
      result.append(entry)
      guard entry.parentProcessIdentifier > 1, entry.parentProcessIdentifier != next else { break }
      next = entry.parentProcessIdentifier
    }
    return result
  }
}
