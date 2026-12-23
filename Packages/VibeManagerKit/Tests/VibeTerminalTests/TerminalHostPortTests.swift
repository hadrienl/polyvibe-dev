#if !canImport(Darwin)
  import Foundation
  import Testing
  import VibeApplication
  import VibeDomain

  @testable import VibeTerminal

  #if canImport(Glibc)
    import Glibc
  #elseif os(Windows)
    import WinSDK
  #endif

  // The terminal host on Windows and Linux (#502), against the criteria of its ticket: agents that
  // outlive their application and come back with their history, a host nobody else may reach — not
  // another user, not another executable —, its crash said, and on Linux the AppImage of the next
  // version taking it back. The Mac's own suites (TerminalHostTests) run on Linux as well.

  /// What a test needs to run a host of its own, from the fixture.
  enum PortedHost {
    static let launchTimeout: Duration = .seconds(30)

    static func temporaryLocation(_ prefix: String = "vmp") -> TerminalHostLocation {
      TerminalHostLocation(
        directory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
          .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true))
    }

    static func application(
      _ location: TerminalHostLocation, launcher: (any TerminalHostLaunching)?,
      verifier: any TerminalHostPeerVerifier = SameUserPeerVerifier(),
      diagnostics: Diagnostics = .disabled
    ) -> HostedTerminalSupervisor {
      HostedTerminalSupervisor(
        configuration: HostedTerminalSupervisor.Configuration(
          location: location, launcher: launcher, verifier: verifier,
          launchTimeout: launchTimeout, replyTimeout: .seconds(30), diagnostics: diagnostics))
    }

    /// Starts the fixture as the host of `location`, detached as the application starts it, and
    /// waits until it listens.
    static func start(
      _ fixture: URL, at location: TerminalHostLocation, verifyingExecutable: Bool,
      environment: [String: String] = [:], idleGraceSeconds: Int = 10
    ) async throws {
      try location.prepare()
      // Left to idle for a while: a test reaches it several times, from clients it refuses too.
      var arguments = [
        TerminalHost.argument, nativePath(location.directory), "--idle-grace-seconds",
        String(idleGraceSeconds),
      ]
      if verifyingExecutable { arguments.append("--verify-executable") }
      let variables =
        DetachedProcess.minimalEnvironment() + environment.map { "\($0.key)=\($0.value)" }
      _ = try DetachedProcess.spawn(
        executableURL: fixture, arguments: arguments, environment: variables)
      try #require(await eventually(timeout: .seconds(30)) { location.isListening })
    }

    /// Runs the fixture as a client of the host of `location`, as an application would reach it,
    /// and says what it found: `connected <sessions>`, `absent`, `unavailable` or `refused`.
    static func probe(
      _ fixture: URL, at location: TerminalHostLocation, verifyingExecutable: Bool,
      environment: [String: String] = [:], asUser user: String? = nil
    ) throws -> String {
      var arguments = ["--probe", nativePath(location.directory)]
      if verifyingExecutable { arguments.append("--verify-executable") }
      let process = Process()
      if let user {
        // Root only: the probe runs as that user, nothing else of the test's identity kept.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/setpriv")
        let (uid, gid) = try #require(account(user))
        process.arguments =
          ["--reuid=\(uid)", "--regid=\(gid)", "--clear-groups", "--", fixture.path] + arguments
      } else {
        process.executableURL = fixture
        process.arguments = arguments
      }
      var variables = ProcessInfo.processInfo.environment
      for (key, value) in environment { variables[key] = value }
      process.environment = variables
      let output = Pipe()
      process.standardOutput = output
      try process.run()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nativePath(_ url: URL) -> String {
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    #if os(Linux)
      /// The user and group numbers of `name`, from the system's account database.
      static func account(_ name: String) -> (uid_t, gid_t)? {
        guard let entry = getpwnam(name) else { return nil }
        return (entry.pointee.pw_uid, entry.pointee.pw_gid)
      }
    #else
      static func account(_ name: String) -> (Int32, Int32)? { nil }
    #endif

    /// An agent that says `before`, waits for a line, then says `after` and ends.
    static func waitingAgent() -> TerminalSpec {
      #if os(Windows)
        TerminalTestSupport.powerShellSpec(
          "Write-Output 'before'; $null = Read-Host; Write-Output 'after'")
      #else
        TerminalTestSupport.spec(script: "printf 'before\\n'; read go; printf 'after\\n'")
      #endif
    }

    /// An agent that never ends by itself.
    static func endlessAgent() -> TerminalSpec {
      #if os(Windows)
        TerminalTestSupport.powerShellSpec("while ($true) { Start-Sleep -Milliseconds 100 }")
      #else
        TerminalTestSupport.spec(script: "trap '' HUP\nwhile :; do sleep 0.1; done")
      #endif
    }

    /// The other user the CI made for these tests, and on Windows its password. Absent on a
    /// developer's machine, where those tests say so and check nothing; required in CI.
    static var otherUser: (name: String, password: String?)? {
      let environment = ProcessInfo.processInfo.environment
      guard let name = environment["VIBE_TEST_OTHER_USER"], !name.isEmpty else { return nil }
      return (name, environment["VIBE_TEST_OTHER_PASSWORD"])
    }

    static var isContinuousIntegration: Bool {
      ProcessInfo.processInfo.environment["CI"] != nil
    }
  }

  @Suite("The terminal host on Windows and Linux (#502)", .timeLimit(.minutes(3)))
  struct TerminalHostPortTests {
    @Test("Closed and reopened, the application finds its agent running, and its history")
    func agentOutlivesTheApplication() async throws {
      let location = PortedHost.temporaryLocation()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      let launcher = ExecutableTerminalHostLauncher(executableURL: try hostFixtureURL())
      let id = TerminalID()

      let application = PortedHost.application(location, launcher: launcher)
      let session = try await application.start(PortedHost.waitingAgent(), for: id)
      try #require(session is HostedTerminalSession)
      #expect(await Transcript.follow(session).waitFor("before"))
      guard case .running(let agent) = await session.state() else {
        Issue.record("The agent did not start")
        return
      }
      // The application quits, leaving it running.
      await application.relinquish(keepRunning: true)
      #expect(isProcessAlive(agent))

      let reopened = PortedHost.application(location, launcher: nil)
      guard case .connected(_, let sessions) = await reopened.reconnect() else {
        Issue.record("The host did not outlive its application")
        return
      }
      #expect(sessions.map(\.id) == [id])
      let adopted = try #require(await reopened.session(for: id))
      #expect(String(decoding: await adopted.history().bytes, as: UTF8.self).contains("before"))
      let transcript = await Transcript.follow(adopted)
      await adopted.write("go\r")
      #expect(await transcript.waitFor("after"))
      #expect(await transcript.waitForEnd())
      await reopened.relinquish(keepRunning: false)
      #expect(await eventually(timeout: .seconds(20)) { !location.isListening })
    }

    @Test("A host that crashes under the application is said to have stopped its agents")
    func hostCrashIsSaid() async throws {
      let location = PortedHost.temporaryLocation()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      let launcher = ExecutableTerminalHostLauncher(executableURL: try hostFixtureURL())
      let log = RecordingDiagnosticLog()
      let application = PortedHost.application(
        location, launcher: launcher, diagnostics: Diagnostics(log: log, pseudonym: .ephemeral()))
      let session = try await application.start(PortedHost.endlessAgent(), for: TerminalID())
      try #require(session is HostedTerminalSession)
      guard case .running(let agent) = await session.state() else {
        Issue.record("The agent did not start")
        return
      }
      let host = try #require(await application.hostIdentity())

      #expect(killFromOutside(host.processIdentifier))

      // What the interface reads to say so, and offer to start it again.
      let saidStopped = await eventually(timeout: .seconds(20)) {
        await session.state() == .failed(.hostStopped)
      }
      let state = await session.state()
      #expect(
        saidStopped,
        "The session ended as \(state); the agent's stop: \(log.events(named: "host.agentStopped"))"
      )
      #expect(await eventually(timeout: .seconds(20)) { !isProcessAlive(agent) })
      #expect(!log.events(named: "host.connectionLost").isEmpty)
      await application.relinquish(keepRunning: false)
    }

    @Test("A host that does not run this application's executable is refused")
    func foreignHostIsRefused() async throws {
      let location = PortedHost.temporaryLocation()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      let fixture = try hostFixtureURL()
      try await PortedHost.start(fixture, at: location, verifyingExecutable: false)

      // The test's executable is not the fixture: to it, the fixture is a foreign program that
      // took the host's place.
      let application = PortedHost.application(
        location, launcher: nil, verifier: ExecutablePeerVerifier())
      guard case .refused = await application.reconnect() else {
        Issue.record("A host running another executable was not refused")
        return
      }
      // The same host, reached from its own executable, is accepted.
      #expect(
        try PortedHost.probe(fixture, at: location, verifyingExecutable: true) == "connected 0")
      await PortedHost.application(location, launcher: nil).relinquish(keepRunning: false)
    }

    @Test("A client that does not run the host's executable is refused, and the host's own is not")
    func foreignClientIsRefused() async throws {
      let location = PortedHost.temporaryLocation()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      let fixture = try hostFixtureURL()
      try await PortedHost.start(fixture, at: location, verifyingExecutable: true)

      let foreign = PortedHost.application(location, launcher: nil)
      if case .connected = await foreign.reconnect() {
        Issue.record("A client running another executable was served")
      }
      await foreign.relinquish(keepRunning: false)
      #expect(
        try PortedHost.probe(fixture, at: location, verifyingExecutable: true) == "connected 0")
    }

    @Test("Another user of the machine cannot reach the host")
    func otherUserIsRefused() async throws {
      guard let other = PortedHost.otherUser else {
        if PortedHost.isContinuousIntegration {
          Issue.record("VIBE_TEST_OTHER_USER must name a user the CI made for this test")
        }
        return
      }
      #if os(Windows)
        let host = try InProcessTerminalHost(verifier: ExecutablePeerVerifier())
        defer { Task { await host.shutDown() } }
        let password = try #require(other.password)
        let name = try #require(host.location.pipeName)
        let error = WindowsImpersonation.openPipe(name, as: other.name, password: password)
        #expect(error == DWORD(ERROR_ACCESS_DENIED))
        // The same pipe, opened by its own user, is reached.
        let mine = try #require(NamedPipe.connect(to: name))
        CloseHandle(mine)
      #else
        try #require(getuid() == 0, "Running as another user takes root")
        let fixture = try worldReadableCopy(of: hostFixtureURL())
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }

        // The host as the application starts it, in its private folder: another user cannot even
        // reach its socket.
        let location = PortedHost.temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.directory) }
        try await PortedHost.start(fixture, at: location, verifyingExecutable: false)
        #expect(
          try PortedHost.probe(
            fixture, at: location, verifyingExecutable: false, asUser: other.name) == "absent")
        await PortedHost.application(location, launcher: nil).relinquish(keepRunning: false)

        // A socket another user can reach — its folder and itself opened to everyone — is still
        // refused to them, by the kernel's word on who connected (`SO_PEERCRED`): by the host, and
        // by their client too, which finds the host run by another user.
        let log = RecordingDiagnosticLog()
        let open = try InProcessTerminalHost(
          verifier: ExecutablePeerVerifier(expected: ExecutableIdentity(path: fixture.path)),
          diagnostics: Diagnostics(log: log, pseudonym: .ephemeral()))
        chmod(open.location.directory.path, 0o755)
        chmod(open.location.socketPath, 0o666)
        let answer = try PortedHost.probe(
          fixture, at: open.location, verifyingExecutable: false, asUser: other.name)
        #expect(answer == "refused", "The probe found: \(answer)")
        #expect(await eventually { !log.events(named: "host.peerRefused").isEmpty })
        await open.shutDown()
      #endif
    }

    @Test("Another user of the machine cannot reach the agents' tools (#507)")
    func otherUserIsRefusedTheTools() async throws {
      guard let other = PortedHost.otherUser else {
        if PortedHost.isContinuousIntegration {
          Issue.record("VIBE_TEST_OTHER_USER must name a user the CI made for this test")
        }
        return
      }
      let location = PortedHost.temporaryLocation()
      defer { try? FileManager.default.removeItem(at: location.directory) }
      let peers = ToolPeers()
      #if os(Windows)
        let address = try #require(location.toolChannelAddress())
        let listener = try ToolChannelListener(address: address)
        defer { listener.stop() }
        listener.start { peers.admit($0) }
        let password = try #require(other.password)
        let error = WindowsImpersonation.openPipe(address, as: other.name, password: password)
        #expect(error == DWORD(ERROR_ACCESS_DENIED))
        #expect(peers.seen.isEmpty)
        let mine = try #require(ToolChannelConnection.connect(to: address))
        #expect(await eventually { peers.seen == [Int32(GetCurrentProcessId())] })
        mine.close()
      #else
        try #require(getuid() == 0, "Running as another user takes root")
        let fixture = try worldReadableCopy(of: hostFixtureURL())
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        try location.prepare()
        // Where the fixture looks, opened to everyone: the kernel's word alone is left.
        let listener = try ToolChannelListener(address: location.socketPath)
        defer { listener.stop() }
        listener.start { peers.admit($0) }
        chmod(location.directory.path, 0o755)
        chmod(location.socketPath, 0o666)
        _ = try PortedHost.probe(
          fixture, at: location, verifyingExecutable: false, asUser: other.name)
        #expect(await eventually { peers.seen == [nil] })
        let mine = try #require(ToolChannelConnection.connect(to: location.socketPath))
        #expect(await eventually { peers.seen == [nil, getpid()] })
        mine.close()
      #endif
    }

    /// Whom the channel takes each connection for: `nil` is nobody it answers.
    private final class ToolPeers: @unchecked Sendable {
      private let lock = NSLock()
      private var processes: [Int32?] = []
      var seen: [Int32?] { lock.withLock { processes } }

      func admit(_ connection: ToolChannelConnection) {
        let process = connection.ownPeerProcessIdentifier()
        lock.withLock { processes.append(process) }
        if process == nil { connection.close() }
      }
    }

    #if os(Linux)
      /// The fixture where another user may run it: the build's folder may be closed to them.
      private func worldReadableCopy(of fixture: URL) throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/vmx-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chmod(folder.path, 0o755)
        let copy = folder.appendingPathComponent("VibeTerminalHostFixture")
        try TerminalTestSupport.copyExecutable(from: fixture, to: copy)
        chmod(copy.path, 0o755)
        return copy
      }
    #endif
  }

  #if os(Windows)
    @Suite("The terminal host on Windows, installed over (#513)", .timeLimit(.minutes(3)))
    struct WindowsReplacedHostTests {
      @Test("The version installed over a host still running takes it back")
      func replacedHostIsTakenBack() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
          .appendingPathComponent("vmr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Host.exe")
        try TerminalTestSupport.copyExecutable(from: try hostFixtureURL(), to: program)
        let location = PortedHost.temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.directory) }
        let clock = ContinuousClock()
        let began = clock.now
        // It holds no agent, unlike the one an update leaves, and would leave before a slow machine
        // has started the new file.
        try await PortedHost.start(
          program, at: location, verifyingExecutable: true, idleGraceSeconds: 90)
        let listening = clock.now

        // As the installer does: the file that runs renamed, the new one under its name.
        try FileManager.default.moveItem(
          at: program, to: folder.appendingPathComponent("Host.exe.1.replaced"))
        try TerminalTestSupport.copyExecutable(from: try hostFixtureURL(), to: program)
        let replaced = clock.now
        let answer = try PortedHost.probe(program, at: location, verifyingExecutable: true)
        // What it takes to tell a refusal from a host that had left, idle (#846).
        #expect(
          answer == "connected 0",
          """
          The probe answered "\(answer)"; the host started in \(listening - began), was replaced in \
          \(replaced - listening), the probe took \(clock.now - replaced), and the host is \
          \(location.isListening ? "still there" : "gone").
          """)
        await PortedHost.application(location, launcher: nil).relinquish(keepRunning: false)
      }

      @Test("Only the installer's own suffix is another name of the program")
      func replacedNames() {
        let program = ExecutableIdentity(path: #"C:\Apps\Polyvibe.exe"#)
        #expect(ExecutableIdentity(path: #"c:\apps\polyvibe.exe.12.replaced"#) == program)
        for suffix in [".replaced", "..replaced", ".a.replaced"] {
          #expect(ExecutableIdentity(path: #"c:\apps\polyvibe.exe"# + suffix) != program)
        }
        #expect(ExecutableIdentity(path: #"c:\other\polyvibe.exe.1.replaced"#) != program)
      }
    }
  #endif

  #if os(Linux)
    @Suite("The terminal host on Linux (#502)", .timeLimit(.minutes(3)))
    struct LinuxTerminalHostTests {
      @Test("The next version, from another AppImage, takes back the host the last one left")
      func anotherAppImageTakesTheHostBack() async throws {
        // Two AppImages mounted as the runtime mounts them, each at a folder of its own named in
        // `APPDIR`. Not a real AppImage: what the verifier reads of one.
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("vma-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func mount(_ name: String, executable: String = "VibeTerminalHostFixture") throws -> URL {
          let mountPoint = root.appendingPathComponent(".mount_\(name)", isDirectory: true)
          let binaries = mountPoint.appendingPathComponent("usr/bin", isDirectory: true)
          try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
          try TerminalTestSupport.copyExecutable(
            from: try hostFixtureURL(), to: binaries.appendingPathComponent(executable))
          return mountPoint
        }
        let previous = try mount("Polyvibe1")
        let next = try mount("Polyvibe2")
        let foreign = try mount("Other", executable: "other")
        func environment(_ mountPoint: URL) -> [String: String] {
          ["APPDIR": mountPoint.path, "APPIMAGE": mountPoint.path + ".AppImage"]
        }
        let location = PortedHost.temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.directory) }
        try await PortedHost.start(
          previous.appendingPathComponent("usr/bin/VibeTerminalHostFixture"), at: location,
          verifyingExecutable: true, environment: environment(previous))

        let nextBinary = next.appendingPathComponent("usr/bin/VibeTerminalHostFixture")
        #expect(
          try PortedHost.probe(
            nextBinary, at: location, verifyingExecutable: true, environment: environment(next))
            == "connected 0")
        // Another program inside an image, and the same file outside any image, are not it.
        let other = foreign.appendingPathComponent("usr/bin/other")
        #expect(
          try PortedHost.probe(
            other, at: location, verifyingExecutable: true, environment: environment(foreign))
            == "refused")
        #expect(
          try PortedHost.probe(nextBinary, at: location, verifyingExecutable: true)
            == "refused")
        await PortedHost.application(location, launcher: nil).relinquish(keepRunning: false)
      }

      @Test("An AppImage's file is known by its path inside the image")
      func appImageIdentity() {
        let inside = ExecutableIdentity.make(
          executable: "/tmp/.mount_PolyviXyz/usr/bin/Polyvibe",
          applicationDirectory: "/tmp/.mount_PolyviXyz")
        #expect(inside == ExecutableIdentity(path: "usr/bin/Polyvibe", isInsideAppImage: true))
        let outside = ExecutableIdentity.make(
          executable: "/opt/Polyvibe/Polyvibe", applicationDirectory: "/tmp/.mount_PolyviXyz")
        #expect(outside == ExecutableIdentity(path: "/opt/Polyvibe/Polyvibe"))
        #expect(
          ExecutableIdentity.make(executable: "/opt/Polyvibe/Polyvibe", applicationDirectory: nil)
            != inside)
        let environment = Data("PATH=/bin\u{0}APPDIR=/tmp/.mount_A\u{0}HOME=/root\u{0}".utf8)
        #expect(ExecutableIdentity.variable("APPDIR", in: environment) == "/tmp/.mount_A")
        #expect(ExecutableIdentity.variable("APPIMAGE", in: environment) == nil)
      }

      @Test("The AppImage of another application, inherited from its terminal, is not ours")
      func inheritedAppImage() {
        let environment = ["APPIMAGE": "/apps/Editor.AppImage", "APPDIR": "/tmp/.mount_Editor"]
        let ours = AppImage.make(
          environment: environment, executable: "/tmp/.mount_Editor/usr/bin/Polyvibe")
        #expect(ours?.image == "/apps/Editor.AppImage")
        for elsewhere in ["/home/me/polyvibe/Polyvibe", "/tmp/.mount_Editor2/usr/bin/Polyvibe"] {
          #expect(AppImage.make(environment: environment, executable: elsewhere) == nil)
        }
        #expect(AppImage.make(environment: [:], executable: "/usr/bin/Polyvibe") == nil)
      }

      @Test("A process is known by when it started, which its number alone does not tell")
      func startTime() throws {
        let mine = try #require(ExecutablePeerVerifier.startTime(of: getpid()))
        #expect(ExecutablePeerVerifier.startTime(of: getpid()) == mine)
        #expect(try #require(ExecutablePeerVerifier.startTime(of: 1)) <= mine)
        #expect(ExecutablePeerVerifier.startTime(of: Int32.max) == nil)
      }

      @Test("The host leads a session of its own, out of reach of the application's")
      func hostIsDetached() async throws {
        let location = PortedHost.temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.directory) }
        let application = PortedHost.application(
          location, launcher: ExecutableTerminalHostLauncher(executableURL: try hostFixtureURL()))
        _ = try await application.start(PortedHost.endlessAgent(), for: TerminalID())
        let host = try #require(await application.hostIdentity())
        let stat = try String(
          contentsOfFile: "/proc/\(host.processIdentifier)/stat", encoding: .utf8)
        // After the command's closing parenthesis: state, parent, group, session.
        let fields = stat[stat.lastIndex(of: ")")!...].split(separator: " ")
        #expect(Int32(fields[4]) == host.processIdentifier)
        #expect(Int32(fields[3]) == host.processIdentifier)
        #expect(Int32(fields[4]) != getsid(0))
        await application.relinquish(keepRunning: false)
      }

      @Test("The runtime folder is the user's runtime directory, and kept private")
      func runtimeFolder() throws {
        let location = TerminalHostLocation(dataDirectory: URL(fileURLWithPath: "/data/one"))
        let root = TerminalHostLocation.runtimeRoot.path
        if let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"] {
          #expect(root == runtime + "/vibe-manager")
        } else {
          #expect(root == "/tmp/vibe-manager-\(getuid())")
        }
        #expect(location.directory.deletingLastPathComponent().path == root)
        #expect(location.socketPath.utf8.count <= UnixSocket.maximumPathLength)

        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
          .appendingPathComponent("vmr-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        chmod(folder.path, 0o755)
        try TerminalHostLocation(directory: folder).prepare()
        var status = stat()
        #expect(lstat(folder.path, &status) == 0)
        #expect(status.st_mode & 0o777 == 0o700)
      }
    }
  #endif

  #if os(Windows)
    @Suite("The terminal host on Windows (#502)", .timeLimit(.minutes(3)))
    struct WindowsTerminalHostTests {
      @Test("The pipe's access list admits the current user alone")
      func pipeAdmitsTheUserAlone() throws {
        let host = try InProcessTerminalHost()
        defer { Task { await host.shutDown() } }
        let name = try #require(host.location.pipeName)
        #expect(name.hasPrefix(#"\\.\pipe\vibe-manager-S-1-"#))
        let user = try #require(WindowsAccount.currentUserSID())

        // `READ_CONTROL`, to read the access list back.
        let handle = try #require(
          name.withCString(encodedAs: UTF16.self) { name in
            CreateFileW(
              name, DWORD(GENERIC_READ) | 0x0002_0000, 0, nil, DWORD(OPEN_EXISTING), 0, nil)
          })
        try #require(handle != INVALID_HANDLE_VALUE)
        defer { CloseHandle(handle) }
        var list: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = GetSecurityInfo(
          handle, SE_KERNEL_OBJECT, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION), nil, nil,
          &list, nil, &descriptor)
        defer { if let descriptor { LocalFree(descriptor) } }
        try #require(status == DWORD(ERROR_SUCCESS))
        let entries = try #require(list)
        #expect(entries.pointee.AceCount == 1)
        var entry: LPVOID?
        try #require(GetAce(entries, 0, &entry))
        let ace = try #require(entry)
        let header = ace.assumingMemoryBound(to: ACE_HEADER.self).pointee
        #expect(header.AceType == BYTE(ACCESS_ALLOWED_ACE_TYPE))
        let sid = ace.advanced(by: MemoryLayout<ACE_HEADER>.size + MemoryLayout<ACCESS_MASK>.size)
        #expect(
          user.withUnsafeBytes { mine in
            EqualSid(sid, UnsafeMutableRawPointer(mutating: mine.baseAddress))
          })
        // The client's own check of the same: owned by the user, admitting them alone.
        #expect(NamedPipe.isTheUsersAlone(handle))
      }

      @Test("A pipe not made for the user alone is not trusted, whoever serves it")
      func pipeOpenToOthersIsNotTrusted() throws {
        let name = #"\\.\pipe\vibe-manager-test-"# + UUID().uuidString
        // The system's default security: not the user's alone.
        let server = try #require(
          name.withCString(encodedAs: UTF16.self) { name in
            CreateNamedPipeW(name, 0x0000_0003, 0, 1, 4096, 4096, 0, nil)
          })
        try #require(server != INVALID_HANDLE_VALUE)
        defer { CloseHandle(server) }
        let client = try #require(NamedPipe.connect(to: name))
        defer { CloseHandle(client) }
        #expect(!NamedPipe.isTheUsersAlone(client))
        #expect(NamedPipe.peer(of: client) == nil)
      }

      @Test("Each folder draws its pipe's name once, and keeps it")
      func pipeNameIsDrawnOnce() throws {
        let first = PortedHost.temporaryLocation()
        let second = PortedHost.temporaryLocation()
        defer {
          try? FileManager.default.removeItem(at: first.directory)
          try? FileManager.default.removeItem(at: second.directory)
        }
        #expect(first.pipeName == nil)
        try first.prepare()
        try second.prepare()
        let name = try #require(first.pipeName)
        try first.prepare()
        #expect(first.pipeName == name)
        #expect(TerminalHostLocation(directory: first.directory).pipeName == name)
        #expect(second.pipeName != name)
      }

      @Test("A second host cannot take a pipe name already in use")
      func pipeNameIsNotTakenTwice() throws {
        let host = try InProcessTerminalHost()
        defer { Task { await host.shutDown() } }
        let name = try #require(host.location.pipeName)
        #expect(throws: (any Error).self) { try NamedPipeListener(name: name) }
      }

      @Test("The host leaves the application's job when the job allows it")
      func hostLeavesTheJob() async throws {
        let location = PortedHost.temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.directory) }
        let application = PortedHost.application(
          location, launcher: ExecutableTerminalHostLauncher(executableURL: try hostFixtureURL()))
        _ = try await application.start(PortedHost.endlessAgent(), for: TerminalID())
        let host = try #require(await application.hostIdentity())
        defer { Task { await application.relinquish(keepRunning: false) } }

        var testInJob: WindowsBool = false
        try #require(IsProcessInJob(GetCurrentProcess(), nil, &testInJob))
        let process = try #require(
          OpenProcess(
            DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false,
            DWORD(bitPattern: host.processIdentifier)))
        defer { CloseHandle(process) }
        var hostInJob: WindowsBool = false
        try #require(IsProcessInJob(process, nil, &hostInJob))
        guard testInJob.boolValue else {
          // Nothing to leave: the host is in no job either.
          #expect(!hostInJob.boolValue)
          return
        }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        try #require(
          QueryInformationJobObject(
            nil, JobObjectExtendedLimitInformation, &limits,
            DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size), nil))
        // `JOB_OBJECT_LIMIT_BREAKAWAY_OK`: a job that does not allow it keeps the host, as the
        // best that can be done, and says nothing here.
        if limits.BasicLimitInformation.LimitFlags & 0x0000_0800 != 0 {
          #expect(!hostInJob.boolValue)
        }
      }
    }

    /// Opening a pipe as another user, by impersonating them on this thread for the time of it.
    enum WindowsImpersonation {
      /// The error Windows gave, or 0 when the pipe opened.
      static func openPipe(_ pipe: String, as user: String, password: String) -> DWORD {
        var token: HANDLE?
        // Interactive first, then network, then batch: whichever right the CI's account has.
        for logonType: DWORD in [2, 3, 4] where token == nil {
          _ = user.withCString(encodedAs: UTF16.self) { user in
            ".".withCString(encodedAs: UTF16.self) { domain in
              password.withCString(encodedAs: UTF16.self) { password in
                LogonUserW(user, domain, password, logonType, 0, &token)
              }
            }
          }
        }
        guard let token else { return GetLastError() }
        defer { CloseHandle(token) }
        guard ImpersonateLoggedOnUser(token) else { return GetLastError() }
        defer { RevertToSelf() }
        let handle = pipe.withCString(encodedAs: UTF16.self) { pipe in
          CreateFileW(
            pipe, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return GetLastError() }
        CloseHandle(handle)
        return 0
      }
    }
  #endif
#endif
