import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// A lock file of the runtime directory, held exclusively: the host's, the application's, the
/// owner's (ADR 0017, #436, #437). The kernel lets go of it when its holder dies, however it dies,
/// so a held lock means a live holder.
///
/// `flock` on the Mac and Linux, as before. `LockFileEx` on Windows (#502), on one byte far past
/// the end of the file: Windows locks are mandatory, and a lock over the contents would keep
/// another process from reading who holds it.
final class RuntimeFileLock: @unchecked Sendable {
  #if os(Windows)
    private let handle: HANDLE
    /// Where the lock sits: past any content the file will ever have.
    private static let lockedOffsetHigh: DWORD = 0x7FFF_FFFF

    private init(handle: HANDLE) {
      self.handle = handle
    }
  #else
    let descriptor: Int32

    private init(descriptor: Int32) {
      self.descriptor = descriptor
    }
  #endif

  /// Opens the lock file, created private to the user if it is not there. `nil` when it cannot be.
  static func open(_ path: String, creating: Bool = true) -> RuntimeFileLock? {
    #if os(Windows)
      let handle = PseudoConsoleLauncher.nativePath(URL(fileURLWithPath: path))
        .withCString(encodedAs: UTF16.self) { path in
          CreateFileW(
            path, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
            DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE), nil,
            DWORD(creating ? OPEN_ALWAYS : OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
      return RuntimeFileLock(handle: handle)
    #else
      let descriptor =
        creating
        ? systemOpen(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        : systemOpen(path, O_RDWR | O_CLOEXEC, 0)
      guard descriptor >= 0 else { return nil }
      return RuntimeFileLock(descriptor: descriptor)
    #endif
  }

  /// Takes the lock, without waiting. `false` when another process holds it.
  func tryLock() -> Bool {
    #if os(Windows)
      var overlapped = OVERLAPPED()
      overlapped.OffsetHigh = Self.lockedOffsetHigh
      return LockFileEx(
        handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK) | DWORD(LOCKFILE_FAIL_IMMEDIATELY), 0, 1, 0,
        &overlapped)
    #else
      return flock(descriptor, LOCK_EX | LOCK_NB) == 0
    #endif
  }

  /// Whether the last `tryLock` failed because another process holds the lock, and not for
  /// another reason.
  static func failedBecauseHeld() -> Bool {
    #if os(Windows)
      return GetLastError() == DWORD(ERROR_LOCK_VIOLATION)
    #else
      return errno == EWOULDBLOCK
    #endif
  }

  func unlock() {
    #if os(Windows)
      var overlapped = OVERLAPPED()
      overlapped.OffsetHigh = Self.lockedOffsetHigh
      _ = UnlockFileEx(handle, 0, 1, 0, &overlapped)
    #else
      flock(descriptor, LOCK_UN)
    #endif
  }

  func close() {
    #if os(Windows)
      _ = CloseHandle(handle)
    #else
      _ = systemClose(descriptor)
    #endif
  }

  /// Replaces the file's contents with `text`.
  func write(_ text: String) {
    let bytes = Array(text.utf8)
    #if os(Windows)
      var position = LARGE_INTEGER()
      position.QuadPart = 0
      guard SetFilePointerEx(handle, position, nil, DWORD(FILE_BEGIN)), SetEndOfFile(handle)
      else { return }
      var written: DWORD = 0
      _ = bytes.withUnsafeBytes { buffer in
        WriteFile(handle, buffer.baseAddress, DWORD(buffer.count), &written, nil)
      }
    #else
      ftruncate(descriptor, 0)
      _ = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
    #endif
  }

  /// The first `limit` bytes of the file, as text; `nil` when it is empty or cannot be read.
  func read(limit: Int) -> String? {
    var buffer = [UInt8](repeating: 0, count: limit)
    #if os(Windows)
      var overlapped = OVERLAPPED()
      var count: DWORD = 0
      let read = buffer.withUnsafeMutableBytes { raw in
        ReadFile(handle, raw.baseAddress, DWORD(raw.count), &count, &overlapped)
      }
      guard read, count > 0 else { return nil }
      return String(decoding: buffer.prefix(Int(count)), as: UTF8.self)
    #else
      let count = pread(descriptor, &buffer, buffer.count, 0)
      guard count > 0 else { return nil }
      return String(decoding: buffer.prefix(count), as: UTF8.self)
    #endif
  }

  /// Whether another process holds the lock at `path`. Taken and let go at once when nobody does;
  /// a file that is not there is held by nobody.
  static func isHeld(at path: String) -> Bool {
    guard let lock = open(path, creating: false) else { return false }
    defer { lock.close() }
    if lock.tryLock() {
      lock.unlock()
      return false
    }
    return failedBecauseHeld()
  }
}

/// This process's number, as the host's wire and lock files carry it.
var currentProcessIdentifier: Int32 {
  #if os(Windows)
    Int32(bitPattern: GetCurrentProcessId())
  #else
    getpid()
  #endif
}

#if canImport(Darwin)
  private func systemOpen(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
    Darwin.open(path, flags, mode)
  }

  private func systemClose(_ descriptor: Int32) -> Int32 { Darwin.close(descriptor) }
#elseif canImport(Glibc)
  private func systemOpen(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
    Glibc.open(path, flags, mode)
  }

  private func systemClose(_ descriptor: Int32) -> Int32 { Glibc.close(descriptor) }
#endif
