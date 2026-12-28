import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation

#if os(Windows)
  import WinSDK
#endif

/// The first messages still to be typed, on disk, in the order they were asked for (#855).
@MainActor
@Suite("The first messages kept on disk")
struct FirstMessageFilesTests {
  private static func withStore(
    _ body: (FirstMessageStore, URL) async throws -> Void
  ) async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstMessages-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(FirstMessageStore(directory: folder), folder)
  }

  @Test("Kept, replaced, then forgotten, twice without an error")
  func kept() async throws {
    try await Self.withStore { store, _ in
      let log = RecordingDiagnosticLog()
      let files = FirstMessageFiles(diagnostics: Diagnostics(log: log, pseudonym: .ephemeral()))
      let id = SessionID()
      files.keep("one", for: id, in: store)
      await files.settled(id)
      #expect(store.message(for: id) == "one")
      files.keep("two", for: id, in: store)
      await files.settled(id)
      #expect(store.message(for: id) == "two")
      files.forget(id, in: store)
      files.forget(id, in: store)
      await files.settled(id)
      #expect(store.message(for: id) == nil)
      #expect(log.events.isEmpty)
    }
  }

  @Test("A message typed already is told from one still to be typed")
  func typed() async throws {
    try await Self.withStore { store, _ in
      let files = FirstMessageFiles(diagnostics: .disabled)
      let id = SessionID()
      files.keep("Lis le ticket é", for: id, in: store)
      await files.settled(id)
      #expect(!store.isTyped(for: id))
      files.keep("Lis le ticket é", for: id, typed: true, in: store)
      await files.settled(id)
      #expect(store.isTyped(for: id))
      #expect(store.message(for: id) == "Lis le ticket é")
      try await store.saveAgain("two", for: id, typed: true)
      #expect(store.isTyped(for: id))
      #expect(store.message(for: id) == "two")
      files.forget(id, in: store)
      await files.settled(id)
      #expect(!store.isTyped(for: id))
    }
  }

  @Test("A message that cannot be kept is in the log")
  func notKept() async throws {
    try await Self.withStore { _, folder in
      let log = RecordingDiagnosticLog()
      let files = FirstMessageFiles(diagnostics: Diagnostics(log: log, pseudonym: .ephemeral()))
      let file = folder.appendingPathComponent("file")
      try Data().write(to: file)
      let id = SessionID()
      files.keep("one", for: id, in: FirstMessageStore(directory: file))
      await files.settled(id)
      #expect(log.events.map(\.nameText) == ["session.firstMessageNotKept"])
    }
  }

  #if os(Windows)
    @Test("Held by another program, the last of what was asked is what stays")
    func inOrder() async throws {
      for forgotten in [false, true] {
        try await Self.withStore { store, folder in
          let files = FirstMessageFiles(diagnostics: .disabled)
          let id = SessionID()
          files.keep("one", for: id, in: store)
          await files.settled(id)
          let path = folder.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
            .appendingPathComponent("first-message.txt").path
          let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
              $0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
              DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
          }
          let held = try #require(handle)
          try #require(held != INVALID_HANDLE_VALUE)
          files.keep("two", for: id, in: store)
          if forgotten {
            files.forget(id, in: store)
          } else {
            files.keep("three", for: id, in: store)
          }
          #expect(store.message(for: id) == "one")
          _ = CloseHandle(held)
          await files.settled(id)
          #expect(store.message(for: id) == (forgotten ? nil : "three"))
        }
      }
    }
  #endif
}
