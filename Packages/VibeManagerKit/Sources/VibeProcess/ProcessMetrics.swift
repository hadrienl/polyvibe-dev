import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// What the kernel says a process costs, read the way Activity Monitor and `footprint` read it.
///
/// Linux reads `/proc`, Windows the process's counters (#485): each figure is the closest one the
/// system has, not the same.
public enum ProcessMetrics {
  /// The physical footprint of this process, in bytes: `TASK_VM_INFO.phys_footprint`, the figure
  /// Activity Monitor calls Memory and the one the system's memory pressure acts on. Linux: its
  /// private memory, `Private_Clean` and `Private_Dirty` of `/proc/self/smaps_rollup`. Windows:
  /// its private bytes, `PrivateUsage`.
  public static func physicalFootprint() -> Int? {
    #if canImport(Darwin)
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
      let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      guard result == KERN_SUCCESS else { return nil }
      return Int(info.phys_footprint)
    #elseif os(Linux)
      guard let rollup = ProcFileSystem.contents(of: "/proc/self/smaps_rollup") else { return nil }
      var kilobytes: Int?
      for line in rollup.split(separator: "\n")
      where line.hasPrefix("Private_Clean:") || line.hasPrefix("Private_Dirty:") {
        guard let value = line.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else {
          return nil
        }
        kilobytes = (kilobytes ?? 0) + value
      }
      return kilobytes.map { $0 * 1024 }
    #elseif os(Windows)
      var counters = PROCESS_MEMORY_COUNTERS_EX()
      let size = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
      counters.cb = size
      let read = withUnsafeMutablePointer(to: &counters) { pointer in
        pointer.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
          K32GetProcessMemoryInfo(GetCurrentProcess(), $0, size)
        }
      }
      guard read.boolValue else { return nil }
      return Int(counters.PrivateUsage)
    #endif
  }

  /// CPU time this process has used, user and system together.
  public static func cpuTime() -> Duration {
    #if os(Windows)
      guard let times = WindowsProcesses.times(of: GetCurrentProcess()) else { return .zero }
      return .nanoseconds(Int64(times.kernel + times.user) * 100)
    #else
      var usage = rusage()
      #if canImport(Darwin)
        getrusage(RUSAGE_SELF, &usage)
      #else
        getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &usage)
      #endif
      let microseconds =
        Int64(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
        + Int64(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
      return .microseconds(microseconds)
    #endif
  }

  /// CPU time another process of the same user has used, `nil` when it cannot be read.
  public static func cpuTime(of processIdentifier: pid_t) -> Duration? {
    #if canImport(Darwin)
      var info = proc_taskinfo()
      let size = proc_pidinfo(
        processIdentifier, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
      guard size == Int32(MemoryLayout<proc_taskinfo>.size) else { return nil }
      var timebase = mach_timebase_info_data_t()
      mach_timebase_info(&timebase)
      let ticks = info.pti_total_user + info.pti_total_system
      let nanoseconds = ticks * UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
      return .nanoseconds(Int64(nanoseconds))
    #elseif os(Linux)
      // Fields 14 and 15: user and system time, in clock ticks.
      guard let fields = ProcFileSystem.statFields(of: processIdentifier), fields.count > 12,
        let user = UInt64(fields[11]), let system = UInt64(fields[12])
      else { return nil }
      let perSecond = ProcFileSystem.clockTicksPerSecond
      return .nanoseconds(Int64((user + system) * 1_000_000_000 / perSecond))
    #elseif os(Windows)
      guard
        let process = OpenProcess(
          DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: processIdentifier))
      else { return nil }
      defer { _ = CloseHandle(process) }
      guard let times = WindowsProcesses.times(of: process) else { return nil }
      return .nanoseconds(Int64(times.kernel + times.user) * 100)
    #endif
  }
}
