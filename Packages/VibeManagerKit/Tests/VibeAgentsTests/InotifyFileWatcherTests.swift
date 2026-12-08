#if os(Linux)
  import Foundation
  import Testing

  @testable import VibeAgents

  /// The file watcher on Linux (#487): inotify, one instance shared by every watcher.
  @Suite("File watcher on Linux", .timeLimit(.minutes(1)))
  struct InotifyFileWatcherTests {
    private func temporaryFile() throws -> URL {
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-watch-\(UUID().uuidString).jsonl")
      try Data().write(to: file)
      return file
    }

    private func append(_ text: String, to file: URL) throws {
      let handle = try FileHandle(forWritingTo: file)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(text.utf8))
      try handle.close()
    }

    /// Whether `wake` fires within five seconds; a timer fires it otherwise, and says so.
    private func fires(_ wake: WakeSignal) async -> Bool {
      let start = ContinuousClock.now
      await wake.wait(timeout: .seconds(5))
      return ContinuousClock.now - start < .seconds(4)
    }

    @Test("A write wakes every watcher of the file, through one instance, until each is cancelled")
    func sharedInstance() async throws {
      let file = try temporaryFile()
      defer { try? FileManager.default.removeItem(at: file) }
      let first = WakeSignal()
      let second = WakeSignal()
      let one = try #require(FileWatcher(path: file.path, wake: first))
      let two = try #require(FileWatcher(path: file.path, wake: second))
      #expect(one.inode != nil && one.inode == two.inode)

      try append("a\n", to: file)
      #expect(await fires(first))
      #expect(await fires(second))

      one.cancel()
      try append("b\n", to: file)
      #expect(await fires(second))
      two.cancel()
    }

    @Test("A folder wakes its watcher when a file appears in it")
    func folder() async throws {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibe-watch-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let wake = WakeSignal()
      let watcher = try #require(FileWatcher(path: folder.path, wake: wake))
      try Data("x".utf8).write(to: folder.appendingPathComponent("new.jsonl"))
      #expect(await fires(wake))
      watcher.cancel()
    }

    @Test("A path that does not exist gets no watcher")
    func missing() {
      #expect(FileWatcher(path: "/nonexistent/vibe-\(UUID().uuidString)", wake: WakeSignal()) == nil)
    }
  }
#endif
