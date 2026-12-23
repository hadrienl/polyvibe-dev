import Foundation

#if canImport(Darwin)
  import Darwin
#elseif os(Windows)
  import WinSDK
#else
  import Glibc
#endif

/// A lock file held by one copy of the application at a time (#405, #510): `flock` on the Mac and
/// Linux, `LockFileEx` on Windows (#488). The lock goes with the file's descriptor, or its handle:
/// a copy that crashes lets the others through.
package enum FileLock {
  /// Runs `body` holding the lock file `url`, made when it is not there, in a folder that exists.
  /// Never waits for it forever: past `timeout`, throws `busy`.
  package static func holding<T>(
    _ url: URL, timeout: Duration, busy: any Error, _ body: () throws -> T
  ) throws -> T {
    #if os(Windows)
      let handle = PlatformFiles.withWidePath(url) { path in
        CreateFileW(
          path, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
          DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_ALWAYS),
          DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else {
        throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
      }
      defer { CloseHandle(handle) }
      let deadline = ContinuousClock.now + timeout
      var overlapped = OVERLAPPED()
      while !LockFileEx(
        handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY), 0, DWORD.max,
        DWORD.max, &overlapped)
      {
        guard GetLastError() == DWORD(ERROR_LOCK_VIOLATION) else {
          throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        guard ContinuousClock.now < deadline else { throw busy }
        Sleep(10)
      }
      defer {
        var overlapped = OVERLAPPED()
        UnlockFileEx(handle, 0, DWORD.max, DWORD.max, &overlapped)
      }
      return try body()
    #else
      let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      defer { close(descriptor) }
      let deadline = ContinuousClock.now + timeout
      while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
        let code = errno
        guard code == EWOULDBLOCK || code == EINTR else {
          throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard ContinuousClock.now < deadline else { throw busy }
        usleep(10_000)
      }
      defer { flock(descriptor, LOCK_UN) }
      return try body()
    #endif
  }
}
