import Foundation

#if os(Windows)
  import WinSDK
#elseif os(Linux)
  import Glibc
#endif

/// The processor time the calling thread spent in `work`, user and system (#490).
///
/// What a bound on a computation's cost means: a runner busy with other suites can leave the
/// thread waiting for seconds, which a clock on the wall counts and this one does not.
func threadTime(_ work: () -> Void) -> Duration {
  let before = currentThreadTime()
  work()
  return currentThreadTime() - before
}

private func currentThreadTime() -> Duration {
  #if os(Windows)
    var creation = FILETIME()
    var exit = FILETIME()
    var kernel = FILETIME()
    var user = FILETIME()
    guard GetThreadTimes(GetCurrentThread(), &creation, &exit, &kernel, &user) else { return .zero }
    func ticks(_ time: FILETIME) -> UInt64 {
      UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
    }
    // In hundreds of nanoseconds.
    return .nanoseconds(Int64((ticks(kernel) + ticks(user)) * 100))
  #else
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
  #endif
}
