import Foundation

#if canImport(Darwin)
  import Darwin
#elseif os(Windows)
  import WinSDK
#else
  import Glibc
#endif

/// A file this process appends to, alone: a descriptor opened with `O_APPEND` on the Mac and
/// Linux, a handle on Windows whose every write goes to the end (#488).
struct AppendOnlyFile: @unchecked Sendable {
  #if os(Windows)
    let handle: HANDLE
  #else
    let descriptor: Int32
  #endif

  /// Opens `url`, created owner only when it is not there.
  static func open(_ url: URL) -> AppendOnlyFile? {
    #if os(Windows)
      // Others may read it, rename it — the rotation of another copy — or remove it: Windows
      // refuses all three to a file held without sharing them. It has no mode: the folder's
      // access list, inherited, keeps it the user's (`DataDirectoryPermissions`).
      let handle = PlatformFiles.withWidePath(url) { path in
        CreateFileW(
          path, DWORD(FILE_APPEND_DATA) | DWORD(FILE_READ_ATTRIBUTES) | DWORD(SYNCHRONIZE),
          DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_ALWAYS),
          DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
      return AppendOnlyFile(handle: handle)
    #else
      #if canImport(Darwin)
        let descriptor = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
      #else
        let descriptor = Glibc.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
      #endif
      guard descriptor >= 0 else { return nil }
      fchmod(descriptor, 0o600)
      return AppendOnlyFile(descriptor: descriptor)
    #endif
  }

  /// The number of bytes written; fewer than given, or a negative number, when it failed.
  func append(_ data: Data) -> Int {
    #if os(Windows)
      // Opened for appending alone, the handle writes at the end whatever its position.
      var written: DWORD = 0
      let succeeded = data.withUnsafeBytes { buffer in
        WriteFile(handle, buffer.baseAddress, DWORD(buffer.count), &written, nil)
      }
      return succeeded ? Int(written) : -1
    #else
      return data.withUnsafeBytes { buffer in
        #if canImport(Darwin)
          Darwin.write(descriptor, buffer.baseAddress, buffer.count)
        #else
          Glibc.write(descriptor, buffer.baseAddress, buffer.count)
        #endif
      }
    #endif
  }

  func synchronize() {
    #if os(Windows)
      FlushFileBuffers(handle)
    #else
      fsync(descriptor)
    #endif
  }

  /// Its size, and its birth when the system keeps one it can be trusted for: on the Mac alone.
  /// Linux's `stat` has none, and Windows gives a new file the creation date of the one renamed
  /// away from the same name moments before (file system tunneling).
  func sizeAndBirth() -> (size: Int, birth: Date?)? {
    #if os(Windows)
      var size = LARGE_INTEGER()
      guard GetFileSizeEx(handle, &size) else { return nil }
      return (Int(size.QuadPart), nil)
    #else
      var status = stat()
      guard fstat(descriptor, &status) == 0 else { return nil }
      #if canImport(Darwin)
        return (
          Int(status.st_size),
          Date(timeIntervalSince1970: TimeInterval(status.st_birthtimespec.tv_sec))
        )
      #else
        return (Int(status.st_size), nil)
      #endif
    #endif
  }

  func close() {
    #if os(Windows)
      CloseHandle(handle)
    #elseif canImport(Darwin)
      Darwin.close(descriptor)
    #else
      Glibc.close(descriptor)
    #endif
  }
}

/// A file read as it grows, which others may append to, rename or remove meanwhile (#488).
struct FollowedFile: @unchecked Sendable {
  #if os(Windows)
    let handle: HANDLE
  #else
    let descriptor: Int32
  #endif

  static func open(_ url: URL) -> FollowedFile? {
    #if os(Windows)
      // Shared for everything, so that the hooks append, and the follower or another copy renames
      // it aside, while it is held.
      let handle = PlatformFiles.withWidePath(url) { path in
        CreateFileW(
          path, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
          nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
      return FollowedFile(handle: handle)
    #else
      #if canImport(Darwin)
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
      #else
        let descriptor = Glibc.open(url.path, O_RDONLY | O_CLOEXEC)
      #endif
      guard descriptor >= 0 else { return nil }
      return FollowedFile(descriptor: descriptor)
    #endif
  }

  /// What tells this file from another that later takes its name, and how long it is.
  func identityAndSize() -> (identity: UInt64, size: UInt64)? {
    #if os(Windows)
      var information = BY_HANDLE_FILE_INFORMATION()
      guard GetFileInformationByHandle(handle, &information) else { return nil }
      return (
        UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow),
        UInt64(information.nFileSizeHigh) << 32 | UInt64(information.nFileSizeLow)
      )
    #else
      var status = stat()
      guard fstat(descriptor, &status) == 0 else { return nil }
      return (UInt64(status.st_ino), UInt64(status.st_size))
    #endif
  }

  /// The same for whatever file `url` names now, `nil` when none.
  static func identityAndSize(of url: URL) -> (identity: UInt64, size: UInt64)? {
    #if os(Windows)
      guard let file = open(url) else { return nil }
      defer { file.close() }
      return file.identityAndSize()
    #else
      var status = stat()
      guard stat(url.path, &status) == 0 else { return nil }
      return (UInt64(status.st_ino), UInt64(status.st_size))
    #endif
  }

  /// Created again by a hook's `>>` after a rotation, a log has the umask's mode: brought back to
  /// the owner's alone. Windows has no mode: the folder's access list is inherited.
  func restrictToOwner() {
    #if !os(Windows)
      _ = fchmod(descriptor, 0o600)
    #endif
  }

  /// Reads at `offset` into `buffer`: the number of bytes read, `0` at the end.
  func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) -> Int {
    #if os(Windows)
      var overlapped = OVERLAPPED()
      overlapped.Offset = DWORD(truncatingIfNeeded: offset)
      overlapped.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
      var read: DWORD = 0
      guard ReadFile(handle, buffer.baseAddress, DWORD(buffer.count), &read, &overlapped) else {
        return 0
      }
      return Int(read)
    #else
      return pread(descriptor, buffer.baseAddress, buffer.count, off_t(offset))
    #endif
  }

  /// Another reference to the same open file, which outlives this one's closing.
  func duplicate() -> FollowedFile? {
    #if os(Windows)
      var copy: HANDLE?
      let process = GetCurrentProcess()
      guard
        DuplicateHandle(process, handle, process, &copy, 0, false, DWORD(DUPLICATE_SAME_ACCESS)),
        let copy
      else { return nil }
      return FollowedFile(handle: copy)
    #else
      let copy = dup(descriptor)
      return copy >= 0 ? FollowedFile(descriptor: copy) : nil
    #endif
  }

  func close() {
    #if os(Windows)
      CloseHandle(handle)
    #elseif canImport(Darwin)
      Darwin.close(descriptor)
    #else
      Glibc.close(descriptor)
    #endif
  }
}
