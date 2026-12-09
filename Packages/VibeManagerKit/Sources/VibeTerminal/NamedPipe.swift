#if os(Windows)
  import Foundation
  import VibeApplication
  import VibeProcess
  import WinSDK

  // Macros Swift does not import, or imports with a type of its own choosing.
  private let pipeAccessDuplex: DWORD = 0x0000_0003
  private let fileFlagOverlapped: DWORD = 0x4000_0000
  private let fileFlagFirstPipeInstance: DWORD = 0x0008_0000
  /// `PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT` are all 0.
  private let pipeRejectRemoteClients: DWORD = 0x0000_0008
  private let pipeUnlimitedInstances: DWORD = 255
  private let pipeServerEnd: DWORD = 0x0000_0001
  /// `SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION`: the host may learn who connects, and
  /// never act as them.
  private let identificationOnly: DWORD = 0x0010_0000 | 0x0001_0000
  /// `GENERIC_ALL`.
  private let genericAll: DWORD = 0x1000_0000
  private let waitObject0: DWORD = 0
  private let waitTimeout: DWORD = 0x0000_0102
  private let pipeBufferSize: DWORD = 64 * 1_024

  /// The user this process runs as, by the SID of its token.
  enum WindowsAccount {
    /// The current user's SID, as text: `S-1-5-21-…`.
    static let currentUser: String? = {
      var token: HANDLE?
      guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
        return nil
      }
      defer { CloseHandle(token) }
      return user(ofToken: token)
    }()

    /// The SID of the user a process runs as, as text; `nil` when it cannot be read.
    static func user(ofProcess process: HANDLE) -> String? {
      var token: HANDLE?
      guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return nil }
      defer { CloseHandle(token) }
      return user(ofToken: token)
    }

    /// The current user's SID, as bytes, for an access list.
    static func currentUserSID() -> [UInt8]? {
      var token: HANDLE?
      guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else {
        return nil
      }
      defer { CloseHandle(token) }
      return withTokenUser(token) { sid in
        [UInt8](UnsafeRawBufferPointer(start: sid, count: Int(GetLengthSid(sid))))
      }
    }

    private static func user(ofToken token: HANDLE) -> String? {
      withTokenUser(token) { text(of: $0) }.flatMap { $0 }
    }

    private static func withTokenUser<Result>(
      _ token: HANDLE, _ body: (PSID) -> Result
    ) -> Result? {
      var size: DWORD = 0
      _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
      guard size > 0 else { return nil }
      let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
      defer { buffer.deallocate() }
      guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
      let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
      guard let sid = user.User.Sid, IsValidSid(sid) else { return nil }
      return body(sid)
    }

    /// A SID written as Windows writes it, `S-<revision>-<authority>-<sub-authority>…`, without
    /// `ConvertSidToStringSidW`, whose header Swift does not import.
    static func text(of sid: PSID) -> String? {
      guard IsValidSid(sid), let authority = GetSidIdentifierAuthority(sid),
        let count = GetSidSubAuthorityCount(sid)
      else { return nil }
      let revision = sid.load(as: UInt8.self)
      let bytes = withUnsafeBytes(of: authority.pointee.Value) { Array($0) }
      let value = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
      var text = "S-\(revision)-\(value)"
      for index in 0..<DWORD(count.pointee) {
        guard let part = GetSidSubAuthority(sid, index) else { return nil }
        text += "-\(part.pointee)"
      }
      return text
    }
  }

  /// The host's transport on Windows (#502): a named pipe, in byte mode, local clients only, whose
  /// access list admits the current user alone. The frames are the socket's (`TerminalHostWire`),
  /// unchanged.
  enum NamedPipe {
    /// Who is at the other end of a connected pipe.
    struct Peer {
      let processIdentifier: Int32
      /// The SID of the user it runs as.
      let user: String?
      /// The file it runs, as Windows loaded it.
      let image: String?
    }

    /// A handle connected to the pipe `name`, or `nil` when nothing listens there. A pipe whose
    /// every instance is taken at that moment — a connection just accepted, the next one not yet
    /// offered — is waited for a little.
    static func connect(to name: String) -> HANDLE? {
      for _ in 0..<5 {
        let handle = name.withCString(encodedAs: UTF16.self) { name in
          CreateFileW(
            name, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
            fileFlagOverlapped | identificationOnly, nil)
        }
        if let handle, handle != INVALID_HANDLE_VALUE { return handle }
        guard GetLastError() == DWORD(ERROR_PIPE_BUSY) else { return nil }
        _ = name.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, 200) }
      }
      return nil
    }

    /// Whether a pipe of that name exists, offered or busy.
    static func exists(_ name: String) -> Bool {
      let found = name.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, 1) }
      return found || GetLastError() == DWORD(ERROR_SEM_TIMEOUT)
    }

    /// The process at the other end of `handle`, the user it runs as and the file it runs.
    ///
    /// The process is held open while it is looked at: its number cannot pass to another process
    /// meanwhile. The pipe must still be connected once it is: a peer that had already gone would
    /// have broken it, and its number could have been given to another process before it was
    /// opened.
    static func peer(of handle: HANDLE) -> Peer? {
      var flags: DWORD = 0
      guard GetNamedPipeInfo(handle, &flags, nil, nil, nil) else { return nil }
      var processIdentifier: ULONG = 0
      let found =
        flags & pipeServerEnd != 0
        ? GetNamedPipeClientProcessId(handle, &processIdentifier)
        : GetNamedPipeServerProcessId(handle, &processIdentifier)
      // The pipe the application reached must be one its user made for themselves alone: the
      // number Windows gives for the server is that of the process that created the instance,
      // whose handle may since live in another process, and the number pass to one of ours.
      // Nobody else can make the user the owner of what they create.
      if flags & pipeServerEnd == 0, !isTheUsersAlone(handle) { return nil }
      guard found, processIdentifier != 0,
        let process = OpenProcess(
          DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(processIdentifier))
      else { return nil }
      defer { CloseHandle(process) }
      var available: DWORD = 0
      guard PeekNamedPipe(handle, nil, 0, nil, &available, nil) else { return nil }
      return Peer(
        processIdentifier: Int32(bitPattern: UInt32(processIdentifier)),
        user: WindowsAccount.user(ofProcess: process),
        image: imagePath(of: process))
    }

    /// Whether the pipe of `handle` is owned by the current user, and its access list admits them
    /// alone, as `withUserOnlySecurity` makes it.
    static func isTheUsersAlone(_ handle: HANDLE) -> Bool {
      guard var user = WindowsAccount.currentUserSID() else { return false }
      var owner: PSID?
      var list: PACL?
      var descriptor: PSECURITY_DESCRIPTOR?
      let status = GetSecurityInfo(
        handle, SE_KERNEL_OBJECT,
        SECURITY_INFORMATION(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION), &owner, nil,
        &list, nil, &descriptor)
      defer { if let descriptor { LocalFree(descriptor) } }
      guard status == DWORD(ERROR_SUCCESS), let owner, let list, list.pointee.AceCount == 1
      else { return false }
      var entry: LPVOID?
      guard GetAce(list, 0, &entry), let ace = entry,
        ace.assumingMemoryBound(to: ACE_HEADER.self).pointee.AceType
          == BYTE(ACCESS_ALLOWED_ACE_TYPE)
      else { return false }
      let grantee = ace.advanced(
        by: MemoryLayout<ACE_HEADER>.size + MemoryLayout<ACCESS_MASK>.size)
      return user.withUnsafeMutableBytes { mine in
        EqualSid(owner, mine.baseAddress) && EqualSid(grantee, mine.baseAddress)
      }
    }

    private static func imagePath(of process: HANDLE) -> String? {
      var buffer = [WCHAR](repeating: 0, count: 32_768)
      var length = DWORD(buffer.count)
      guard QueryFullProcessImageNameW(process, 0, &buffer, &length), length > 0 else {
        return nil
      }
      return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
    }

    /// Creates an instance of the pipe `name`, offered to the next client. The first one fails if
    /// any process already has a pipe of that name — another host, or a program that took the
    /// name first, whom no client would then be handed to.
    static func makeInstance(_ name: String, first: Bool) -> HANDLE? {
      withUserOnlySecurity { attributes in
        let handle = name.withCString(encodedAs: UTF16.self) { name in
          CreateNamedPipeW(
            name, pipeAccessDuplex | fileFlagOverlapped | (first ? fileFlagFirstPipeInstance : 0),
            pipeRejectRemoteClients, pipeUnlimitedInstances, pipeBufferSize, pipeBufferSize, 0,
            attributes)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
      } ?? nil
    }

    /// Security attributes whose access list holds one entry: the current user's full control.
    /// Nobody else — another user, an administrator who has not taken it — may open the pipe.
    static func withUserOnlySecurity<Result>(
      _ body: (UnsafeMutablePointer<SECURITY_ATTRIBUTES>) -> Result
    ) -> Result? {
      guard var sid = WindowsAccount.currentUserSID() else { return nil }
      let entrySize = MemoryLayout<ACE_HEADER>.size + MemoryLayout<ACCESS_MASK>.size + sid.count
      let size = (MemoryLayout<ACL>.size + entrySize + 3) & ~3
      let listBuffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
      defer { listBuffer.deallocate() }
      let list = listBuffer.bindMemory(to: ACL.self, capacity: 1)
      guard InitializeAcl(list, DWORD(size), DWORD(ACL_REVISION)) else { return nil }
      let added = sid.withUnsafeMutableBytes { bytes in
        AddAccessAllowedAce(list, DWORD(ACL_REVISION), genericAll, bytes.baseAddress)
      }
      guard added else { return nil }
      // `SECURITY_DESCRIPTOR_MIN_LENGTH` is 40 bytes on 64-bit Windows.
      let descriptor = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
      defer { descriptor.deallocate() }
      return sid.withUnsafeMutableBytes { owner -> Result? in
        // The user as its owner, whatever the token's default owner — the Administrators group,
        // for an elevated administrator: the client checks it (`isTheUsersAlone`).
        guard InitializeSecurityDescriptor(descriptor, 1),
          SetSecurityDescriptorDacl(descriptor, true, list, false),
          SetSecurityDescriptorOwner(descriptor, owner.baseAddress, false)
        else { return nil }
        var attributes = SECURITY_ATTRIBUTES(
          nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor,
          bInheritHandle: false)
        return body(&attributes)
      }
    }
  }

  /// The host's listening side: a thread offers an instance of the pipe, hands each client that
  /// connects to it, and offers the next, until cancelled.
  final class NamedPipeListener: @unchecked Sendable {
    let name: String
    private let stopEvent: HANDLE
    /// The first instance, created by `init` so that a name already taken fails there.
    private var first: HANDLE?

    init(name: String) throws {
      self.name = name
      guard let first = NamedPipe.makeInstance(name, first: true) else {
        throw TerminalError.spawnFailed(code: Int32(bitPattern: GetLastError()))
      }
      guard let stopEvent = CreateEventW(nil, true, false, nil) else {
        CloseHandle(first)
        throw TerminalError.spawnFailed(code: Int32(bitPattern: GetLastError()))
      }
      self.first = first
      self.stopEvent = stopEvent
    }

    deinit {
      if let first { CloseHandle(first) }
      CloseHandle(stopEvent)
    }

    /// Starts accepting; `onClient` is handed each connected handle, and owns it from then on.
    func start(_ onClient: @escaping @Sendable (HANDLE) -> Void) {
      guard let instance = first else { return }
      first = nil
      nonisolated(unsafe) let initial = instance
      let thread = Thread { [self] in serve(from: initial, onClient) }
      thread.name = "com.hadrienl.VibeManager.terminal-host.accept"
      thread.start()
    }

    /// Stops offering the pipe. A client already handed over is not affected.
    func cancel() {
      _ = SetEvent(stopEvent)
    }

    private var isCancelled: Bool {
      WaitForSingleObject(stopEvent, 0) == waitObject0
    }

    private func serve(from initial: HANDLE, _ onClient: @Sendable (HANDLE) -> Void) {
      guard let event = CreateEventW(nil, true, false, nil) else {
        CloseHandle(initial)
        return
      }
      let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
      defer {
        CloseHandle(event)
        overlapped.deallocate()
      }
      var instance: HANDLE? = initial
      while !isCancelled {
        guard let current = instance else {
          // No instance could be made — out of resources for a moment: tried again shortly.
          if WaitForSingleObject(stopEvent, 100) == waitObject0 { return }
          instance = NamedPipe.makeInstance(name, first: false)
          continue
        }
        overlapped.initialize(to: OVERLAPPED())
        overlapped.pointee.hEvent = event
        _ = ResetEvent(event)
        var connected = ConnectNamedPipe(current, overlapped)
        if !connected {
          switch GetLastError() {
          case DWORD(ERROR_PIPE_CONNECTED):
            connected = true
          case DWORD(ERROR_IO_PENDING):
            let handles: [HANDLE?] = [event, stopEvent]
            let result = handles.withUnsafeBufferPointer {
              WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, INFINITE)
            }
            var transferred: DWORD = 0
            if result == waitObject0 {
              connected = GetOverlappedResult(current, overlapped, &transferred, false)
            } else {
              _ = CancelIoEx(current, overlapped)
              _ = GetOverlappedResult(current, overlapped, &transferred, true)
            }
          default:
            break
          }
        }
        guard !isCancelled else {
          CloseHandle(current)
          return
        }
        // The next instance is offered before this client is served, so that a pipe with a client
        // is never one with nobody listening.
        instance = NamedPipe.makeInstance(name, first: false)
        if connected {
          onClient(current)
        } else {
          CloseHandle(current)
        }
      }
      if let instance { CloseHandle(instance) }
    }
  }

  /// Starts a program of the application detached from it (#502): no console of its own nor the
  /// application's, a process group of its own, and outside the application's Job Object when that
  /// job lets its processes leave it — a terminal, an editor or a test runner may have put the
  /// application in one, and closing it would end the host with them.
  enum WindowsDetachedProcess {
    private static let detachedProcess: DWORD = 0x0000_0008
    private static let createNewProcessGroup: DWORD = 0x0000_0200
    private static let createBreakawayFromJob: DWORD = 0x0100_0000
    private static let createUnicodeEnvironment: DWORD = 0x0000_0400

    static func spawn(path: String, arguments: [String], environment: [String]) throws -> pid_t {
      var variables: [String: String] = [:]
      for entry in environment {
        guard let separator = entry.firstIndex(of: "="), separator != entry.startIndex else {
          continue
        }
        variables[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
      }
      let line = BoundedProcess.commandLine(path: path, arguments: arguments)
      let base = detachedProcess | createNewProcessGroup | createUnicodeEnvironment
      // Leaving the job is asked first; a job that does not allow it refuses the whole creation,
      // and the host is then started inside it, as the best that can be done.
      do {
        return try create(path, line, variables, flags: base | createBreakawayFromJob)
      } catch let error as TerminalError {
        guard case .spawnFailed(let code) = error, code == Int32(ERROR_ACCESS_DENIED) else {
          throw error
        }
        return try create(path, line, variables, flags: base)
      }
    }

    private static func create(
      _ path: String, _ line: String, _ variables: [String: String], flags: DWORD
    ) throws -> pid_t {
      var commandLine = Array(line.utf16) + [0]
      var environmentBlock = BoundedProcess.environmentBlock(variables)
      var startup = STARTUPINFOW()
      startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
      var information = PROCESS_INFORMATION()
      let created = path.withCString(encodedAs: UTF16.self) { application in
        CreateProcessW(
          application, &commandLine, nil, nil, false, flags, &environmentBlock, nil, &startup,
          &information)
      }
      guard created else {
        throw TerminalError.spawnFailed(code: Int32(bitPattern: GetLastError()))
      }
      CloseHandle(information.hThread)
      CloseHandle(information.hProcess)
      return pid_t(bitPattern: information.dwProcessId)
    }
  }
#endif
