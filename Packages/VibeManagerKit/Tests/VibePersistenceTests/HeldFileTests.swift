#if os(Windows)
  import Foundation
  import Testing
  import VibeApplication
  import VibeDomain
  import WinSDK

  @testable import VibePersistence

  /// Files another program holds a moment, as an antivirus does those just written (#855).
  @Suite("Files held by another program")
  struct HeldFileTests {
    private static func withFolder(_ body: (URL) async throws -> Void) async throws {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("HeldFile-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      try await body(folder)
    }

    /// Holds a file without letting it be replaced, until the handle is closed.
    private static func hold(_ file: URL) throws -> HANDLE {
      let handle = PlatformFiles.withWidePath(file) {
        CreateFileW(
          $0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
          DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      let opened = try #require(handle)
      try #require(opened != INVALID_HANDLE_VALUE)
      return opened
    }

    @Test("Asked again while held, at once otherwise, and never past its attempts")
    func retrying() {
      var answers = [DWORD(ERROR_SHARING_VIOLATION), DWORD(ERROR_ACCESS_DENIED), 0]
      var pauses: [Int] = []
      let done = FileReplacement.retrying(pause: { pauses.append($0) }) { answers.removeFirst() }
      #expect(done == 0)
      #expect(pauses == [0, 1])
      var calls = 0
      let missing = FileReplacement.retrying(pause: { _ in }) {
        calls += 1
        return DWORD(ERROR_FILE_NOT_FOUND)
      }
      #expect(missing == DWORD(ERROR_FILE_NOT_FOUND))
      #expect(calls == 1)
      calls = 0
      let held = FileReplacement.retrying(attempts: 3, pause: { _ in }) {
        calls += 1
        return DWORD(ERROR_SHARING_VIOLATION)
      }
      #expect(held == DWORD(ERROR_SHARING_VIOLATION))
      #expect(calls == 3)
      calls = 0
      let alone = FileReplacement.retrying(mayWait: { false }, pause: { _ in }) {
        calls += 1
        return DWORD(ERROR_SHARING_VIOLATION)
      }
      #expect(alone == DWORD(ERROR_SHARING_VIOLATION))
      #expect(calls == 1)
    }

    @Test("On the main thread, a held file is asked for once")
    @MainActor
    func mainThread() {
      var calls = 0
      _ = FileReplacement.retrying(pause: { _ in }) {
        calls += 1
        return DWORD(ERROR_SHARING_VIOLATION)
      }
      #expect(calls == (Thread.isMainThread ? 1 : FileReplacement.longAttempts))
    }

    @Test("A folder is moved, in deep folders too, and never over another")
    func folders() async throws {
      try await Self.withFolder { folder in
        var deep = folder
        for _ in 0..<6 {
          deep.appendPathComponent(String(repeating: "d", count: 50), isDirectory: true)
        }
        let source = deep.appendingPathComponent("source", isDirectory: true)
        let taken = deep.appendingPathComponent("taken", isDirectory: true)
        let target = deep.appendingPathComponent("target", isDirectory: true)
        for made in [source, taken] {
          try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        }
        #expect(throws: (any Error).self) { try PlatformFiles.moveFolder(source, to: taken) }
        try PlatformFiles.moveFolder(source, to: target)
        let names = try FileManager.default.contentsOfDirectory(atPath: deep.path)
        #expect(Set(names) == ["taken", "target"])
      }
    }

    @Test("A store's file held a moment is replaced once it is let go")
    func store() async throws {
      try await Self.withFolder { folder in
        let file = folder.appendingPathComponent("store.json")
        try AtomicFileWriter.write(Data("one".utf8), to: file)
        let address = UInt(bitPattern: try Self.hold(file))
        let release = Task.detached {
          try? await Task.sleep(for: .milliseconds(100))
          _ = CloseHandle(HANDLE(bitPattern: address))
        }
        // The release may come late on a busy machine: what matters is that a refusal is the
        // held file's, and that nothing is lost.
        do {
          try await Task.detached { try AtomicFileWriter.write(Data("two".utf8), to: file) }.value
        } catch {
          #expect(FileReplacement.isHeld(error))
          await release.value
          try AtomicFileWriter.write(Data("two".utf8), to: file)
        }
        await release.value
        #expect(try Data(contentsOf: file) == Data("two".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["store.json"])
      }
    }

    @Test("A first message whose file is held is refused at once, then written")
    func firstMessage() async throws {
      try await Self.withFolder { folder in
        let store = FirstMessageStore(directory: folder)
        let id = SessionID()
        let session = folder.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try await store.saveAgain("one", for: id)
        let file = session.appendingPathComponent("first-message.txt")
        let handle = try Self.hold(file)
        do {
          try store.save("two", for: id)
          Issue.record("Written over a file held by another program")
        } catch {
          #expect(FileReplacement.isHeld(error))
        }
        do {
          try store.remove(for: id)
          Issue.record("Removed while held by another program")
        } catch {
          #expect(FileReplacement.isHeld(error))
        }
        _ = CloseHandle(handle)
        try await store.saveAgain("two", for: id)
        #expect(store.message(for: id) == "two")
        try await store.removeAgain(for: id)
        #expect(store.message(for: id) == nil)
        try store.remove(for: id)
      }
    }
  }
#endif
