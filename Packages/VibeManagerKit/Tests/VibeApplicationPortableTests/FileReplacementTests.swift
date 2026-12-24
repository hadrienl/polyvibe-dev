import Foundation
import Testing
import VibeApplication

#if os(Windows)
  import WinSDK
#endif

@Suite("A file put in its place")
struct FileReplacementTests {
  private static func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileReplacement-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
  }

  @Test("Written new, then over the one before, with nothing left beside")
  func written() throws {
    try Self.withFolder { folder in
      let file = folder.appendingPathComponent("Bell.wav")
      try FileReplacement.write(Data("one".utf8), to: file)
      #expect(try Data(contentsOf: file) == Data("one".utf8))
      try FileReplacement.write(Data("two".utf8), to: file)
      #expect(try Data(contentsOf: file) == Data("two".utf8))
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Bell.wav"])
    }
  }

  @Test("A folder that is not there is an error, and is not made")
  func noFolder() throws {
    try Self.withFolder { folder in
      let missing = folder.appendingPathComponent("missing", isDirectory: true)
      #expect(throws: (any Error).self) {
        try FileReplacement.write(Data("one".utf8), to: missing.appendingPathComponent("Bell.wav"))
      }
      let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      #expect(left.isEmpty)
    }
  }

  @Test("In folders deeper than Windows' usual limit")
  func deep() throws {
    try Self.withFolder { folder in
      var deep = folder
      for _ in 0..<6 {
        deep.appendPathComponent(String(repeating: "d", count: 50), isDirectory: true)
      }
      try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
      let file = deep.appendingPathComponent("Bell.wav")
      try FileReplacement.write(Data("one".utf8), to: file)
      #expect(try Data(contentsOf: file) == Data("one".utf8))
    }
  }

  #if os(Windows)
    /// Opens a file as an antivirus does for a moment: nobody may rename or delete it meanwhile.
    private static func hold(_ file: URL) throws -> HANDLE {
      let path = file.path.replacingOccurrences(of: "/", with: "\\")
      let handle = path.withCString(encodedAs: UTF16.self) {
        CreateFileW(
          $0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil,
          DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      let opened = try #require(handle)
      try #require(opened != INVALID_HANDLE_VALUE)
      return opened
    }

    @Test("The file just written, held a moment by another program, is put in place after it")
    func heldForAMoment() throws {
      try Self.withFolder { folder in
        let file = folder.appendingPathComponent("Bell.wav")
        let temporary = folder.appendingPathComponent("Bell.tmp")
        try Data("one".utf8).write(to: temporary)
        let handle = try Self.hold(temporary)
        var pauses = 0
        // Freed at the second wait; the machine's own programs may hold it a moment more.
        try FileReplacement.replace(file, with: temporary, attempts: 50) { _ in
          pauses += 1
          if pauses == 2 { _ = CloseHandle(handle) }
          Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(pauses >= 2)
        #expect(try Data(contentsOf: file) == Data("one".utf8))
      }
    }

    @Test("A file held for good is an error that gives Windows' code, for the log")
    func heldForGood() throws {
      try Self.withFolder { folder in
        let file = folder.appendingPathComponent("Bell.wav")
        try Data("one".utf8).write(to: file)
        let handle = try Self.hold(file)
        defer { _ = CloseHandle(handle) }
        let refused: [DiagnosticValue] = [
          .code(Int32(ERROR_ACCESS_DENIED)), .code(Int32(ERROR_SHARING_VIOLATION)),
        ]
        // Foundation's own error, then the replacement's.
        let writes: [() throws -> Void] = [
          { try Data("two".utf8).write(to: file, options: .atomic) },
          { try FileReplacement.write(Data("two".utf8), to: file) },
        ]
        for write in writes {
          do {
            try write()
            Issue.record("Written over a file held by another program")
          } catch {
            let code = try #require(DiagnosticValue.win32Code(of: error))
            #expect(refused.contains(code))
          }
        }
        #expect(try Data(contentsOf: file) == Data("one".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Bell.wav"])
      }
    }
  #endif
}
