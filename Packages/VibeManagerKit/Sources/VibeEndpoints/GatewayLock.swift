import Foundation

#if canImport(Darwin)
  import Darwin
#elseif os(Windows)
  import WinSDK
#elseif canImport(Glibc)
  import Glibc
#endif

/// `gateway.lock`, held by the running gateway: `flock` on the Mac and Linux, `LockFileEx` on
/// Windows (#489). Either goes with the process, however it ends.
struct GatewayLock: ~Copyable {
  #if os(Windows)
    private let handle: HANDLE
  #else
    private let descriptor: Int32
  #endif

  /// Opens the lock file, creating it when `create`. `nil` when it cannot be opened.
  init?(url: URL, create: Bool) {
    #if os(Windows)
      // Opened by its UTF-16 name, a home such as `C:\Users\Hélène` being no narrow path; not
      // inherited.
      guard let path = url.withUnsafeFileSystemRepresentation({ $0.map { String(cString: $0) } })
      else { return nil }
      let opened = path.withCString(encodedAs: UTF16.self) { path in
        CreateFileW(
          path, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
          DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE), nil,
          DWORD(create ? OPEN_ALWAYS : OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let opened, opened != INVALID_HANDLE_VALUE else { return nil }
      self.handle = opened
    #else
      let flags = create ? O_CREAT | O_RDWR | O_CLOEXEC : O_RDWR | O_CLOEXEC
      let descriptor = open(url.path, flags, 0o600)
      guard descriptor >= 0 else { return nil }
      self.descriptor = descriptor
    #endif
  }

  enum Attempt {
    case locked
    case heldElsewhere
    case failed
  }

  /// Takes the lock without waiting.
  func tryLock() -> Attempt {
    #if os(Windows)
      var overlapped = OVERLAPPED()
      if LockFileEx(
        handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK) | DWORD(LOCKFILE_FAIL_IMMEDIATELY), 0, 1, 0,
        &overlapped)
      {
        return .locked
      }
      return GetLastError() == DWORD(ERROR_LOCK_VIOLATION) ? .heldElsewhere : .failed
    #else
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return .locked }
      return errno == EWOULDBLOCK ? .heldElsewhere : .failed
    #endif
  }

  func unlock() {
    #if os(Windows)
      var overlapped = OVERLAPPED()
      _ = UnlockFileEx(handle, 0, 1, 0, &overlapped)
    #else
      flock(descriptor, LOCK_UN)
    #endif
  }

  deinit {
    #if os(Windows)
      CloseHandle(handle)
    #else
      close(descriptor)
    #endif
  }
}
