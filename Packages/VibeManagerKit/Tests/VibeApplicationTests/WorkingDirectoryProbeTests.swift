import Foundation
import Testing
import VibeApplication

@Suite("The folder probe on the disk")
struct WorkingDirectoryProbeTests {
  /// Windows' Foundation asks the shell for an executable type, which no folder has: a check of
  /// the execute bit there refused every folder, and no session could be created (#496).
  @Test("A real folder is usable, a file is not a folder, a missing path is missing")
  func realFolder() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("probe-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("file.txt")
    try Data("file".utf8).write(to: file)
    let probe = FileManagerWorkingDirectoryProbe()

    #expect(await probe.inspect(path: root.path) == .usable)
    #expect(await probe.inspect(path: file.path) == .notADirectory)
    #expect(await probe.inspect(path: root.appendingPathComponent("missing").path) == .missing)
  }
}
