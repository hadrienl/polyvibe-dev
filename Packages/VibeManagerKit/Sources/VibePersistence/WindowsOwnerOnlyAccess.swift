#if os(Windows)
  import Foundation
  import WinSDK

  /// Windows' counterpart of the Mac's `0700` and `0600` (#488): a protected access list holding one
  /// entry, the current user's full control.
  ///
  /// Protected, it no longer inherits what the parent folder allows — on `%LOCALAPPDATA%`, the
  /// system and the administrators. On a folder the entry is inherited by everything created inside
  /// it later, which is how a store's new file ends up the user's alone, where the Mac gives it
  /// `0600` itself. Administrators can still take a file back, as root can on the Mac.
  enum WindowsOwnerOnlyAccess {
    /// `FILE_ALL_ACCESS`, which Swift does not import: a macro built from other macros.
    static let fullControl: DWORD = 0x001F_01FF
    /// `OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE`.
    static let inheritedByContents = DWORD(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE)

    enum Kind {
      case directory, file, other
    }

    static func repair(_ directories: [URL]) -> [URL] {
      guard let user = currentUser() else { return [] }
      let folders = directories.filter { kind(of: $0) == .directory }
      var candidates = folders.map { ($0, true) }
      for folder in folders {
        let entries =
          (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []
        candidates += entries.filter { kind(of: $0) == .file }.map { ($0, false) }
      }
      // Judged before anything changes: a folder's new list reaches what inherits from it, which
      // would then read as owner only without having been so. Each is said, as the Mac says each
      // mode it changes.
      let loose = candidates.filter { url, isDirectory in
        !isOwnerOnly(url, isDirectory: isDirectory, user: user)
      }
      return loose.filter { url, isDirectory in restrict(url, isDirectory: isDirectory, user: user) }
        .map(\.0)
    }

    /// What is at `url`, never following a reparse point: a symbolic link or a junction is
    /// `other`, as `lstat` sees a link on the Mac.
    static func kind(of url: URL) -> Kind {
      let attributes = PlatformFiles.withWidePath(url) { GetFileAttributesW($0) }
      // `INVALID_FILE_ATTRIBUTES`.
      guard attributes != DWORD.max else { return .other }
      if attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 { return .other }
      return attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? .directory : .file
    }

    /// Whether `url` answers the current user alone. `false` when it cannot be read.
    static func isOwnerOnly(_ url: URL) -> Bool {
      guard let user = currentUser() else { return false }
      return isOwnerOnly(url, isDirectory: kind(of: url) == .directory, user: user)
    }

    /// The SID of the user this process runs as, copied out of its token.
    static func currentUser() -> [UInt8]? {
      var token: HANDLE?
      guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
        return nil
      }
      defer { CloseHandle(token) }
      var size: DWORD = 0
      _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
      guard size > 0 else { return nil }
      let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
      defer { buffer.deallocate() }
      guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
      let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
      guard let sid = user.User.Sid, IsValidSid(sid) else { return nil }
      return [UInt8](UnsafeRawBufferPointer(start: sid, count: Int(GetLengthSid(sid))))
    }

    private static func isOwnerOnly(_ url: URL, isDirectory: Bool, user: [UInt8]) -> Bool {
      var dacl: PACL?
      var descriptor: PSECURITY_DESCRIPTOR?
      let status = PlatformFiles.withWidePath(url) { path in
        GetNamedSecurityInfoW(
          path, SE_FILE_OBJECT, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION), nil, nil, &dacl,
          nil, &descriptor)
      }
      defer { if let descriptor { LocalFree(descriptor) } }
      guard status == DWORD(ERROR_SUCCESS), let descriptor, let dacl else { return false }
      var control: SECURITY_DESCRIPTOR_CONTROL = 0
      var revision: DWORD = 0
      guard GetSecurityDescriptorControl(descriptor, &control, &revision),
        dacl.pointee.AceCount == 1
      else { return false }
      let isProtected = control & SECURITY_DESCRIPTOR_CONTROL(SE_DACL_PROTECTED) != 0
      var entry: LPVOID?
      guard GetAce(dacl, 0, &entry), let entry else { return false }
      let header = entry.assumingMemoryBound(to: ACE_HEADER.self).pointee
      guard header.AceType == BYTE(ACCESS_ALLOWED_ACE_TYPE) else { return false }
      // Not protected, its one entry must come from its folder: a folder whose inheritable entries
      // are this one alone, owner only already. What is created in a repaired folder reads so.
      guard isProtected || DWORD(header.AceFlags) & DWORD(INHERITED_ACE) != 0 else { return false }
      if isDirectory, DWORD(header.AceFlags) & inheritedByContents != inheritedByContents {
        return false
      }
      let allowed = entry.assumingMemoryBound(to: ACCESS_ALLOWED_ACE.self).pointee
      guard allowed.Mask & fullControl == fullControl else { return false }
      // The SID follows the header and the mask, in place of `SidStart`.
      let sid = entry.advanced(by: MemoryLayout<ACE_HEADER>.size + MemoryLayout<ACCESS_MASK>.size)
      return user.withUnsafeBytes { mine in
        EqualSid(sid, UnsafeMutableRawPointer(mutating: mine.baseAddress))
      }
    }

    private static func restrict(_ url: URL, isDirectory: Bool, user: [UInt8]) -> Bool {
      // The list's header, then one entry: its header, its mask and the SID.
      let entrySize = MemoryLayout<ACE_HEADER>.size + MemoryLayout<ACCESS_MASK>.size + user.count
      let size = (MemoryLayout<ACL>.size + entrySize + 3) & ~3
      let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
      defer { buffer.deallocate() }
      let list = buffer.bindMemory(to: ACL.self, capacity: 1)
      guard InitializeAcl(list, DWORD(size), DWORD(ACL_REVISION)) else { return false }
      var sid = user
      let added = sid.withUnsafeMutableBytes { bytes in
        AddAccessAllowedAceEx(
          list, DWORD(ACL_REVISION), isDirectory ? inheritedByContents : 0, fullControl,
          bytes.baseAddress)
      }
      guard added else { return false }
      // `PROTECTED_DACL_SECURITY_INFORMATION`: the parent's entries are no longer inherited.
      let information = SECURITY_INFORMATION(DACL_SECURITY_INFORMATION) | 0x8000_0000
      let status = PlatformFiles.withWidePath(url) { path in
        SetNamedSecurityInfoW(
          UnsafeMutablePointer(mutating: path), SE_FILE_OBJECT, information, nil, nil, list, nil)
      }
      return status == DWORD(ERROR_SUCCESS)
    }
  }
#endif
