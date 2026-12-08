import Foundation
import Testing
import VibeApplication

@testable import VibeGit

#if os(Linux)
  import Glibc
#endif

/// The system's observer of each platform, held to what FSEvents does on the Mac (#486): FSEvents
/// on the Mac, `ReadDirectoryChangesW` on Windows, inotify on Linux, through the same tests.
/// One at a time: the bound of two seconds is the observer's, not that of a runner busy with
/// other suites' watches.
@Suite("Watching folders for changes", .serialized)
struct FileChangeObserverTests {
  private let manager = FileManager.default

  @Test("A file created, modified and deleted in a subfolder is seen within 2 s, despite accents")
  func subfolderWithinTwoSeconds() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let root = sandbox.path("dépôt à tester")
    let folder = root + "/sous dossier"
    try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let log = SignalLog(FileChangeObservers.native().signals(for: [root]))
    defer { log.stop() }
    await log.waitUntilWatching(root)

    let file = folder + "/note d’été.txt"
    let steps: [(String, () throws -> Void)] = [
      ("creating", { try Data("one\n".utf8).write(to: URL(fileURLWithPath: file)) }),
      ("modifying", { try Data("two, longer\n".utf8).write(to: URL(fileURLWithPath: file)) }),
      ("deleting", { try FileManager.default.removeItem(atPath: file) }),
    ]
    for (what, step) in steps {
      let start = ContinuousClock.now
      try step()
      // Waited for, never slept on, and from the moment the file system is done: what the
      // criterion of #486 bounds is the observer's delay, not the time an antivirus holds a
      // write, nor a runner frozen meanwhile, which the wait does not count (#490).
      let elapsed = await waited(until: "\(what) the file is seen") {
        log.mentions(file, since: start)
      }
      #expect(elapsed.map { $0 < .seconds(2) } == true, "\(what) the file took \(elapsed as Any)")
    }
  }

  @Test("A folder made, or moved in, after the watch began is watched too")
  func newFolders() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let root = sandbox.path("watched")
    try manager.createDirectory(atPath: root, withIntermediateDirectories: true)
    let log = SignalLog(FileChangeObservers.native().signals(for: [root]))
    defer { log.stop() }
    await log.waitUntilWatching(root)

    let made = root + "/made/deeper"
    try manager.createDirectory(atPath: made, withIntermediateDirectories: true)
    await waitUntil("the new folder is seen") { log.mentions(made, since: nil) }
    let inside = made + "/file.txt"
    var start = ContinuousClock.now
    try Data("x\n".utf8).write(to: URL(fileURLWithPath: inside))
    await waitUntil("a file in the new folder is seen") { log.mentions(inside, since: start) }

    let outside = sandbox.path("outside", "nested")
    try manager.createDirectory(atPath: outside, withIntermediateDirectories: true)
    try Data("x\n".utf8).write(to: URL(fileURLWithPath: outside + "/old.txt"))
    start = ContinuousClock.now
    try manager.moveItem(atPath: sandbox.path("outside"), toPath: root + "/moved")
    await waitUntil("the folder moved in is seen") { log.mentions(root + "/moved", since: start) }
    let movedFile = root + "/moved/nested/new.txt"
    start = ContinuousClock.now
    try Data("x\n".utf8).write(to: URL(fileURLWithPath: movedFile))
    await waitUntil("a file in the folder moved in is seen") {
      log.mentions(movedFile, since: start)
    }
  }

  @Test("A watched folder that is deleted is said to have changed")
  func rootDeleted() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let root = sandbox.path("going")
    try manager.createDirectory(atPath: root + "/inside", withIntermediateDirectories: true)
    let log = SignalLog(FileChangeObservers.native().signals(for: [root]))
    defer { log.stop() }
    await log.waitUntilWatching(root)

    let start = ContinuousClock.now
    try manager.removeItem(atPath: root)
    await waitUntil("the root is said to have changed") { log.rootChanged(root, since: start) }
  }

  #if !os(macOS)
    @Test("A watched folder that comes back is watched again")
    func rootBack() async throws {
      let sandbox = try Sandbox()
      defer { sandbox.remove() }
      let root = sandbox.path("coming back")
      try manager.createDirectory(atPath: root, withIntermediateDirectories: true)
      let log = SignalLog(FileChangeObservers.native().signals(for: [root]))
      defer { log.stop() }
      await log.waitUntilWatching(root)

      var start = ContinuousClock.now
      try manager.removeItem(atPath: root)
      await waitUntil("the root is said gone") { log.rootChanged(root, since: start) }
      start = ContinuousClock.now
      try manager.createDirectory(atPath: root, withIntermediateDirectories: true)
      await waitUntil("the root is said back") { log.rootChanged(root, since: start) }
      let file = root + "/again.txt"
      start = ContinuousClock.now
      try Data("x\n".utf8).write(to: URL(fileURLWithPath: file))
      await waitUntil("a file in the root back is seen") { log.mentions(file, since: start) }
    }
  #endif

  #if os(Linux)
    @Test("Out of inotify watches from the start, it looks every two seconds, and says so")
    func watchLimitAtStart() async throws {
      let sandbox = try Sandbox()
      defer { sandbox.remove() }
      let root = sandbox.path("big")
      let deep = root + "/a/b/c"
      try manager.createDirectory(atPath: deep, withIntermediateDirectories: true)
      let diagnostics = RecordingDiagnosticLog()
      let observer = InotifyFileChangeObserver(
        latency: 0.3, diagnostics: diagnostics, watchLimit: 2)
      let log = SignalLog(observer.signals(for: [root]))
      defer { log.stop() }

      await waitUntil("the fallback is logged") {
        !diagnostics.events(named: "watch.pollingFallback").isEmpty
      }
      let event = diagnostics.events(named: "watch.pollingFallback").first
      #expect(event?.value(of: "errno") == .code(ENOSPC))
      #expect(event?.level == .notice)
      await waitUntil("everything is to be read again") { log.contains(.mustRescan) }

      let file = deep + "/new.txt"
      for (what, step): (String, () throws -> Void) in [
        ("creating", { try Data("one\n".utf8).write(to: URL(fileURLWithPath: file)) }),
        ("modifying", { try Data("two, longer\n".utf8).write(to: URL(fileURLWithPath: file)) }),
        ("deleting", { try FileManager.default.removeItem(atPath: file) }),
      ] {
        let start = ContinuousClock.now
        try step()
        await waitUntil("\(what) is seen by looking") { log.mentions(file, since: start) }
      }
      let start = ContinuousClock.now
      try manager.removeItem(atPath: root)
      await waitUntil("the root is said gone") { log.rootChanged(root, since: start) }
    }

    @Test("Out of inotify watches on a folder made later, it falls back without losing it")
    func watchLimitLater() async throws {
      let sandbox = try Sandbox()
      defer { sandbox.remove() }
      let root = sandbox.path("growing")
      try manager.createDirectory(atPath: root + "/one", withIntermediateDirectories: true)
      let diagnostics = RecordingDiagnosticLog()
      let observer = InotifyFileChangeObserver(
        latency: 0.3, diagnostics: diagnostics, watchLimit: 2)
      let log = SignalLog(observer.signals(for: [root]))
      defer { log.stop() }
      await log.waitUntilWatching(root)
      #expect(diagnostics.events(named: "watch.pollingFallback").isEmpty)

      try manager.createDirectory(atPath: root + "/two/three", withIntermediateDirectories: true)
      await waitUntil("the fallback is logged") {
        !diagnostics.events(named: "watch.pollingFallback").isEmpty
      }
      let file = root + "/two/three/late.txt"
      let start = ContinuousClock.now
      try Data("x\n".utf8).write(to: URL(fileURLWithPath: file))
      await waitUntil("a file in the folder past the limit is seen") {
        log.mentions(file, since: start)
      }
    }
  #endif

  // MARK: - What the observers of Windows and Linux share

  @Test("A batch says folders moved, then a rescan, then each changed path once")
  func batchOrder() {
    let clock = ContinuousClock()
    let now = clock.now
    var batch = FileChangeBatch()
    #expect(batch.deadline(latency: .milliseconds(300)) == nil)
    batch.change("/r/a", at: now)
    batch.rootChanged("/r", at: now)
    batch.change("/r/a", at: now)
    batch.mustRescan(at: now)
    batch.change("/r/b", at: now)
    // The first event after a quiet spell is due at once, as with FSEvents' `NoDefer`.
    #expect(batch.deadline(latency: .milliseconds(300)) == now)
    #expect(
      batch.take(at: now) == [.rootChanged("/r"), .mustRescan, .changed(["/r/a", "/r/b"])])
    #expect(batch.isEmpty)
    let later = now + .milliseconds(10)
    batch.change("/r/c", at: later)
    #expect(batch.deadline(latency: .milliseconds(300)) == now + .milliseconds(300))
  }

  @Test("Looking at a tree twice finds what was created, modified and removed, links unfollowed")
  func snapshots() throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let root = sandbox.path("tree")
    try manager.createDirectory(atPath: root + "/kept/deep", withIntermediateDirectories: true)
    try Data("a\n".utf8).write(to: URL(fileURLWithPath: root + "/kept/deep/changed.txt"))
    try Data("a\n".utf8).write(to: URL(fileURLWithPath: root + "/removed.txt"))
    let elsewhere = sandbox.path("elsewhere")
    try manager.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
    #if !os(Windows)
      try manager.createSymbolicLink(
        atPath: root + "/link", withDestinationPath: sandbox.path("elsewhere"))
    #endif
    let before = try #require(DirectorySnapshot.take(of: root))

    try Data("a longer text\n".utf8).write(
      to: URL(fileURLWithPath: root + "/kept/deep/changed.txt"))
    try manager.removeItem(atPath: root + "/removed.txt")
    try Data("new\n".utf8).write(to: URL(fileURLWithPath: root + "/kept/created.txt"))
    try Data("outside\n".utf8).write(to: URL(fileURLWithPath: sandbox.path("elsewhere", "x")))
    let after = try #require(DirectorySnapshot.take(of: root))

    // `kept` itself may or may not be said: its date moves only if the clock ticked meanwhile.
    let kept = SignalLog.normalized(root + "/kept")
    let changes = before.changes(to: after).map(SignalLog.normalized).filter { $0 != kept }
    let expected = [
      root + "/kept/created.txt", root + "/kept/deep/changed.txt", root + "/removed.txt",
    ]
    #expect(changes == expected.map(SignalLog.normalized))
    #expect(DirectorySnapshot.take(of: sandbox.path("missing")) == nil)
  }

  // MARK: - Git on the platform

  @Test("A repository in a folder named with spaces and accents is read")
  func accentedRepository() async throws {
    let sandbox = try Sandbox()
    defer { sandbox.remove() }
    let repository = sandbox.path("Dépôts à moi", "l’été 2026")
    try await makeRepository(at: repository)
    try Data("x\n".utf8).write(to: URL(fileURLWithPath: repository + "/schéma.txt"))
    let reader = GitStatusReader()

    let status = try await reader.status(atPath: repository, limit: 100).get()
    let directories = try await reader.gitDirectories(atPath: repository).get()

    #expect(status.entries.map(\.path) == ["schéma.txt"])
    #expect(status.branch.branchName == "main")
    #expect(CanonicalPath.of(directories.gitDirectory) == CanonicalPath.of(repository + "/.git"))
    #expect(
      await GitActivityReader().repositoryRoot(containing: repository + "/schéma.txt")
        == CanonicalPath.of(repository))
  }

  #if os(Linux)
    @Test("Git is looked for in the absolute folders of the PATH, then where it is installed")
    func candidatesOnLinux() {
      #expect(
        ProcessGitCommandRunner.candidates(path: "/opt/git/bin:bin::/usr/bin/") == [
          "/opt/git/bin/git", "/usr/bin/git", "/usr/local/bin/git",
        ])
      #expect(
        ProcessGitCommandRunner.candidates(path: nil) == ["/usr/bin/git", "/usr/local/bin/git"])
    }
  #endif

  #if os(Windows)
    @Test("git.exe is looked for in the absolute folders of the Path, then where Git installs it")
    func candidatesOnWindows() {
      #expect(
        ProcessGitCommandRunner.candidates(
          path: #"C:\Git\cmd;relative;"C:\Quoted dir";\\server\share\bin;;D:/tools"#)
          == [
            #"C:\Git\cmd\git.exe"#, #"C:\Quoted dir\git.exe"#, #"\\server\share\bin\git.exe"#,
            #"D:/tools\git.exe"#, #"C:\Program Files\Git\cmd\git.exe"#,
          ])
    }

    @Test("Git for Windows keeps the variables it needs, whatever their case, and no other")
    func environmentOnWindows() {
      let environment = ProcessGitCommandRunner.environment(inheriting: [
        "Path": #"C:\Git\cmd"#, "SystemRoot": #"C:\Windows"#, "USERPROFILE": #"C:\Users\me"#,
        "GITHUB_TOKEN": "secret",
      ])
      #expect(environment["Path"] == #"C:\Git\cmd"#)
      #expect(environment["PATH"] == nil)
      #expect(environment["SystemRoot"] == #"C:\Windows"#)
      #expect(environment["USERPROFILE"] == #"C:\Users\me"#)
      #expect(environment["GITHUB_TOKEN"] == nil)
      #expect(environment["GIT_TERMINAL_PROMPT"] == "0")
    }

    @Test("Paths Git prints are read with backslashes")
    func nativePaths() {
      #expect(GitPath.native("C:/Users/me/repo/.git") == #"C:\Users\me\repo\.git"#)
      #expect(CanonicalPath.of("C:/Windows/System32/") == #"C:\Windows\System32"#)
      #expect(WindowsFileChangeObserver.native("/C:/Users/me/") == #"C:\Users\me"#)
    }
  #endif
}

/// What an observer said, and when, collected from its stream until `stop`.
final class SignalLog: @unchecked Sendable {
  private let lock = NSLock()
  private var received: [(at: ContinuousClock.Instant, signal: FileChangeSignal)] = []
  private var task: Task<Void, Never>?

  init(_ stream: AsyncStream<FileChangeSignal>) {
    task = Task { [weak self] in
      for await signal in stream {
        guard let self else { return }
        let now = ContinuousClock.now
        self.lock.withLock { self.received.append((now, signal)) }
      }
    }
  }

  /// Stops iterating, which stops the observer.
  func stop() {
    task?.cancel()
  }

  private func signals(since start: ContinuousClock.Instant?) -> [FileChangeSignal] {
    lock.withLock { received.filter { start == nil || $0.at >= start! }.map(\.signal) }
  }

  func contains(_ signal: FileChangeSignal) -> Bool {
    signals(since: nil).contains(signal)
  }

  /// Whether a change of `path` was said since `start`, however the platform spells it.
  func mentions(_ path: String, since start: ContinuousClock.Instant?) -> Bool {
    let wanted = Self.normalized(path)
    return signals(since: start).contains {
      guard case .changed(let paths) = $0 else { return false }
      return paths.contains { Self.normalized($0) == wanted }
    }
  }

  func rootChanged(_ path: String, since start: ContinuousClock.Instant) -> Bool {
    let wanted = Self.normalized(path)
    return signals(since: start).contains {
      guard case .rootChanged(let root) = $0 else { return false }
      return Self.normalized(root) == wanted
    }
  }

  /// The same place however it is spelled: FSEvents reports `/private/var/…` where the sandbox
  /// says `/var/…`, and Windows backslashes where the sandbox writes slashes.
  static func normalized(_ path: String) -> String {
    CanonicalPath.of(path).replacingOccurrences(of: "\\", with: "/")
  }

  /// An observer starts watching a little after it is asked to: files are made in `root` until one
  /// of them is reported, so that what a test does next is not done before the watch is in place.
  func waitUntilWatching(_ root: String) async {
    var attempt = 0
    await waitUntil("the observer watches") {
      attempt += 1
      FileManager.default.createFile(atPath: root + "/.probe-\(attempt)", contents: Data("x".utf8))
      for _ in 0..<20 {
        if !signals(since: nil).isEmpty { return true }
        try? await Task.sleep(for: .milliseconds(25))
      }
      return false
    }
  }
}
