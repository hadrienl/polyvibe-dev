import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// Last resort against orphans: an application that exits without stopping what it started would
/// otherwise leave agents, probes or `git` running with no window to observe them.
///
/// Every child the application spawns leads a process group of its own and is registered here for
/// as long as it may be running; `atexit` kills whatever is still registered, the whole group at
/// once so that a grandchild goes with its parent.
///
/// Windows has no process group (#485). A child is put, before it runs, in a Job Object of its own
/// that kills every process in it once closed (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`); the guard
/// holds the only handle to it. A child and whatever it starts thus go with the application, even
/// one that crashes, and with their own registration: unregistering closes the job.
public enum ChildProcessGroupGuard {
  private static let lock = NSLock()
  #if os(Windows)
    nonisolated(unsafe) private static var jobs: [pid_t: HANDLE] = [:]
  #else
    nonisolated(unsafe) private static var processGroups: Set<pid_t> = []
  #endif
  nonisolated(unsafe) private static var isInstalled = false

  /// On Windows, puts a process that already runs in a job of its own: what it started before is
  /// not in it. A child of `VibeProcess` is put in its job before it runs. There, `unregister`
  /// closes the job, which kills whatever is still in it: unregister only once the process has
  /// been waited for, and while its handle is still open, so that its number is not another's.
  public static func register(_ processGroup: pid_t) {
    guard processGroup > 0 else { return }
    #if os(Windows)
      guard let job = makeKillOnCloseJob() else { return }
      guard
        let process = OpenProcess(
          DWORD(PROCESS_SET_QUOTA | PROCESS_TERMINATE), false, DWORD(bitPattern: processGroup))
      else {
        _ = CloseHandle(job)
        return
      }
      defer { _ = CloseHandle(process) }
      guard AssignProcessToJobObject(job, process) else {
        _ = CloseHandle(job)
        return
      }
      register(processGroup, job: job)
    #else
      lock.lock()
      processGroups.insert(processGroup)
      lock.unlock()
      installOnce()
    #endif
  }

  public static func unregister(_ processGroup: pid_t) {
    #if os(Windows)
      let job = lock.withLock { jobs.removeValue(forKey: processGroup) }
      // Kills whatever the child left in it.
      if let job { _ = CloseHandle(job) }
    #else
      lock.lock()
      processGroups.remove(processGroup)
      lock.unlock()
    #endif
  }

  /// Whether `processGroup` is currently registered. For tests.
  public static func isRegistered(_ processGroup: pid_t) -> Bool {
    #if os(Windows)
      lock.withLock { jobs[processGroup] != nil }
    #else
      lock.withLock { processGroups.contains(processGroup) }
    #endif
  }

  public static func killRegisteredGroups() {
    #if os(Windows)
      let all = lock.withLock {
        let all = jobs
        jobs.removeAll()
        return all
      }
      for job in all.values {
        _ = TerminateJobObject(job, 1)
        _ = CloseHandle(job)
      }
    #else
      lock.lock()
      let groups = processGroups
      processGroups.removeAll()
      lock.unlock()

      for group in groups {
        kill(-group, SIGKILL)
      }
    #endif
  }

  private static func installOnce() {
    let shouldInstall = lock.withLock {
      defer { isInstalled = true }
      return !isInstalled
    }
    guard shouldInstall else { return }
    atexit {
      ChildProcessGroupGuard.killRegisteredGroups()
    }
  }

  #if os(Windows)
    /// Registers a child with the job it was put in before it ran. The guard owns the job from now
    /// on.
    package static func register(_ processIdentifier: pid_t, job: HANDLE) {
      let previous = lock.withLock { jobs.updateValue(job, forKey: processIdentifier) }
      if let previous { _ = CloseHandle(previous) }
      installOnce()
    }

    /// Stops every process in the child's job at once. Windows has no `SIGTERM` for a process
    /// without a window, so there is no grace period.
    package static func terminate(_ processIdentifier: pid_t) {
      // Under the lock: an `unregister` must not close the handle while it is used.
      lock.withLock {
        if let job = jobs[processIdentifier] {
          _ = TerminateJobObject(job, 1)
        }
      }
    }

    /// A job that kills every process in it once its last handle is closed.
    package static func makeKillOnCloseJob() -> HANDLE? {
      guard let job = CreateJobObjectW(nil, nil) else { return nil }
      var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
      limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
      let set = SetInformationJobObject(
        job, JobObjectExtendedLimitInformation, &limits,
        DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
      guard set else {
        // Kept for the caller: closing the job would overwrite it.
        let failure = GetLastError()
        _ = CloseHandle(job)
        SetLastError(failure)
        return nil
      }
      return job
    }
  #endif
}
