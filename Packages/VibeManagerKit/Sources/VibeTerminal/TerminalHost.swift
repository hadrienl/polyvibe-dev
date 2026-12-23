import Dispatch
import Foundation
import VibeApplication
import VibeDomain

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
  import os
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import VibeProcess
  import WinSDK
#endif

/// Where one terminal host lives: a private directory holding its socket and its lock.
///
/// One per data directory rather than one per user: an isolated copy of the application
/// (`VIBE_DATA_DIRECTORY`) has its own store and its own runtime document, and so its own host. The
/// directory is in the per-user temporary folder, private to the user and short enough for the 104
/// bytes of `sun_path` — which `~/Library/Application Support` does not guarantee.
///
/// On Linux it is under `$XDG_RUNTIME_DIR`, the user's own and emptied at logout (#502). On
/// Windows the directory holds the locks and the host's note of its stop, and the host listens on
/// a named pipe instead of a socket (`pipeName`).
public struct TerminalHostLocation: Hashable, Sendable {
  public let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  /// The host of the application whose data lives in `dataDirectory`.
  public init(dataDirectory: URL) {
    let name = Self.digest(of: dataDirectory.standardizedFileURL.path)
    directory = Self.runtimeRoot.appendingPathComponent(name, isDirectory: true)
  }

  /// The folder every host directory of this user sits in.
  public static var runtimeRoot: URL {
    #if os(Linux)
      // The user's runtime directory: private to them, on a memory file system, and emptied at
      // logout. Without one — a session no login manager opened — a folder of the user's own in
      // the temporary one, whose owner and mode `prepare()` checks before trusting it.
      if let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"],
        runtime.hasPrefix("/")
      {
        return URL(fileURLWithPath: runtime, isDirectory: true)
          .appendingPathComponent("vibe-manager", isDirectory: true)
      }
      // The same folder for a launch that did not inherit the variable — from SSH, a script — so
      // that it finds the host a launch from the desktop left there.
      var status = stat()
      let session = "/run/user/\(getuid())"
      if lstat(session, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
        status.st_uid == getuid(),
        status.st_mode & 0o077 == 0
      {
        return URL(fileURLWithPath: session, isDirectory: true)
          .appendingPathComponent("vibe-manager", isDirectory: true)
      }
      return URL(fileURLWithPath: "/tmp", isDirectory: true)
        .appendingPathComponent("vibe-manager-\(getuid())", isDirectory: true)
    #else
      return userTemporaryDirectory().appendingPathComponent("vibe-manager", isDirectory: true)
    #endif
  }

  /// 16 hexadecimal digits of the SHA-256 of `text`.
  static func digest(of text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// Named after the frozen core of the protocol: a host that spoke another one would listen
  /// elsewhere, and be drained rather than replaced.
  public var socketPath: String {
    directory.appendingPathComponent("host-v\(TerminalHostWire.protocolVersion).sock").path
  }

  #if os(Windows)
    /// The host's named pipe (#502): the user's SID, so that two users never look for each other's,
    /// a random name kept in this directory, so that each data directory has its own host and
    /// nobody who cannot read the user's temporary folder can tell it in advance and take it first,
    /// and the frozen core of the protocol, as the socket is named after it. A pipe has no folder
    /// to be private in: its access list admits the user alone (`NamedPipe`). `nil` until
    /// `prepare()` has drawn the name: no host can listen before it.
    public var pipeName: String? {
      guard let data = FileManager.default.contents(atPath: pipeNamePath),
        let name = String(data: data, encoding: .utf8),
        name.count == 32, name.allSatisfy(\.isHexDigit)
      else { return nil }
      let user = WindowsAccount.currentUser ?? "unknown"
      return #"\\.\pipe\vibe-manager-"#
        + "\(user)-\(name.lowercased())-host-v\(TerminalHostWire.protocolVersion)"
    }

    var pipeNamePath: String {
      directory.appendingPathComponent("pipe-name").path
    }

    /// Draws the pipe's name once: the application and its host, preparing the directory at the
    /// same moment, keep whichever was written first.
    func drawPipeName() {
      guard pipeName == nil else { return }
      var generator = SystemRandomNumberGenerator()
      let name = (0..<16).map { _ in
        String(format: "%02x", UInt8.random(in: 0...255, using: &generator))
      }
      .joined()
      try? Data(name.utf8).write(
        to: URL(fileURLWithPath: pipeNamePath), options: .withoutOverwriting)
    }
  #endif

  /// The socket the application listens on for the agents' web view tools (#69). In the host's
  /// directory for its privacy and its short path; the application listens there, not the host.
  public var browserSocketPath: String {
    directory.appendingPathComponent("browser-v1.sock").path
  }

  /// Where the application listens for its agents' tools: `browserSocketPath`, or on Windows a pipe
  /// named after the host's, as unforeseeable (#505). `nil` when no name could be drawn there. An
  /// agent keeps the address it was started with, so it does not change from a launch of the
  /// application to the next.
  public func toolChannelAddress() -> String? {
    #if os(Windows)
      try? prepare()
      return pipeName.map { $0 + "-tools-v1" }
    #else
      return browserSocketPath
    #endif
  }

  var lockPath: String {
    directory.appendingPathComponent("host.lock").path
  }

  /// Written by a host told to stop — a logout, a shutdown, `kill` — as it goes. A host that
  /// crashes writes nothing, which is how the next launch tells the two apart.
  var stopRequestPath: String {
    directory.appendingPathComponent("stop-requested").path
  }

  /// Whether a host listens here now.
  public var isListening: Bool {
    #if os(Windows)
      pipeName.map(NamedPipe.exists) ?? false
    #else
      FileManager.default.fileExists(atPath: socketPath)
    #endif
  }

  /// When a host was last told to stop, if one said so.
  public func lastStopRequest() -> Date? {
    guard let data = FileManager.default.contents(atPath: stopRequestPath),
      let seconds = Double(String(decoding: data, as: UTF8.self))
    else { return nil }
    return Date(timeIntervalSince1970: seconds)
  }

  func recordStopRequest(at date: Date = Date()) {
    let text = String(date.timeIntervalSince1970)
    FileManager.default.createFile(
      atPath: stopRequestPath, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
  }

  /// Creates the directory, private to the user.
  public func prepare() throws {
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    #if os(Linux)
      // A folder another user made first, in a shared temporary folder, would see every socket and
      // lock put in it: the folder must be the user's own, and nobody else's — and so must the
      // runtime root it sits in, when it does, which `/tmp/vibe-manager-<uid>` may be.
      let parent = directory.deletingLastPathComponent().standardizedFileURL.path
      if parent == Self.runtimeRoot.standardizedFileURL.path {
        try Self.ensurePrivate(parent)
      }
      try Self.ensurePrivate(directory.path)
    #elseif os(Windows)
      drawPipeName()
    #else
      chmod(directory.path, 0o700)
    #endif
  }

  #if os(Linux)
    /// Makes sure `path` is a real directory of this user's, closed to everyone else.
    static func ensurePrivate(_ path: String) throws {
      var status = stat()
      guard lstat(path, &status) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      guard status.st_mode & S_IFMT == S_IFDIR, status.st_uid == getuid() else {
        throw POSIXError(.EPERM)
      }
      if status.st_mode & 0o077 != 0 {
        guard chmod(path, 0o700) == 0 else { throw POSIXError(.EPERM) }
      }
    }
  #endif

  #if !os(Linux)
    private static func userTemporaryDirectory() -> URL {
      #if canImport(Darwin)
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if length > 0 {
          var buffer = [CChar](repeating: 0, count: length)
          if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) > 0 {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self), isDirectory: true)
          }
        }
      #endif
      // Windows: the user's own temporary folder, under their profile.
      return FileManager.default.temporaryDirectory
    }
  #endif
}

/// The terminal host process: the application's own binary, started with `--terminal-host`.
public enum TerminalHost {
  public static let argument = "--terminal-host"
  /// The frozen core this build speaks. An update that speaks another cannot take back the agents
  /// left running, and says so before it is installed (#92).
  public static let protocolVersion = TerminalHostWire.protocolVersion
  #if canImport(Darwin)
    private static let logger = Logger(
      subsystem: "eu.hadrien.VibeManager.terminal-host", category: "host")
  #endif

  /// Runs the host and never returns, when the arguments ask for it; returns at once otherwise.
  ///
  /// Called before anything of the application is set up: in host mode there is no
  /// `NSApplication`, so no Dock icon, no menu bar and no window.
  public static func runIfRequested(
    arguments: [String] = CommandLine.arguments,
    verifier: @autoclosure () -> any TerminalHostPeerVerifier = defaultVerifier(),
    diagnostics: (URL) -> Diagnostics = { _ in .disabled },
    fullDiskAccess: @autoclosure () -> (any FullDiskAccessProbe)? = nil
  ) {
    guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else {
      return
    }
    let location = TerminalHostLocation(
      directory: URL(fileURLWithPath: arguments[index + 1], isDirectory: true))
    // Given by the application, never guessed: an isolated copy logs beside its own data.
    var log = Diagnostics.disabled
    if let logIndex = arguments.firstIndex(of: logDirectoryArgument),
      logIndex + 1 < arguments.count, LocalPath.isAbsolute(arguments[logIndex + 1])
    {
      log = diagnostics(URL(fileURLWithPath: arguments[logIndex + 1], isDirectory: true))
    }
    run(
      at: location,
      configuration: TerminalHostServer.Configuration(
        verifier: verifier(), diagnostics: log, fullDiskAccess: fullDiskAccess()))
  }

  /// The program to start as this application in another mode, by an agent that may outlive it
  /// (#505): its own binary, or on Linux the AppImage it runs from, whose mount goes with it.
  public static func applicationExecutablePath() -> String? {
    #if os(Linux)
      if let image = AppImage.current?.image { return image }
    #endif
    #if os(Windows)
      return Bundle.main.executablePath?.replacingOccurrences(of: "/", with: "\\")
    #else
      return Bundle.main.executablePath
    #endif
  }

  /// What the application's binary requires of its peer: its own signature on the Mac, its own
  /// executable elsewhere (#502), until Windows and Linux builds are signed (#514).
  public static func defaultVerifier() -> any TerminalHostPeerVerifier {
    #if canImport(Darwin)
      CodeSigningPeerVerifier()
    #else
      ExecutablePeerVerifier()
    #endif
  }

  /// Followed by the folder the host writes `host.jsonl` in.
  public static let logDirectoryArgument = "--log-directory"

  public static func run(
    at location: TerminalHostLocation,
    configuration: TerminalHostServer.Configuration
  ) -> Never {
    #if !os(Windows)
      signal(SIGPIPE, SIG_IGN)
      signal(SIGHUP, SIG_IGN)
      signal(SIGTERM, SIG_IGN)
      signal(SIGINT, SIG_IGN)
    #endif
    let descriptors = raiseDescriptorLimit()
    let diagnostics = configuration.diagnostics

    do {
      try location.prepare()
    } catch {
      #if canImport(Darwin)
        logger.error("The host directory could not be created.")
      #endif
      exit(1)
    }

    // The lock comes before the socket: a host that cannot take it is a second one, and it leaves
    // without touching the socket the first one is listening on. It waits a little first — the
    // first one may be on its way out, idle, at the very moment the application asked for a host.
    let lock = RuntimeFileLock.open(location.lockPath)
    var isLocked = lock?.tryLock() ?? false
    let lockDeadline = ContinuousClock.now + .seconds(2)
    while let lock, !isLocked, ContinuousClock.now < lockDeadline {
      Thread.sleep(forTimeInterval: 0.05)
      isLocked = lock.tryLock()
    }
    guard isLocked else {
      #if canImport(Darwin)
        logger.info("Another terminal host holds the lock.")
      #endif
      diagnostics.record(.host, .info, "host.alreadyRunning")
      diagnostics.flush()
      exit(0)
    }
    diagnostics.record(
      .host, .info, "host.started", ["descriptorLimit": .count(Int(clamping: descriptors))])
    // Whatever the previous host said about its end has been read by now: an application only
    // starts a host after it has looked for the one it left.
    removeFile(location.stopRequestPath)
    // Held, the lock proves any socket left there belongs to a host that is gone. A named pipe
    // goes with the last of its handles, and leaves nothing behind.
    #if !os(Windows)
      unlink(location.socketPath)
    #endif

    let socketPath = location.socketPath
    let server = TerminalHostServer(configuration: configuration) {
      #if !os(Windows)
        unlink(socketPath)
      #endif
      exit(0)
    }
    let listener: TerminalHostListener
    do {
      listener = try listen(at: location, into: server)
    } catch {
      #if canImport(Darwin)
        logger.error("The host socket could not be bound.")
      #endif
      exit(1)
    }

    // Stopped on purpose — a logout, `kill`, the application stopping a host it cannot verify —
    // the host stops its agents first rather than leaving them without a terminal to write to.
    // Windows sends a windowless process nothing it could catch: stopped, it is ended outright,
    // which the next launch reads as the crash it cannot tell from it (ADR 0047).
    var signalSources: [any DispatchSourceSignal] = []
    #if !os(Windows)
      let queue = DispatchQueue(label: "com.hadrienl.VibeManager.terminal-host.signals")
      for signalNumber in [SIGTERM, SIGINT] {
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
        source.setEventHandler {
          // Said first, before the agents are given their grace period: the system may not wait
          // for it, and the next launch must know this was not a crash.
          location.recordStopRequest()
          diagnostics.record(
            .host, .notice, "host.stopRequested", ["signal": .code(signalNumber)])
          // Nobody may attach to a host on its way out: an application relaunched meanwhile would
          // take back agents about to be stopped, and then lose them with this host. Gone from the
          // socket, it leaves room for the next host instead.
          unlink(socketPath)
          listener.cancel()
          Task {
            await server.stopEverything()
            diagnostics.flush()
            exit(0)
          }
        }
        source.resume()
        signalSources.append(source)
      }
    #endif

    Task { await server.begin() }
    withExtendedLifetime((listener, signalSources, lock)) {
      dispatchMain()
    }
  }
}

extension TerminalHost {
  #if os(Windows)
    /// Windows has no limit on open handles to raise.
    @discardableResult
    static func raiseDescriptorLimit() -> UInt64 { 0 }
  #else
    /// Descriptors the host asks for. Every session holds its master, its slave, a dispatch source
    /// and a client's share of the socket: launchd's soft limit of 256 runs out at a few dozen
    /// sessions, and the host would fail in the middle of serving the others.
    static let descriptorLimit: rlim_t = 4096

    /// Raises the soft limit on open descriptors to `descriptorLimit`, never beyond the hard one,
    /// and never lowers it. Returns the soft limit in force afterwards.
    @discardableResult
    static func raiseDescriptorLimit() -> rlim_t {
      #if canImport(Darwin)
        let resource = RLIMIT_NOFILE
      #else
        let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
      #endif
      var limit = rlimit()
      guard getrlimit(resource, &limit) == 0 else { return 0 }
      let wanted = min(limit.rlim_max, descriptorLimit)
      guard limit.rlim_cur < wanted else { return limit.rlim_cur }
      limit.rlim_cur = wanted
      guard setrlimit(resource, &limit) == 0 else {
        getrlimit(resource, &limit)
        return limit.rlim_cur
      }
      return wanted
    }

    /// Hands every connection made to `listener` to `server`. The source is the only thing keeping
    /// the loop alive: cancelling it stops accepting, and closes the listener.
    static func accept(on listener: Int32, into server: TerminalHostServer)
      -> any DispatchSourceRead
    {
      _ = fcntl(listener, F_SETFL, fcntl(listener, F_GETFL, 0) | O_NONBLOCK)
      let queue = DispatchQueue(label: "com.hadrienl.VibeManager.terminal-host.accept")
      let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
      source.setEventHandler {
        while true {
          #if canImport(Darwin)
            let descriptor = Darwin.accept(listener, nil, nil)
          #else
            let descriptor = Glibc.accept(listener, nil, nil)
          #endif
          guard descriptor >= 0 else { return }
          _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
          Task { await server.accept(descriptor: descriptor) }
        }
      }
      source.setCancelHandler {
        UnixSocket.close(listener)
      }
      source.resume()
      return source
    }
  #endif

  /// Listens where `location` says — its socket, or its named pipe on Windows — and hands every
  /// connection to `server`, until cancelled.
  static func listen(
    at location: TerminalHostLocation, into server: TerminalHostServer
  ) throws -> TerminalHostListener {
    #if os(Windows)
      guard let name = location.pipeName else { throw TerminalError.spawnFailed(code: 2) }
      let pipe = try NamedPipeListener(name: name)
      pipe.start { handle in
        nonisolated(unsafe) let handle = handle
        Task { await server.accept(descriptor: handle) }
      }
      return TerminalHostListener { pipe.cancel() }
    #else
      let socket = try UnixSocket.listen(at: location.socketPath)
      #if canImport(Darwin)
        let source = accept(on: socket, into: server)
      #else
        // Linux's libdispatch does not mark its sources `Sendable`, as Apple's does.
        nonisolated(unsafe) let source = accept(on: socket, into: server)
      #endif
      return TerminalHostListener { source.cancel() }
    #endif
  }
}

/// Where a host listens: cancelled, it takes no more connections, and lets go of the socket or the
/// pipe.
final class TerminalHostListener: Sendable {
  private let onCancel: @Sendable () -> Void

  init(onCancel: @escaping @Sendable () -> Void) {
    self.onCancel = onCancel
  }

  func cancel() {
    onCancel()
  }
}

/// Starts a terminal host.
public protocol TerminalHostLaunching: Sendable {
  func launch(at location: TerminalHostLocation) throws
}

/// Starts the host from an executable that runs it when given `--terminal-host`.
///
/// Spawned, not registered with `launchd`: the host has no reason to exist before the application
/// first opens a terminal, nor after a restart, and an agent registered through `SMAppService`
/// costs a visible, revocable background item for neither.
public struct ExecutableTerminalHostLauncher: TerminalHostLaunching {
  private let executableURL: URL
  private let logDirectory: URL?
  private let disclaimsResponsibility: Bool

  /// - Parameter disclaimsResponsibility: `false` only for a test whose own sandbox refuses a child
  ///   that answers for itself; the application always disclaims (see `ResponsibilityDisclaimer`).
  public init(
    executableURL: URL, logDirectory: URL? = nil, disclaimsResponsibility: Bool = true
  ) {
    self.executableURL = executableURL
    self.logDirectory = logDirectory
    self.disclaimsResponsibility = disclaimsResponsibility
  }

  /// The application's own binary.
  ///
  /// On Linux, run from an AppImage, the image itself (#502): the binary sits in the image's
  /// mount, which goes when the application that mounted it quits, and a host still running from
  /// it would lose its own code. Started from the image, the host mounts it again for itself.
  public static func bundled(logDirectory: URL? = nil) -> ExecutableTerminalHostLauncher? {
    #if os(Linux)
      if let image = AppImage.current?.image {
        return ExecutableTerminalHostLauncher(
          executableURL: URL(fileURLWithPath: image), logDirectory: logDirectory)
      }
    #endif
    return Bundle.main.executableURL.map {
      ExecutableTerminalHostLauncher(executableURL: $0, logDirectory: logDirectory)
    }
  }

  public func launch(at location: TerminalHostLocation) throws {
    try location.prepare()
    var arguments = [TerminalHost.argument, location.directory.path]
    if let logDirectory {
      arguments += [TerminalHost.logDirectoryArgument, logDirectory.path]
    }
    #if os(Windows)
      arguments[1] = PseudoConsoleLauncher.nativePath(location.directory)
      if let logDirectory {
        arguments[3] = PseudoConsoleLauncher.nativePath(logDirectory)
      }
    #endif
    let processIdentifier = try DetachedProcess.spawn(
      executableURL: executableURL, arguments: arguments,
      environment: Self.environment(), disclaimsResponsibility: disclaimsResponsibility)
    HostReaper.reap(processIdentifier)
  }

  /// The host needs almost nothing of the application's environment: every agent it starts is
  /// given the one the application computed for it (`TerminalSpec.environment`).
  private static func environment() -> [String] {
    DetachedProcess.minimalEnvironment()
  }
}

/// Starts one of the application's own programs, detached from it: its own session and no
/// controlling terminal, so that nothing the application's death sends to its group reaches it,
/// standard streams on `/dev/null`, and — unless a test's sandbox refuses it — answering for itself
/// to TCC. The terminal host and the endpoint gateway (#107) are started this way.
///
/// On Linux the same, through `setsid` (#502). On Windows, outside the application's Job Object
/// when it is in one that allows it, with no console and in a process group of its own, so that
/// neither the job's end nor a console's `Ctrl+C` reaches it.
public enum DetachedProcess {
  #if os(Windows)
    public static func spawn(
      executableURL: URL, arguments: [String], environment: [String],
      disclaimsResponsibility: Bool = true
    ) throws -> pid_t {
      try WindowsDetachedProcess.spawn(
        path: PseudoConsoleLauncher.nativePath(executableURL), arguments: arguments,
        environment: environment)
    }
  #else
    public static func spawn(
      executableURL: URL, arguments: [String], environment: [String],
      disclaimsResponsibility: Bool = true
    ) throws -> pid_t {
      #if canImport(Darwin)
        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
      #else
        var fileActions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
      #endif
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }
      for descriptor in Int32(0)...Int32(2) {
        posix_spawn_file_actions_addopen(
          &fileActions, descriptor, "/dev/null", descriptor == 0 ? O_RDONLY : O_WRONLY, 0)
      }
      #if !canImport(Darwin)
        // What POSIX_SPAWN_CLOEXEC_DEFAULT does on the Mac: every other descriptor is closed.
        let closeResult = posix_spawn_file_actions_addclosefrom_np(&fileActions, 3)
        guard closeResult == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: closeResult) ?? .EIO)
        }
      #endif

      posix_spawnattr_init(&attributes)
      defer { posix_spawnattr_destroy(&attributes) }
      var defaultedSignals = sigset_t()
      sigfillset(&defaultedSignals)
      posix_spawnattr_setsigdefault(&attributes, &defaultedSignals)
      var unblockedSignals = sigset_t()
      sigemptyset(&unblockedSignals)
      posix_spawnattr_setsigmask(&attributes, &unblockedSignals)
      // A session of its own and no controlling terminal: nothing the application's death sends to
      // its group or its terminal reaches the child.
      #if canImport(Darwin)
        let flags =
          POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
          | POSIX_SPAWN_SETSIGMASK
      #else
        // glibc's POSIX_SPAWN_SETSID, declared for _GNU_SOURCE only, which the Glibc module is not.
        let setSession: Int32 = 0x80
        let flags = setSession | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
      #endif
      posix_spawnattr_setflags(&attributes, Int16(flags))
      #if canImport(Darwin)
        if disclaimsResponsibility {
          ResponsibilityDisclaimer.apply(to: &attributes)
        }
      #endif

      let path = executableURL.path
      var processIdentifier: pid_t = 0
      let result = withCStrings([path] + arguments) { argv in
        withCStrings(environment) { envp in
          posix_spawn(&processIdentifier, path, &fileActions, &attributes, argv, envp)
        }
      }
      guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
      return processIdentifier
    }
  #endif

  /// What a detached program of the application needs of its environment, and nothing more.
  public static func minimalEnvironment() -> [String] {
    #if os(Windows)
      // What any Windows program needs to find the system, its profile and its temporary folder.
      // Names are matched without regard to case, as Windows reads them.
      let kept: Set<String> = [
        "SYSTEMROOT", "SYSTEMDRIVE", "WINDIR", "TEMP", "TMP", "USERPROFILE", "USERNAME",
        "USERDOMAIN", "LOCALAPPDATA", "APPDATA", "PROGRAMDATA", "PROGRAMFILES", "PATH", "PATHEXT",
        "COMSPEC", "HOMEDRIVE", "HOMEPATH",
      ]
      return ProcessInfo.processInfo.environment
        .filter { kept.contains($0.key.uppercased()) }
        .map { "\($0.key)=\($0.value)" }
    #else
      let kept = ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "SHELL"]
      let current = ProcessInfo.processInfo.environment
      return kept.compactMap { key in current[key].map { "\(key)=\($0)" } }
    #endif
  }

  /// Collects the exit status of a detached child while the application is alive, so that it
  /// never lingers as a zombie under it.
  public static func reap(_ processIdentifier: pid_t) {
    HostReaper.reap(processIdentifier)
  }
}

#if canImport(Darwin)
  /// `responsibility_spawnattrs_setdisclaim`, looked up at run time.
  ///
  /// A process macOS holds responsible for a child answers for it to TCC. Left alone, the host
  /// would answer to the application — a pid that dies when the application quits, while the
  /// agents it hosts carry on reading the user's folders. Disclaimed, the host answers for itself,
  /// and it is the application's own signed binary: TCC sees Polyvibe either way, and the Full
  /// Disk Access granted to it goes on applying (ADR 0017). Private, and stable since macOS 10.14;
  /// looked up rather than linked, so a system without it spawns the host as before instead of
  /// failing.
  enum ResponsibilityDisclaimer {
    private typealias Function =
      @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) ->
      Int32

    static func apply(to attributes: inout posix_spawnattr_t?) {
      guard
        let symbol = dlsym(
          UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
      else { return }
      let function = unsafeBitCast(symbol, to: Function.self)
      _ = function(&attributes, 1)
    }
  }

  /// Collects the host's exit status while the application that spawned it is still alive, so it
  /// never lingers as a zombie under it.
  private enum HostReaper {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sources: [pid_t: any DispatchSourceProcess] = [:]

    static func reap(_ processIdentifier: pid_t) {
      let source = DispatchSource.makeProcessSource(
        identifier: processIdentifier, eventMask: .exit, queue: .global(qos: .utility))
      source.setEventHandler {
        var status: Int32 = 0
        waitpid(processIdentifier, &status, WNOHANG)
        lock.withLock {
          sources[processIdentifier]?.cancel()
          sources[processIdentifier] = nil
        }
      }
      lock.withLock { sources[processIdentifier] = source }
      source.resume()
      // A host that ended before the source was watching raises no event at all.
      var status: Int32 = 0
      guard waitpid(processIdentifier, &status, WNOHANG) == processIdentifier else { return }
      lock.withLock {
        sources[processIdentifier]?.cancel()
        sources[processIdentifier] = nil
      }
    }
  }
#elseif os(Linux)
  /// Collects the host's exit status while the application that spawned it is still alive. Linux's
  /// libdispatch has no process source: a thread waits for it, as a session waits for its child
  /// (#501).
  private enum HostReaper {
    static func reap(_ processIdentifier: pid_t) {
      Thread.detachNewThread {
        var status: Int32 = 0
        while waitpid(processIdentifier, &status, 0) < 0, errno == EINTR {}
      }
    }
  }
#else
  /// Windows keeps no zombie: `WindowsDetachedProcess` let go of the host's handle as soon as it
  /// was started.
  private enum HostReaper {
    static func reap(_ processIdentifier: pid_t) {
      // Nothing to collect.
    }
  }
#endif

#if !os(Windows)
  func withCStrings<Result>(
    _ strings: [String],
    _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Result
  ) -> Result {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    pointers.append(nil)
    defer {
      for pointer in pointers {
        free(pointer)
      }
    }
    return pointers.withUnsafeMutableBufferPointer { buffer in
      // Never empty: it holds at least its closing nil.
      guard let base = buffer.baseAddress else { preconditionFailure("an empty argument vector") }
      return body(base)
    }
  }
#endif

/// Removes a file, if it is there.
func removeFile(_ path: String) {
  #if os(Windows)
    try? FileManager.default.removeItem(atPath: path)
  #else
    unlink(path)
  #endif
}
